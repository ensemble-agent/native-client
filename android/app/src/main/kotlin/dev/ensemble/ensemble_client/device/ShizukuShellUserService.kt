package dev.ensemble.ensemble_client.device

import android.os.RemoteException
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.system.exitProcess

/**
 * Remote Shizuku UserService running in the privileged Shizuku process (UID 2000 ADB shell
 * or UID 0 root when Shizuku is started with root).
 *
 * Avoids referencing Flutter or Activity classes because it runs outside the app process.
 */
class ShizukuShellUserService() : IShizukuShellService.Stub() {

    private val activeProcesses = ConcurrentHashMap<String, ActiveExec>()

    private class ActiveExec(
        val process: java.lang.Process,
        val cancelled: AtomicBoolean = AtomicBoolean(false),
    )

    @Throws(RemoteException::class)
    override fun getUid(): Int = android.os.Process.myUid()

    @Throws(RemoteException::class)
    override fun exec(
        requestId: String?,
        command: String?,
        cwd: String?,
        envJson: String?,
        timeoutMs: Int,
    ): String {
        val result = JSONObject()
        val uid = android.os.Process.myUid()
        result.put("uid", uid)

        if (command.isNullOrBlank()) {
            result.put("ok", false)
            result.put("exitCode", -1)
            result.put("stdout", "")
            result.put("stderr", "")
            result.put("timedOut", false)
            result.put("cancelled", false)
            result.put("error", "Command must not be empty.")
            return result.toString()
        }

        val effectiveTimeoutMs = timeoutMs.coerceIn(1_000, MAX_TIMEOUT_MS)
        val effectiveRequestId = requestId?.takeIf { it.isNotBlank() } ?: "shz_${System.nanoTime()}"

        val pb = ProcessBuilder("/system/bin/sh", "-c", command)
        if (!cwd.isNullOrBlank()) {
            val dir = File(cwd)
            if (dir.exists() && dir.isDirectory) {
                pb.directory(dir)
            }
        }
        if (!envJson.isNullOrBlank()) {
            try {
                val envObj = JSONObject(envJson)
                val envMap = pb.environment()
                val keys = envObj.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    if (!envObj.isNull(key)) {
                        envMap[key] = envObj.optString(key, "")
                    }
                }
            } catch (_: Throwable) {
                // Ignore malformed env payload; proceed with default shell environment.
            }
        }

        val process = try {
            pb.start()
        } catch (t: Throwable) {
            result.put("ok", false)
            result.put("exitCode", -1)
            result.put("stdout", "")
            result.put("stderr", "")
            result.put("timedOut", false)
            result.put("cancelled", false)
            result.put("error", t.message ?: "Failed to start Shizuku shell process.")
            return result.toString()
        }

        val entry = ActiveExec(process)
        activeProcesses[effectiveRequestId] = entry

        val stdoutBuf = BoundedTailBuffer(MAX_STREAM_BYTES)
        val stderrBuf = BoundedTailBuffer(MAX_STREAM_BYTES)

        val stdoutThread = Thread({
            drainStream(process.inputStream, stdoutBuf)
        }, "ShizukuStdout").apply { isDaemon = true; start() }
        val stderrThread = Thread({
            drainStream(process.errorStream, stderrBuf)
        }, "ShizukuStderr").apply { isDaemon = true; start() }

        var timedOut = false
        var exitCode = -1
        try {
            val finished = process.waitFor(effectiveTimeoutMs.toLong(), TimeUnit.MILLISECONDS)
            if (!finished) {
                timedOut = true
                destroyQuietly(process)
            } else {
                exitCode = process.exitValue()
            }
            stdoutThread.join(1_500L)
            stderrThread.join(1_500L)
        } catch (_: InterruptedException) {
            entry.cancelled.set(true)
            destroyQuietly(process)
            Thread.currentThread().interrupt()
        } finally {
            activeProcesses.remove(effectiveRequestId, entry)
            try {
                process.outputStream.close()
            } catch (_: Throwable) {}
            try {
                process.inputStream.close()
            } catch (_: Throwable) {}
            try {
                process.errorStream.close()
            } catch (_: Throwable) {}
        }

        val wasCancelled = entry.cancelled.get()
        result.put("ok", !timedOut && !wasCancelled)
        result.put("exitCode", exitCode)
        result.put("stdout", stdoutBuf.toUtf8String())
        result.put("stderr", stderrBuf.toUtf8String())
        result.put("timedOut", timedOut)
        result.put("cancelled", wasCancelled)
        result.put("truncated", stdoutBuf.truncated || stderrBuf.truncated)
        if (timedOut) {
            result.put("error", "Shizuku shell command timed out after ${effectiveTimeoutMs}ms.")
        } else if (wasCancelled) {
            result.put("error", "Shizuku shell command cancelled.")
        }
        return result.toString()
    }

    @Throws(RemoteException::class)
    override fun cancel(requestId: String?): Boolean {
        if (requestId.isNullOrEmpty()) return false
        val entry = activeProcesses.remove(requestId) ?: return false
        entry.cancelled.set(true)
        destroyQuietly(entry.process)
        return true
    }

    @Throws(RemoteException::class)
    override fun destroy() {
        for (entry in activeProcesses.values) {
            entry.cancelled.set(true)
            destroyQuietly(entry.process)
        }
        activeProcesses.clear()
        exitProcess(0)
    }

    private fun destroyQuietly(process: java.lang.Process) {
        try {
            process.destroy()
            if (!process.waitFor(250L, TimeUnit.MILLISECONDS)) {
                process.destroyForcibly()
            }
        } catch (_: Throwable) {
            try {
                process.destroyForcibly()
            } catch (_: Throwable) {}
        }
    }

    private fun drainStream(stream: InputStream, buffer: BoundedTailBuffer) {
        val chunk = ByteArray(8192)
        try {
            while (true) {
                val read = stream.read(chunk)
                if (read <= 0) break
                buffer.append(chunk, 0, read)
            }
        } catch (_: Throwable) {}
    }

    private class BoundedTailBuffer(private val maxBytes: Int) {
        private val out = ByteArrayOutputStream()
        @Volatile
        var truncated: Boolean = false
            private set

        @Synchronized
        fun append(data: ByteArray, offset: Int, length: Int) {
            if (length <= 0) return
            if (length >= maxBytes) {
                truncated = true
                out.reset()
                out.write(data, offset + length - maxBytes, maxBytes)
                return
            }
            val current = out.toByteArray()
            if (current.size + length <= maxBytes) {
                out.write(data, offset, length)
                return
            }
            truncated = true
            val keep = (maxBytes - length).coerceAtLeast(0)
            out.reset()
            if (keep > 0) {
                out.write(current, current.size - keep, keep)
            }
            out.write(data, offset, length)
        }

        @Synchronized
        fun toUtf8String(): String {
            val text = out.toString(Charsets.UTF_8.name())
            return if (truncated) "[output truncated to last 192 KB]\n$text" else text
        }
    }

    companion object {
        private const val MAX_STREAM_BYTES = 192 * 1024
        private const val MAX_TIMEOUT_MS = 600_000
    }
}
