package dev.ensemble.ensemble_client.device

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import dev.ensemble.ensemble_client.EnsembleApplication
import dev.ensemble.ensemble_client.MainActivity
import dev.ensemble.ensemble_client.R
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class DeviceForegroundService : Service() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var stopFallbackRunnable: Runnable? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannels()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannels()
        val action = intent?.action
        when (action) {
            ACTION_STOP -> {
                handleUserStopAction()
                return START_NOT_STICKY
            }
            ACTION_STOP_SERVICE -> {
                stopFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
                stopFallbackRunnable = null
                stopForegroundAndSelf()
                return START_NOT_STICKY
            }
            ACTION_PROMOTE_PROJECTION -> {
                val status = intent.getStringExtra(EXTRA_STATUS) ?: currentStatus
                val pending = intent.getIntExtra(EXTRA_PENDING_APPROVALS, currentPendingApprovals)
                currentStatus = status
                currentPendingApprovals = pending
                try {
                    startForegroundWithType(
                        status = status,
                        includeMediaProjection = true,
                    )
                    updateApprovalNotification(pending)
                } finally {
                    projectionReadyLatch?.countDown()
                }
                return START_NOT_STICKY
            }
            ACTION_START, ACTION_UPDATE -> {
                stopFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
                stopFallbackRunnable = null
                val status = intent.getStringExtra(EXTRA_STATUS) ?: ""
                val pending = intent.getIntExtra(EXTRA_PENDING_APPROVALS, 0)
                currentStatus = status
                currentPendingApprovals = pending
                val includeProjection =
                    EnsembleApplication.deviceChannelHandler(this).hasMediaProjectionConsent()
                startForegroundWithType(
                    status = status,
                    includeMediaProjection = includeProjection,
                )
                updateApprovalNotification(pending)
                if (includeProjection) {
                    projectionReadyLatch?.countDown()
                }
                return START_NOT_STICKY
            }
            else -> {
                stopForegroundAndSelf()
                return START_NOT_STICKY
            }
        }
    }

    override fun onDestroy() {
        startRequested = false
        isRunning = false
        isRunningWithMediaProjection = false
        stopFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
        stopFallbackRunnable = null
        cancelApprovalNotification()
        super.onDestroy()
    }

    private fun handleUserStopAction() {
        val handler = EnsembleApplication.deviceChannelHandler(this)
        handler.releaseScreenCapture()
        handler.notifyNotificationAction("stop")
        // Dart's stopAll() normally calls stopForeground(); this fallback ensures we
        // still stop cleanly if the Flutter engine isn't active.
        val fallback = Runnable { stopForegroundAndSelf() }
        stopFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
        stopFallbackRunnable = fallback
        mainHandler.postDelayed(fallback, 1_500L)
    }

    private fun stopForegroundAndSelf() {
        startRequested = false
        isRunning = false
        isRunningWithMediaProjection = false
        cancelApprovalNotification()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun startForegroundWithType(status: String, includeMediaProjection: Boolean) {
        val notification = buildActiveNotification(status)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val type = if (includeMediaProjection) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                } else {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                }
                startForeground(NOTIFICATION_ID_ACTIVE, notification, type)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && includeMediaProjection) {
                startForeground(
                    NOTIFICATION_ID_ACTIVE,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION,
                )
            } else {
                startForeground(NOTIFICATION_ID_ACTIVE, notification)
            }
            isRunning = true
            isRunningWithMediaProjection = includeMediaProjection
        } catch (_: Throwable) {
            isRunning = false
            isRunningWithMediaProjection = false
        }
    }

    private fun ensureChannels() {
        val nm = getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ACTIVE) == null) {
            val active = NotificationChannel(
                CHANNEL_ACTIVE,
                "Remote Control Session",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Shown while Ensemble Remote Control is active."
                setShowBadge(false)
            }
            nm.createNotificationChannel(active)
        }
        if (nm.getNotificationChannel(CHANNEL_APPROVAL) == null) {
            val approval = NotificationChannel(
                CHANNEL_APPROVAL,
                "Remote Control Approvals",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = "Heads-up alerts when a remote control action requires your approval."
                enableVibration(true)
            }
            nm.createNotificationChannel(approval)
        }
    }

    private fun buildActiveNotification(status: String): Notification {
        val title = if (status.isBlank()) {
            "Remote control active"
        } else {
            "Remote control active · $status"
        }

        val openPendingIntent = buildOpenActivityPendingIntent(requestCode = 101)
        val stopIntent = Intent(this, DeviceForegroundService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPendingIntent = PendingIntent.getService(
            this,
            102,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val stopAction = Notification.Action.Builder(
            null,
            "Stop",
            stopPendingIntent,
        ).build()

        val openAction = Notification.Action.Builder(
            null,
            "Open",
            buildOpenActivityPendingIntent(requestCode = 103),
        ).build()

        return Notification.Builder(this, CHANNEL_ACTIVE)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText("Tap Open to view session or Stop to detach.")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setContentIntent(openPendingIntent)
            .addAction(stopAction)
            .addAction(openAction)
            .build()
    }

    private fun updateApprovalNotification(pendingApprovals: Int) {
        val nm = getSystemService(NotificationManager::class.java) ?: return
        if (pendingApprovals <= 0) {
            nm.cancel(NOTIFICATION_ID_APPROVAL)
            return
        }
        val text = if (pendingApprovals == 1) {
            "1 remote control action requires your approval."
        } else {
            "$pendingApprovals remote control actions require your approval."
        }
        val openPendingIntent = buildOpenActivityPendingIntent(requestCode = 104)
        val notification = Notification.Builder(this, CHANNEL_APPROVAL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Approval needed")
            .setContentText(text)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_CALL)
            .setContentIntent(openPendingIntent)
            .build()
        nm.notify(NOTIFICATION_ID_APPROVAL, notification)
    }

    private fun cancelApprovalNotification() {
        val nm = getSystemService(NotificationManager::class.java) ?: return
        nm.cancel(NOTIFICATION_ID_APPROVAL)
    }

    private fun buildOpenActivityPendingIntent(requestCode: Int): PendingIntent {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_NOTIFICATION_ACTION, "open")
        }
        return PendingIntent.getActivity(
            this,
            requestCode,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        const val CHANNEL_ACTIVE = "ensemble_device_control_active"
        const val CHANNEL_APPROVAL = "ensemble_device_control_approval"
        const val NOTIFICATION_ID_ACTIVE = 4101
        const val NOTIFICATION_ID_APPROVAL = 4102

        const val ACTION_START = "dev.ensemble.ensemble_client.device.ACTION_START"
        const val ACTION_UPDATE = "dev.ensemble.ensemble_client.device.ACTION_UPDATE"
        const val ACTION_STOP = "dev.ensemble.ensemble_client.device.ACTION_STOP"
        const val ACTION_STOP_SERVICE = "dev.ensemble.ensemble_client.device.ACTION_STOP_SERVICE"
        const val ACTION_PROMOTE_PROJECTION =
            "dev.ensemble.ensemble_client.device.ACTION_PROMOTE_PROJECTION"

        const val EXTRA_STATUS = "status"
        const val EXTRA_PENDING_APPROVALS = "pendingApprovals"
        const val EXTRA_NOTIFICATION_ACTION = "ensemble.device_notification_action"

        @Volatile
        private var currentStatus: String = ""

        @Volatile
        private var currentPendingApprovals: Int = 0

        @Volatile
        private var startRequested: Boolean = false

        @Volatile
        private var isRunning: Boolean = false

        @Volatile
        private var isRunningWithMediaProjection: Boolean = false

        @Volatile
        private var projectionReadyLatch: CountDownLatch? = null

        fun start(context: Context, status: String) {
            startRequested = true
            val intent = Intent(context, DeviceForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_STATUS, status)
                putExtra(EXTRA_PENDING_APPROVALS, currentPendingApprovals)
            }
            context.startForegroundService(intent)
        }

        fun update(context: Context, status: String, pendingApprovals: Int) {
            startRequested = true
            val intent = Intent(context, DeviceForegroundService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_STATUS, status)
                putExtra(EXTRA_PENDING_APPROVALS, pendingApprovals)
            }
            context.startForegroundService(intent)
        }

        fun stop(context: Context) {
            val shouldStopService = isRunning || startRequested
            startRequested = false
            currentStatus = ""
            currentPendingApprovals = 0
            if (!shouldStopService) {
                val nm = context.getSystemService(NotificationManager::class.java)
                nm?.cancel(NOTIFICATION_ID_APPROVAL)
                nm?.cancel(NOTIFICATION_ID_ACTIVE)
                return
            }
            val intent = Intent(context, DeviceForegroundService::class.java).apply {
                action = ACTION_STOP_SERVICE
            }
            context.startService(intent)
        }

        /**
         * Ensures the foreground service is running with mediaProjection type before
         * MediaProjectionManager.getMediaProjection() is invoked (required on Android 14+).
         * Must be called off the main thread.
         */
        fun ensureRunningForProjection(context: Context) {
            if (isRunning && isRunningWithMediaProjection) return
            startRequested = true
            val latch = CountDownLatch(1)
            projectionReadyLatch = latch
            val intent = Intent(context, DeviceForegroundService::class.java).apply {
                action = ACTION_PROMOTE_PROJECTION
                putExtra(EXTRA_STATUS, currentStatus)
                putExtra(EXTRA_PENDING_APPROVALS, currentPendingApprovals)
            }
            context.startForegroundService(intent)
            try {
                latch.await(2_000L, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
            } finally {
                if (projectionReadyLatch === latch) {
                    projectionReadyLatch = null
                }
            }
        }
    }
}
