package dev.ensemble.ensemble_client.device

import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.atomic.AtomicBoolean

object AppManager {

    private val mainHandler = Handler(Looper.getMainLooper())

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
            val launchIntent = context.packageManager.getLaunchIntentForPackage(trimmed)
            if (launchIntent == null) {
                return Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.EXECUTION_FAILED,
                        "Package '$trimmed' is not installed or has no launchable activity.",
                    ),
                )
            }
            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                context.startActivity(launchIntent)
                Result.success(mapOf("launched" to true, "target" to trimmed))
            } catch (t: Throwable) {
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.EXECUTION_FAILED,
                        t.message ?: "Failed to launch package '$trimmed'.",
                    ),
                )
            }
        }
    }

    fun install(
        appContext: Context,
        activityProvider: () -> Activity?,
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

        Thread({
            var session: PackageInstaller.Session? = null
            var sessionId = -1
            val completed = AtomicBoolean(false)
            var receiver: BroadcastReceiver? = null
            var timeoutRunnable: Runnable? = null

            fun cleanup() {
                timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
                timeoutRunnable = null
                receiver?.let { r ->
                    try {
                        appContext.unregisterReceiver(r)
                    } catch (_: Throwable) {}
                }
                receiver = null
            }

            try {
                val installer = appContext.packageManager.packageInstaller
                val params = PackageInstaller.SessionParams(
                    PackageInstaller.SessionParams.MODE_FULL_INSTALL,
                ).apply {
                    setSize(file.length())
                    if (!archivePackageName.isNullOrEmpty()) {
                        setAppPackageName(archivePackageName)
                    }
                }
                sessionId = installer.createSession(params)
                session = installer.openSession(sessionId)

                session.openWrite("base.apk", 0, file.length()).use { out ->
                    FileInputStream(file).use { input ->
                        input.copyTo(out, bufferSize = 64 * 1024)
                    }
                    session.fsync(out)
                }

                val action = "dev.ensemble.ensemble_client.device.INSTALL_STATUS.$sessionId"
                val receiverInstance = object : BroadcastReceiver() {
                    override fun onReceive(context: Context?, intent: Intent?) {
                        if (intent == null) return
                        val status = intent.getIntExtra(
                            PackageInstaller.EXTRA_STATUS,
                            PackageInstaller.STATUS_FAILURE,
                        )
                        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                            val confirmIntent = extractParcelableIntent(intent)
                            if (confirmIntent == null) {
                                if (completed.compareAndSet(false, true)) {
                                    cleanup()
                                    callback(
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
                                val act = activityProvider()
                                if (act != null && !act.isFinishing && !act.isDestroyed) {
                                    act.startActivity(confirmIntent)
                                } else {
                                    confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    appContext.startActivity(confirmIntent)
                                }
                            } catch (t: Throwable) {
                                if (completed.compareAndSet(false, true)) {
                                    cleanup()
                                    callback(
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

                        if (!completed.compareAndSet(false, true)) return
                        cleanup()
                        val msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                        val pkg = intent.getStringExtra(PackageInstaller.EXTRA_PACKAGE_NAME)
                            ?: archivePackageName
                        when (status) {
                            PackageInstaller.STATUS_SUCCESS -> {
                                callback(
                                    Result.success(
                                        mapOf(
                                            "installed" to true,
                                            "packageName" to pkg,
                                        ),
                                    ),
                                )
                            }
                            PackageInstaller.STATUS_FAILURE_ABORTED -> {
                                callback(
                                    Result.failure(
                                        DeviceToolException(
                                            DeviceErrorCodes.DENIED_BY_USER,
                                            msg ?: "Package installation cancelled by user.",
                                        ),
                                    ),
                                )
                            }
                            else -> {
                                callback(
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
                }
                receiver = receiverInstance

                val filter = IntentFilter(action)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    appContext.registerReceiver(receiverInstance, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    @Suppress("UnspecifiedRegisterReceiverFlag")
                    appContext.registerReceiver(receiverInstance, filter)
                }

                val statusIntent = Intent(action).setPackage(appContext.packageName)
                val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pendingIntent = PendingIntent.getBroadcast(
                    appContext,
                    sessionId,
                    statusIntent,
                    piFlags,
                )

                val effectiveTimeoutMs = timeoutMs.toLong().coerceAtLeast(10_000L)
                val timeout = Runnable {
                    if (completed.compareAndSet(false, true)) {
                        cleanup()
                        try {
                            installer.abandonSession(sessionId)
                        } catch (_: Throwable) {}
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
                timeoutRunnable = timeout
                mainHandler.postDelayed(timeout, effectiveTimeoutMs)

                session.commit(pendingIntent.intentSender)
                session.close()
                session = null
            } catch (t: Throwable) {
                if (completed.compareAndSet(false, true)) {
                    cleanup()
                    try {
                        session?.abandon()
                    } catch (_: Throwable) {}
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

    private fun extractParcelableIntent(intent: Intent): Intent? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_INTENT)
        }
    }
}
