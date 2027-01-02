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
import java.util.concurrent.atomic.AtomicLong

class DeviceForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannels()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannels()
        val action = intent?.action
        when (action) {
            ACTION_STOP_SERVICE -> {
                cancelStopFallback()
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
                    updateApprovalNotification(
                        pendingApprovals = pending,
                        approvalId = currentApprovalId,
                        approvalTitle = currentApprovalTitle,
                        approvalSummary = currentApprovalSummary,
                        approvalTimeoutMs = currentApprovalTimeoutMs,
                    )
                } finally {
                    projectionReadyLatch?.countDown()
                }
                return START_NOT_STICKY
            }
            ACTION_START, ACTION_UPDATE -> {
                cancelStopFallback()
                val status = intent.getStringExtra(EXTRA_STATUS) ?: ""
                val pending = intent.getIntExtra(EXTRA_PENDING_APPROVALS, 0)
                val approvalId = intent.getStringExtra(EXTRA_APPROVAL_ID)
                val approvalTitle = intent.getStringExtra(EXTRA_APPROVAL_TITLE)
                val approvalSummary = intent.getStringExtra(EXTRA_APPROVAL_SUMMARY)
                val approvalTimeoutMs = if (intent.hasExtra(EXTRA_APPROVAL_TIMEOUT_MS)) {
                    intent.getLongExtra(EXTRA_APPROVAL_TIMEOUT_MS, NO_APPROVAL_TIMEOUT_MS)
                } else {
                    NO_APPROVAL_TIMEOUT_MS
                }
                currentStatus = status
                currentPendingApprovals = pending
                currentApprovalId = approvalId
                currentApprovalTitle = approvalTitle
                currentApprovalSummary = approvalSummary
                currentApprovalTimeoutMs = approvalTimeoutMs
                val includeProjection =
                    EnsembleApplication.deviceChannelHandler(this).hasMediaProjectionConsent()
                startForegroundWithType(
                    status = status,
                    includeMediaProjection = includeProjection,
                )
                updateApprovalNotification(
                    pendingApprovals = pending,
                    approvalId = approvalId,
                    approvalTitle = approvalTitle,
                    approvalSummary = approvalSummary,
                    approvalTimeoutMs = approvalTimeoutMs,
                )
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
        cancelStopFallback()
        cancelApprovalTimeout()
        cancelApprovalNotification(this)
        super.onDestroy()
    }

    private fun stopForegroundAndSelf() {
        startRequested = false
        isRunning = false
        isRunningWithMediaProjection = false
        cancelApprovalTimeout()
        cancelApprovalNotification(this)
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
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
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
                enableLights(true)
                lightColor = COLOR_APPROVAL_ACCENT
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            }
            nm.createNotificationChannel(approval)
        }
    }

    private fun buildActiveNotification(status: String): Notification {
        val title = "Remote control active"
        val body = if (status.isBlank() || status == title) {
            "Connected and ready. Tap Stop to detach."
        } else {
            status
        }

        val openPendingIntent = buildOpenActivityPendingIntent(requestCode = 101)
        val stopIntent = Intent(this, DeviceNotificationReceiver::class.java).apply {
            action = ACTION_NOTIF_STOP
        }
        val stopPendingIntent = PendingIntent.getBroadcast(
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

        val builder = Notification.Builder(this, CHANNEL_ACTIVE)
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(COLOR_ACTIVE_ACCENT)
            .setSubText("Remote Control")
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(true)
            .setWhen(sessionStartedAtMs)
            .setUsesChronometer(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setContentIntent(openPendingIntent)
            .addAction(stopAction)
            .addAction(openAction)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private fun updateApprovalNotification(
        pendingApprovals: Int,
        approvalId: String?,
        approvalTitle: String?,
        approvalSummary: String?,
        approvalTimeoutMs: Long,
    ) {
        val nm = getSystemService(NotificationManager::class.java) ?: return
        if (pendingApprovals <= 0) {
            cancelApprovalTimeout()
            nm.cancel(NOTIFICATION_ID_APPROVAL)
            return
        }

        val title = if (!approvalTitle.isNullOrBlank()) {
            "Approval needed · $approvalTitle"
        } else {
            "Approval needed"
        }
        val detail = when {
            !approvalSummary.isNullOrBlank() && pendingApprovals == 1 -> approvalSummary
            !approvalSummary.isNullOrBlank() ->
                "$approvalSummary (+${pendingApprovals - 1} more)"
            pendingApprovals == 1 -> "1 remote control action requires your approval."
            else -> "$pendingApprovals remote control actions require your approval."
        }
        val text = if (approvalTimeoutMs <= 0L) {
            "$detail\nPaused until you choose Allow or Deny."
        } else {
            detail
        }

        val openPendingIntent = buildOpenActivityPendingIntent(requestCode = 104)
        val allowIntent = Intent(this, DeviceNotificationReceiver::class.java).apply {
            action = ACTION_APPROVAL_ALLOW
            if (!approvalId.isNullOrBlank()) {
                putExtra(EXTRA_APPROVAL_ID, approvalId)
            }
        }
        val denyIntent = Intent(this, DeviceNotificationReceiver::class.java).apply {
            action = ACTION_APPROVAL_DENY
            if (!approvalId.isNullOrBlank()) {
                putExtra(EXTRA_APPROVAL_ID, approvalId)
            }
        }
        val allowPendingIntent = PendingIntent.getBroadcast(
            this,
            201,
            allowIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val denyPendingIntent = PendingIntent.getBroadcast(
            this,
            202,
            denyIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val allowAction = Notification.Action.Builder(
            null,
            "Allow",
            allowPendingIntent,
        ).build()
        val denyAction = Notification.Action.Builder(
            null,
            "Deny",
            denyPendingIntent,
        ).build()

        val notification = Notification.Builder(this, CHANNEL_APPROVAL)
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(COLOR_APPROVAL_ACCENT)
            .setSubText("Action paused")
            .setContentTitle(title)
            .setContentText(detail)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setOngoing(true)
            .setAutoCancel(false)
            .setShowWhen(true)
            .setWhen(System.currentTimeMillis())
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setCategory(Notification.CATEGORY_REMINDER)
            .setContentIntent(openPendingIntent)
            .addAction(denyAction)
            .addAction(allowAction)
            .build()
        nm.notify(NOTIFICATION_ID_APPROVAL, notification)

        if (approvalTimeoutMs > 0L) {
            scheduleApprovalTimeout(
                appContext = applicationContext,
                approvalId = approvalId,
                timeoutMs = approvalTimeoutMs,
            )
        } else {
            cancelApprovalTimeout()
        }
    }

    private fun buildOpenActivityPendingIntent(requestCode: Int): PendingIntent {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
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
        const val ACTION_STOP_SERVICE = "dev.ensemble.ensemble_client.device.ACTION_STOP_SERVICE"
        const val ACTION_PROMOTE_PROJECTION =
            "dev.ensemble.ensemble_client.device.ACTION_PROMOTE_PROJECTION"

        const val ACTION_NOTIF_STOP = "dev.ensemble.ensemble_client.device.ACTION_NOTIF_STOP"
        const val ACTION_APPROVAL_ALLOW = "dev.ensemble.ensemble_client.device.ACTION_APPROVAL_ALLOW"
        const val ACTION_APPROVAL_DENY = "dev.ensemble.ensemble_client.device.ACTION_APPROVAL_DENY"

        const val EXTRA_STATUS = "status"
        const val EXTRA_PENDING_APPROVALS = "pendingApprovals"
        const val EXTRA_APPROVAL_ID = "approvalId"
        const val EXTRA_APPROVAL_TITLE = "approvalTitle"
        const val EXTRA_APPROVAL_SUMMARY = "approvalSummary"
        const val EXTRA_APPROVAL_TIMEOUT_MS = "approvalTimeoutMs"
        private const val NO_APPROVAL_TIMEOUT_MS = 0L
        private const val COLOR_ACTIVE_ACCENT = 0xFF10B981.toInt()
        private const val COLOR_APPROVAL_ACCENT = 0xFFF59E0B.toInt()

        private val mainHandler = Handler(Looper.getMainLooper())
        private val approvalEpoch = AtomicLong(0)

        @Volatile
        private var sessionStartedAtMs: Long = System.currentTimeMillis()

        @Volatile
        private var stopFallbackRunnable: Runnable? = null

        @Volatile
        private var approvalTimeoutRunnable: Runnable? = null

        @Volatile
        private var currentStatus: String = ""

        @Volatile
        private var currentPendingApprovals: Int = 0

        @Volatile
        private var currentApprovalId: String? = null

        @Volatile
        private var currentApprovalTitle: String? = null

        @Volatile
        private var currentApprovalSummary: String? = null

        @Volatile
        private var currentApprovalTimeoutMs: Long = NO_APPROVAL_TIMEOUT_MS

        @Volatile
        private var startRequested: Boolean = false

        @Volatile
        private var isRunning: Boolean = false

        @Volatile
        private var isRunningWithMediaProjection: Boolean = false

        @Volatile
        private var projectionReadyLatch: CountDownLatch? = null

        fun start(context: Context, status: String) {
            if (!startRequested && !isRunning) {
                sessionStartedAtMs = System.currentTimeMillis()
            }
            startRequested = true
            val intent = Intent(context, DeviceForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_STATUS, status)
                putExtra(EXTRA_PENDING_APPROVALS, currentPendingApprovals)
            }
            context.startForegroundService(intent)
        }

        fun update(
            context: Context,
            status: String,
            pendingApprovals: Int,
            approvalId: String? = null,
            approvalTitle: String? = null,
            approvalSummary: String? = null,
            approvalTimeoutMs: Long? = null,
        ) {
            startRequested = true
            val intent = Intent(context, DeviceForegroundService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_STATUS, status)
                putExtra(EXTRA_PENDING_APPROVALS, pendingApprovals)
                if (!approvalId.isNullOrBlank()) {
                    putExtra(EXTRA_APPROVAL_ID, approvalId)
                }
                if (!approvalTitle.isNullOrBlank()) {
                    putExtra(EXTRA_APPROVAL_TITLE, approvalTitle)
                }
                if (!approvalSummary.isNullOrBlank()) {
                    putExtra(EXTRA_APPROVAL_SUMMARY, approvalSummary)
                }
                putExtra(EXTRA_APPROVAL_TIMEOUT_MS, approvalTimeoutMs ?: NO_APPROVAL_TIMEOUT_MS)
            }
            context.startForegroundService(intent)
        }

        fun stop(context: Context) {
            val shouldStopService = isRunning || startRequested
            startRequested = false
            currentStatus = ""
            currentPendingApprovals = 0
            currentApprovalId = null
            currentApprovalTitle = null
            currentApprovalSummary = null
            currentApprovalTimeoutMs = NO_APPROVAL_TIMEOUT_MS
            cancelApprovalTimeout()
            cancelApprovalNotification(context)
            if (!shouldStopService) {
                val nm = context.getSystemService(NotificationManager::class.java)
                nm?.cancel(NOTIFICATION_ID_ACTIVE)
                return
            }
            val intent = Intent(context, DeviceForegroundService::class.java).apply {
                action = ACTION_STOP_SERVICE
            }
            context.startService(intent)
        }

        fun handleStopAction(appContext: Context) {
            val handler = EnsembleApplication.deviceChannelHandler(appContext)
            handler.releaseScreenCapture()
            cancelApprovalTimeout()
            cancelApprovalNotification(appContext)
            handler.notifyNotificationAction("stop")
            // Dart's stopAll() normally calls stopForeground(); this fallback ensures we
            // still stop cleanly if the Flutter engine isn't active.
            val fallback = Runnable { stop(appContext) }
            cancelStopFallback()
            stopFallbackRunnable = fallback
            mainHandler.postDelayed(fallback, 1_500L)
        }

        fun handleApprovalAction(appContext: Context, approvalId: String?, decision: String) {
            cancelApprovalTimeout()
            cancelApprovalNotification(appContext)
            val effectiveId = approvalId?.takeIf { it.isNotBlank() } ?: currentApprovalId
            if (effectiveId == currentApprovalId) {
                currentApprovalId = null
            }
            val normalizedDecision = if (decision == "allow") "allow" else "deny"
            EnsembleApplication.deviceChannelHandler(appContext)
                .notifyApprovalAction(effectiveId, normalizedDecision)
        }

        private fun scheduleApprovalTimeout(
            appContext: Context,
            approvalId: String?,
            timeoutMs: Long,
        ) {
            cancelApprovalTimeout()
            val epoch = approvalEpoch.incrementAndGet()
            val effectiveDelay = timeoutMs.coerceAtLeast(1_000L)
            val runnable = Runnable {
                if (approvalEpoch.get() != epoch) return@Runnable
                cancelApprovalNotification(appContext)
                val targetId = approvalId?.takeIf { it.isNotBlank() } ?: currentApprovalId
                if (targetId == currentApprovalId) {
                    currentApprovalId = null
                }
                EnsembleApplication.deviceChannelHandler(appContext)
                    .notifyApprovalAction(targetId, "deny", timedOut = true)
            }
            approvalTimeoutRunnable = runnable
            mainHandler.postDelayed(runnable, effectiveDelay)
        }

        private fun cancelApprovalTimeout() {
            approvalEpoch.incrementAndGet()
            approvalTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
            approvalTimeoutRunnable = null
        }

        private fun cancelStopFallback() {
            stopFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
            stopFallbackRunnable = null
        }

        private fun cancelApprovalNotification(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java)
            nm?.cancel(NOTIFICATION_ID_APPROVAL)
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
