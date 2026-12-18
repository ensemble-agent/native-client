package dev.ensemble.ensemble_client.device

import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

object AppManager {

    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
    private val secureRandom = SecureRandom()
    private val nextRequestCode = AtomicInteger(30_000)

    private class ActiveInstallSession(
        val requestId: String,
        val sessionId: Int,
        val nonce: String,
        val appContext: Context,
        val activityProvider: () -> Activity?,
        val archivePackageName: String?,
        val callback: (Result<Map<String, Any?>>) -> Unit,
    ) {
        val completed = AtomicBoolean(false)
        @Volatile var openSession: PackageInstaller.Session? = null
        @Volatile var timeoutRunnable: Runnable? = null

        fun cleanup(installer: PackageInstaller?) {
            timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
            timeoutRunnable = null
            sessionsById.remove(sessionId)
            sessionIdsByRequest.remove(requestId, sessionId)
            try {
                openSession?.close()
            } catch (_: Throwable) {}
            openSession = null
            if (installer != null && sessionId >= 0) {
                try {
                    installer.abandonSession(sessionId)
                } catch (_: Throwable) {}
            }
        }
    }

    private val sessionsById = ConcurrentHashMap<Int, ActiveInstallSession>()
    private val sessionIdsByRequest = ConcurrentHashMap<String, Int>()

