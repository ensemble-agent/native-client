package dev.ensemble.ensemble_client.device

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import dev.ensemble.ensemble_client.BuildConfig
import org.json.JSONObject
import rikka.shizuku.Shizuku
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Coordinates Shizuku binder state, runtime permission, UserService binding,
 * and ADB-shell command execution on Android.
 */
class ShizukuShellManager(
    private val appContext: Context,
    private val onStateChanged: () -> Unit,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val execPool = Executors.newCachedThreadPool { r ->
        Thread(r, "EnsembleShizukuShell").apply { isDaemon = true }
    }
    private val bindLock = Any()

    @Volatile
    private var service: IShizukuShellService? = null

    @Volatile
    private var serviceUid: Int? = null

    @Volatile
    private var bound: Boolean = false

    private val pendingPermissionCallback = AtomicReference<((Boolean) -> Unit)?>(null)
    private var listenersRegistered = false

    private val binderReceivedListener = Shizuku.OnBinderReceivedListener {
        onStateChanged()
    }

    private val binderDeadListener = Shizuku.OnBinderDeadListener {
        synchronized(bindLock) {
            service = null
            serviceUid = null
            bound = false
        }
        onStateChanged()
    }

    private val permissionResultListener =
        Shizuku.OnRequestPermissionResultListener { requestCode, grantResult ->
            if (requestCode != REQUEST_CODE_SHIZUKU) return@OnRequestPermissionResultListener
            val granted = grantResult == PackageManager.PERMISSION_GRANTED
            pendingPermissionCallback.getAndSet(null)?.let { cb ->
                mainHandler.post { cb(granted) }
            }
            onStateChanged()
        }

    private val serviceArgs by lazy {
        Shizuku.UserServiceArgs(
            ComponentName(appContext.packageName, ShizukuShellUserService::class.java.name),
        )
            .daemon(false)
            .processNameSuffix("shizuku_shell")
            .debuggable(BuildConfig.DEBUG)
            .version(BuildConfig.VERSION_CODE)
    }

    @Volatile
    private var bindLatch: CountDownLatch? = null

    private val serviceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            if (binder == null || !binder.pingBinder()) {
                bindLatch?.countDown()
                return
            }
            val stub = IShizukuShellService.Stub.asInterface(binder)
            synchronized(bindLock) {
                service = stub
                bound = true
                serviceUid = try {
                    stub.uid
                } catch (_: Throwable) {
                    null
                }
            }
            bindLatch?.countDown()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            synchronized(bindLock) {
                service = null
                serviceUid = null
                bound = false
            }
        }
    }

    fun ensureListenersRegistered() {
        if (listenersRegistered) return
        synchronized(bindLock) {
            if (listenersRegistered) return
            try {
                Shizuku.addBinderReceivedListenerSticky(binderReceivedListener)
                Shizuku.addBinderDeadListener(binderDeadListener)
                Shizuku.addRequestPermissionResultListener(permissionResultListener)
                listenersRegistered = true
            } catch (_: Throwable) {
                // Shizuku may not be initialized in robolectric/unit environments.
            }
        }
    }

    fun isInstalled(): Boolean {
        return try {
            appContext.packageManager.getPackageInfo(SHIZUKU_PACKAGE, 0)
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun isRunning(): Boolean {
        ensureListenersRegistered()
        return try {
            Shizuku.pingBinder()
        } catch (_: Throwable) {
            false
        }
    }

    fun isPermissionGranted(): Boolean {
        if (!isRunning()) return false
        return try {
            if (Shizuku.isPreV11()) {
                false
            } else {
                Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
            }
        } catch (_: Throwable) {
            false
        }
    }

    fun getStatusMap(): Map<String, Any?> {
        val installed = isInstalled()
        val running = isRunning()
        val granted = running && isPermissionGranted()
        val uid = if (granted) {
            serviceUid ?: try {
                Shizuku.getUid()
            } catch (_: Throwable) {
                null
            }
        } else {
            null
        }
        val state = when {
            granted -> "granted"
            else -> "missing"
        }
        val hint = when {
            granted -> {
                val role = if (uid == 0) "root (UID 0)" else "ADB shell (UID ${uid ?: 2000})"
                "Connected via Shizuku · $role"
            }
            !installed ->
                "Install Shizuku to run ADB shell commands without a computer."
            !running ->
                "Shizuku is installed but not running. Open Shizuku and start the service."
            else ->
                "Grant Shizuku permission to run ADB shell commands on this device."
        }
        return mapOf(
            "state" to state,
            "installed" to installed,
            "running" to running,
            "granted" to granted,
            "uid" to uid,
            "hint" to hint,
        )
    }

    fun requestPermission(callback: (Boolean) -> Unit) {
        ensureListenersRegistered()
        if (!isInstalled() || !isRunning()) {
            openShizukuApp()
            callback(false)
            return
        }
        if (isPermissionGranted()) {
            callback(true)
            return
        }
        try {
            if (Shizuku.shouldShowRequestPermissionRationale()) {
                openShizukuApp()
                callback(false)
                return
            }
            pendingPermissionCallback.getAndSet(null)?.invoke(false)
            pendingPermissionCallback.set(callback)
            Shizuku.requestPermission(REQUEST_CODE_SHIZUKU)
        } catch (_: Throwable) {
            pendingPermissionCallback.getAndSet(null)
            callback(false)
        }
    }

    fun openShizukuApp(): Boolean {
        return try {
            val intent = appContext.packageManager.getLaunchIntentForPackage(SHIZUKU_PACKAGE)
                ?.apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                ?: return false
            appContext.startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun exec(
        requestId: String,
        command: String,
        cwd: String?,
        env: Map<String, String>?,
        timeoutMs: Int,
        callback: (Result<Map<String, Any?>>) -> Unit,
    ) {
        execPool.execute {
            try {
                if (!isRunning()) {
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.CAPABILITY_DISABLED,
                                "Shizuku is not running. Open Shizuku and start the service.",
                            ),
                        ),
                    )
                    return@execute
                }
                if (!isPermissionGranted()) {
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.CAPABILITY_DISABLED,
                                "Shizuku permission is not granted for Ensemble.",
                            ),
                        ),
                    )
                    return@execute
                }

                val remote = ensureUserServiceBound()
                if (remote == null) {
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                "Failed to bind Shizuku shell service.",
                            ),
                        ),
                    )
                    return@execute
                }

                val envJson = if (!env.isNullOrEmpty()) JSONObject(env).toString() else ""
                val raw = remote.exec(requestId, command, cwd ?: "", envJson, timeoutMs)
                val obj = JSONObject(raw)
                val uid = obj.optInt("uid", 2000)
                serviceUid = uid
                val timedOut = obj.optBoolean("timedOut", false)
                val cancelled = obj.optBoolean("cancelled", false)
                val ok = obj.optBoolean("ok", false)
                val exitCode = obj.optInt("exitCode", -1)
                val stdout = obj.optString("stdout", "")
                val stderr = obj.optString("stderr", "")
                val truncated = obj.optBoolean("truncated", false)
                val error = obj.optString("error", "")

                when {
                    cancelled -> callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.CANCELLED,
                                error.ifBlank { "Shizuku shell command cancelled." },
                            ),
                        ),
                    )
                    timedOut -> callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.TIMEOUT,
                                error.ifBlank { "Shizuku shell command timed out." },
                            ),
                        ),
                    )
                    !ok -> callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                error.ifBlank { "Shizuku shell execution failed." },
                            ),
                        ),
                    )
                    else -> callback(
                        Result.success(
                            mapOf(
                                "exitCode" to exitCode,
                                "stdout" to stdout,
                                "stderr" to stderr,
                                "uid" to uid,
                                "truncated" to truncated,
                            ),
                        ),
                    )
                }
            } catch (t: Throwable) {
                synchronized(bindLock) {
                    if (t is android.os.DeadObjectException) {
                        service = null
                        serviceUid = null
                        bound = false
                    }
                }
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            t.message ?: "Shizuku execution failed.",
                        ),
                    ),
                )
            }
        }
    }

    fun cancel(requestId: String): Boolean {
        val remote = service ?: return false
        return try {
            remote.cancel(requestId)
        } catch (_: Throwable) {
            false
        }
    }

    private fun ensureUserServiceBound(): IShizukuShellService? {
        val existing = service
        if (existing != null && existing.asBinder().pingBinder()) {
            return existing
        }
        val latch = CountDownLatch(1)
        synchronized(bindLock) {
            val again = service
            if (again != null && again.asBinder().pingBinder()) {
                return again
            }
            service = null
            bound = false
            bindLatch = latch
        }
        mainHandler.post {
            try {
                Shizuku.bindUserService(serviceArgs, serviceConnection)
            } catch (_: Throwable) {
                latch.countDown()
            }
        }
        try {
            latch.await(BIND_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        return service?.takeIf {
            try {
                it.asBinder().pingBinder()
            } catch (_: Throwable) {
                false
            }
        }
    }

    companion object {
        const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"
        const val REQUEST_CODE_SHIZUKU = 9203
        private const val BIND_TIMEOUT_MS = 5_000L
    }
}