    /**
     * Launches a package or URL.
     *
     * Note: `QUERY_ALL_PACKAGES` is intentionally omitted from AndroidManifest.xml;
     * package visibility on Android 11+ is scoped via `<queries>` and by directly
     * attempting package-targeted launch intents with `startActivity`, catching
     * `ActivityNotFoundException` rather than failing on `PackageManager` visibility.
     */
    fun launch(context: Context, target: String): Result<Map<String, Any?>> {
        val trimmed = target.trim()
        if (trimmed.isEmpty()) {
            return Result.failure(
                DeviceToolException(
                    DeviceErrorCodes.INVALID_ARGS,
                    "app_launch requires a non-empty 'target'.",
                ),
            )
        }

        val parsed = Uri.parse(trimmed)
        val isUrl = trimmed.contains("://") || !parsed.scheme.isNullOrEmpty()
        return if (isUrl) {
            val intent = Intent(Intent.ACTION_VIEW, parsed).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            try {
                context.startActivity(intent)
                Result.success(mapOf("launched" to true, "target" to trimmed))
            } catch (_: ActivityNotFoundException) {
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.EXECUTION_FAILED,
                        "No application available to handle URL '$trimmed'.",
                    ),
                )
            } catch (t: Throwable) {
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.EXECUTION_FAILED,
                        t.message ?: "Failed to open URL '$trimmed'.",
                    ),
                )
            }
        } else {
            launchPackage(
                target = trimmed,
                resolveLaunchIntent = { pkg ->
                    context.packageManager.getLaunchIntentForPackage(pkg)?.apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                },
                buildCandidateIntent = { candidate ->
                    if (candidate.component != null) {
                        val cn = ComponentName.unflattenFromString(candidate.component)
                        if (cn == null) {
                            null
                        } else {
                            Intent().apply {
                                component = cn
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                        }
                    } else {
                        Intent(candidate.action).apply {
                            if (candidate.category != null) {
                                addCategory(candidate.category)
                            }
                            setPackage(candidate.packageName)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                    }
                },
                startActivity = { intent -> context.startActivity(intent) },
            )
        }
    }

    internal data class LaunchCandidate(
        val action: String? = null,
        val category: String? = null,
        val packageName: String? = null,
        val component: String? = null,
    )

    internal fun buildPackageLaunchCandidates(target: String): List<LaunchCandidate> {
        val candidates = mutableListOf(
            LaunchCandidate(
                action = Intent.ACTION_MAIN,
                category = Intent.CATEGORY_LAUNCHER,
                packageName = target,
            ),
            LaunchCandidate(
                action = Intent.ACTION_MAIN,
                category = Intent.CATEGORY_INFO,
                packageName = target,
            ),
            LaunchCandidate(
                action = Intent.ACTION_MAIN,
                category = null,
                packageName = target,
            ),
        )
        if (target.contains('/')) {
            candidates.add(LaunchCandidate(component = target))
        }
        return candidates
    }

    internal fun <T> launchPackage(
        target: String,
        resolveLaunchIntent: (String) -> T?,
        buildCandidateIntent: (LaunchCandidate) -> T?,
        startActivity: (T) -> Unit,
    ): Result<Map<String, Any?>> {
        val attempts = mutableListOf<T>()
        val resolved = try {
            resolveLaunchIntent(target)
        } catch (_: Throwable) {
            null
        }
        if (resolved != null) {
            attempts.add(resolved)
        }
        for (candidate in buildPackageLaunchCandidates(target)) {
            val built = buildCandidateIntent(candidate)
            if (built != null) {
                attempts.add(built)
            }
        }

        for (intent in attempts) {
            try {
                startActivity(intent)
                return Result.success(mapOf("launched" to true, "target" to target))
            } catch (_: ActivityNotFoundException) {
                // Try next launch candidate; PackageManager visibility can hide
                // launchable activities from getLaunchIntentForPackage on Android 11+.
            } catch (t: Throwable) {
                return Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.EXECUTION_FAILED,
                        t.message ?: "Failed to launch package '$target'.",
                    ),
                )
            }
        }

        return Result.failure(
            DeviceToolException(
                DeviceErrorCodes.EXECUTION_FAILED,
                "Package '$target' is not installed or has no launchable activity.",
            ),
        )
    }

    fun install(
        appContext: Context,
        activityProvider: () -> Activity?,
        requestId: String,
        apkPath: String,
        timeoutMs: Int,
        callback: (Result<Map<String, Any?>>) -> Unit,
    ) {
        val trimmed = apkPath.trim()
        if (trimmed.isEmpty()) {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.INVALID_ARGS,
                        "app_install requires a non-empty 'path'.",
                    ),
                ),
            )
            return
        }
        if (timeoutMs <= 0) {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.INVALID_ARGS,
                        "app_install timeoutMs must be a positive integer.",
                    ),
                ),
            )
            return
        }
        val file = File(trimmed)
        if (!file.exists() || !file.isFile) {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.INVALID_ARGS,
                        "APK file does not exist: '$trimmed'.",
                    ),
                ),
            )
            return
        }
        if (!appContext.packageManager.canRequestPackageInstalls()) {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.CAPABILITY_DISABLED,
                        "Install unknown apps permission is not granted for Ensemble.",
                    ),
                ),
            )
            return
        }

        val archivePackageName = try {
            @Suppress("DEPRECATION")
            appContext.packageManager.getPackageArchiveInfo(trimmed, 0)?.packageName
        } catch (_: Throwable) {
            null
        }

        val effectiveRequestId = requestId.ifBlank { "install_${generateNonce()}" }

        Thread({
            val installer = appContext.packageManager.packageInstaller
            var activeSession: ActiveInstallSession? = null
            try {
                val params = PackageInstaller.SessionParams(
                    PackageInstaller.SessionParams.MODE_FULL_INSTALL,
                ).apply {
                    setSize(file.length())
                    if (!archivePackageName.isNullOrEmpty()) {
                        setAppPackageName(archivePackageName)
                    }
                }
                val sessionId = installer.createSession(params)
                val nonce = generateNonce()
                val entry = ActiveInstallSession(
                    requestId = effectiveRequestId,
                    sessionId = sessionId,
                    nonce = nonce,
                    appContext = appContext,
                    activityProvider = activityProvider,
                    archivePackageName = archivePackageName,
                    callback = callback,
                )
                activeSession = entry
                sessionsById[sessionId] = entry
                sessionIdsByRequest[effectiveRequestId] = sessionId

                val session = installer.openSession(sessionId)
                entry.openSession = session

                session.openWrite("base.apk", 0, file.length()).use { out ->
                    FileInputStream(file).use { input ->
                        input.copyTo(out, bufferSize = 64 * 1024)
                    }
                    session.fsync(out)
                }

                // If cancelled while streaming the APK, abandon immediately without committing.
                if (entry.completed.get()) {
                    entry.cleanup(installer)
                    return@Thread
                }

                val statusIntent = Intent(appContext, InstallStatusReceiver::class.java).apply {
                    action = "dev.ensemble.ensemble_client.device.INSTALL_STATUS.$sessionId"
                    putExtra(InstallStatusReceiver.EXTRA_SESSION_ID, sessionId)
                    putExtra(InstallStatusReceiver.EXTRA_NONCE, nonce)
                }
                val requestCode = nextRequestCode.getAndIncrement()
                // PackageInstaller requires a mutable PendingIntent on API 31+ to populate EXTRA_STATUS / EXTRA_INTENT.
                val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pendingIntent = PendingIntent.getBroadcast(
                    appContext,
                    requestCode,
                    statusIntent,
                    piFlags,
                )

                val effectiveTimeoutMs = timeoutMs.toLong()
                val timeout = Runnable {
                    if (entry.completed.compareAndSet(false, true)) {
                        entry.cleanup(installer)
                        callback(
                            Result.failure(
                                DeviceToolException(
                                    DeviceErrorCodes.TIMEOUT,
                                    "Timed out waiting for package installation confirmation.",
                                ),
                            ),
                        )
                    }
                }
                entry.timeoutRunnable = timeout
                mainHandler.postDelayed(timeout, effectiveTimeoutMs)

                session.commit(pendingIntent.intentSender)
                session.close()
                entry.openSession = null
            } catch (t: Throwable) {
                val entry = activeSession
                if (entry != null) {
                    if (entry.completed.compareAndSet(false, true)) {
                        entry.cleanup(installer)
                        callback(
                            Result.failure(
                                DeviceToolException(
                                    DeviceErrorCodes.EXECUTION_FAILED,
                                    t.message ?: "Failed to stage APK install session.",
                                ),
                            ),
                        )
                    }
                } else {
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                t.message ?: "Failed to stage APK install session.",
                            ),
                        ),
                    )
                }
            }
        }, "EnsembleAppInstall").start()
    }

    fun cancelInstall(appContext: Context, requestId: String): Boolean {
        val installer = appContext.packageManager.packageInstaller
        val targets: List<ActiveInstallSession> = if (requestId.isBlank()) {
            sessionsById.values.toList()
        } else {
            val sessionId = sessionIdsByRequest[requestId] ?: return false
            listOfNotNull(sessionsById[sessionId])
        }
        var cancelledAny = false
        for (entry in targets) {
            if (entry.completed.compareAndSet(false, true)) {
                cancelledAny = true
                entry.cleanup(installer)
                entry.callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.CANCELLED,
                            "app_install cancelled.",
                        ),
                    ),
                )
            }
        }
        return cancelledAny
    }

    fun handleInstallStatusBroadcast(
        appContext: Context,
        sessionId: Int,
        nonce: String?,
        intent: Intent,
    ) {
        if (sessionId < 0 || nonce.isNullOrEmpty()) return
        val entry = sessionsById[sessionId] ?: return
        if (!MessageDigest.isEqual(
                entry.nonce.toByteArray(Charsets.UTF_8),
                nonce.toByteArray(Charsets.UTF_8),
            )
        ) {
            return
        }
        if (entry.completed.get()) return

        val status = intent.getIntExtra(
            PackageInstaller.EXTRA_STATUS,
            PackageInstaller.STATUS_FAILURE,
        )
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            val confirmIntent = extractParcelableIntent(intent)
            if (confirmIntent == null) {
                if (entry.completed.compareAndSet(false, true)) {
                    entry.cleanup(appContext.packageManager.packageInstaller)
                    entry.callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                "PackageInstaller requested user action without a confirmation intent.",
                            ),
                        ),
                    )
                }
                return
            }
            try {
                val act = entry.activityProvider()
                if (act != null && !act.isFinishing && !act.isDestroyed) {
                    act.startActivity(confirmIntent)
                } else {
                    confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    entry.appContext.startActivity(confirmIntent)
                }
            } catch (t: Throwable) {
                if (entry.completed.compareAndSet(false, true)) {
                    entry.cleanup(appContext.packageManager.packageInstaller)
                    entry.callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                t.message ?: "Unable to launch package installer confirmation.",
                            ),
                        ),
                    )
                }
            }
            return
        }

        if (!entry.completed.compareAndSet(false, true)) return
        entry.cleanup(null)
        val msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
        val pkg = intent.getStringExtra(PackageInstaller.EXTRA_PACKAGE_NAME)
            ?: entry.archivePackageName
        when (status) {
            PackageInstaller.STATUS_SUCCESS -> {
                entry.callback(
                    Result.success(
                        mapOf(
                            "installed" to true,
                            "packageName" to pkg,
                        ),
                    ),
                )
            }
            PackageInstaller.STATUS_FAILURE_ABORTED -> {
                entry.callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.DENIED_BY_USER,
                            msg ?: "Package installation cancelled by user.",
                        ),
                    ),
                )
            }
            else -> {
                entry.callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            msg ?: "Package installation failed (status=$status).",
                        ),
                    ),
                )
            }
        }
    }

    private fun generateNonce(): String {
        val bytes = ByteArray(16)
        secureRandom.nextBytes(bytes)
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            sb.append(String.format("%02x", b))
        }
        return sb.toString()
    }

    private fun extractParcelableIntent(intent: Intent): Intent? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_INTENT)
        }
    }
}
