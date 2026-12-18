package dev.ensemble.ensemble_client.device

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Display
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean

class DeviceChannelHandler(private val appContext: Context) : MethodChannel.MethodCallHandler {

    private data class PendingSettingsRequest(
        val capability: String,
        val result: MethodChannel.Result,
        var sawPause: Boolean = false,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val screenCaptureManager = ScreenCaptureManager(appContext)
    private var activityRef: WeakReference<Activity>? = null
    private var boundMessenger: io.flutter.plugin.common.BinaryMessenger? = null
    private var channel: MethodChannel? = null
    private var pendingNotificationPermissionResult: ((Boolean) -> Unit)? = null
    private var pendingSettingsRequest: PendingSettingsRequest? = null
    private var activeDialogHandle: ActivePermissionDialogHandle? = null
    private var promptedNotificationsOnce = false

    init {
        screenCaptureManager.onProjectionStopped = {
            notifyCapabilitiesChanged()
        }
    }

    fun bind(engine: FlutterEngine): MethodChannel {
        val messenger = engine.dartExecutor.binaryMessenger
        val existing = channel
        if (existing != null && boundMessenger === messenger) return existing
        existing?.setMethodCallHandler(null)
        val created = MethodChannel(messenger, CHANNEL_NAME)
        created.setMethodCallHandler(this)
        boundMessenger = messenger
        channel = created
        return created
    }

    fun setActivity(activity: Activity) {
        activityRef = WeakReference(activity)
    }

    fun onActivityPaused(activity: Activity) {
        if (activityRef?.get() === activity) {
            pendingSettingsRequest?.sawPause = true
        }
    }

    fun onActivityResumed(activity: Activity) {
        setActivity(activity)
        val pending = pendingSettingsRequest
        if (pending != null && pending.sawPause) {
            pendingSettingsRequest = null
            val granted = isCapabilityGranted(pending.capability)
            pending.result.success(granted)
        }
        mainHandler.post {
            channel?.invokeMethod("onAppResumed", null)
        }
    }

    fun clearActivity(activity: Activity) {
        if (activityRef?.get() === activity) {
            dismissActiveDialog()
            activityRef = null
            if (activity.isFinishing) {
                val pendingSettings = pendingSettingsRequest
                pendingSettingsRequest = null
                pendingSettings?.result?.success(false)
                val pendingNotif = pendingNotificationPermissionResult
                pendingNotificationPermissionResult = null
                pendingNotif?.invoke(false)
            }
        }
    }

    fun notifyCapabilitiesChanged() {
        mainHandler.post {
            channel?.invokeMethod("onCapabilitiesChanged", null)
        }
    }

    fun hasMediaProjectionConsent(): Boolean = screenCaptureManager.hasMediaProjectionConsent()

    fun releaseScreenCapture() {
        screenCaptureManager.releaseProjection()
    }

    fun notifyNotificationAction(action: String) {
        mainHandler.post {
            channel?.invokeMethod(
                "onNotificationAction",
                mapOf("action" to action),
            )
        }
    }

    fun notifyApprovalAction(
        approvalId: String?,
        decision: String,
        timedOut: Boolean = false,
    ) {
        mainHandler.post {
            channel?.invokeMethod(
                "onApprovalAction",
                mapOf(
                    "approvalId" to approvalId,
                    "decision" to decision,
                    "timedOut" to timedOut,
                ),
            )
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        return screenCaptureManager.handleActivityResult(requestCode, resultCode, data)
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE_POST_NOTIFICATIONS) return false
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val cb = pendingNotificationPermissionResult
        pendingNotificationPermissionResult = null
        cb?.invoke(granted)
        return true
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startForeground" -> {
                val status = call.argument<String>("status") ?: ""
                maybePromptNotificationsOnStart()
                DeviceForegroundService.start(appContext, status)
                result.success(true)
            }

            "updateForeground" -> {
                val status = call.argument<String>("status") ?: ""
                val pending = (call.argument<Number>("pendingApprovals")?.toInt() ?: 0).coerceAtLeast(0)
                val approvalId = call.argument<String>("approvalId")
                val approvalTitle = call.argument<String>("approvalTitle")
                val approvalSummary = call.argument<String>("approvalSummary")
                val approvalTimeoutMs = call.argument<Number>("approvalTimeoutMs")?.toLong()
                DeviceForegroundService.update(
                    context = appContext,
                    status = status,
                    pendingApprovals = pending,
                    approvalId = approvalId,
                    approvalTitle = approvalTitle,
                    approvalSummary = approvalSummary,
                    approvalTimeoutMs = approvalTimeoutMs,
                )
                result.success(true)
            }

            "stopForeground" -> {
                screenCaptureManager.releaseProjection()
                DeviceForegroundService.stop(appContext)
                result.success(true)
            }

            "capabilityStatus" -> {
                val capability = call.argument<String>("capability") ?: ""
                result.success(getCapabilityStatus(capability))
            }

            "requestCapability" -> {
                val capability = call.argument<String>("capability") ?: ""
                handleRequestCapability(capability, result)
            }

            "showPermissionPrompt" -> {
                val capability = call.argument<String>("capability") ?: ""
                val title = call.argument<String>("title") ?: ""
                val message = call.argument<String>("message") ?: ""
                val positiveLabel = call.argument<String>("positiveLabel") ?: "Continue"
                val negativeLabel = call.argument<String>("negativeLabel") ?: "Skip"
                showPermissionPromptDialog(
                    capability = capability,
                    title = title,
                    message = message,
                    positiveLabel = positiveLabel,
                    negativeLabel = negativeLabel,
                    result = result,
                )
            }

            "showPermissionSummary" -> {
                val title = call.argument<String>("title") ?: "Remote control active"
                val message = call.argument<String>("message") ?: ""
                val buttonLabel = call.argument<String>("buttonLabel") ?: "OK"
                showPermissionSummaryDialog(
                    title = title,
                    message = message,
                    buttonLabel = buttonLabel,
                    result = result,
                )
            }

            "dismissPermissionDialog" -> {
                dismissActiveDialog()
                result.success(true)
            }

            "screen_capture" -> {
                val displayId = (call.argument<Number>("display")?.toInt() ?: Display.DEFAULT_DISPLAY)
                val maxWidth = (call.argument<Number>("maxWidth")?.toInt() ?: 1600)
                screenCaptureManager.capture(displayId, maxWidth) { res ->
                    replyResult(result, res) { frame ->
                        mapOf(
                            "bytes" to frame.bytes,
                            "width" to frame.width,
                            "height" to frame.height,
                            "screenWidth" to frame.screenWidth,
                            "screenHeight" to frame.screenHeight,
                            "scale" to frame.scale,
                            "display" to frame.display,
                            "mimeType" to frame.mimeType,
                        )
                    }
                }
            }

            "input_click" -> {
                val service = requireAccessibility(result) ?: return
                val x = call.argument<Number>("x")?.toFloat()
                val y = call.argument<Number>("y")?.toFloat()
                if (x == null || y == null) {
                    result.error(DeviceErrorCodes.INVALID_ARGS, "input_click requires numeric x and y.", null)
                    return
                }
                val button = call.argument<String>("button") ?: "left"
                val count = (call.argument<Number>("count")?.toInt() ?: 1).coerceAtLeast(1)
                service.performClick(x, y, button, count) { res ->
                    replyResult(result, res) { true }
                }
            }

            "input_type" -> {
                val service = requireAccessibility(result) ?: return
                val text = call.argument<String>("text")
                if (text == null) {
                    result.error(DeviceErrorCodes.INVALID_ARGS, "input_type requires 'text'.", null)
                    return
                }
                service.performInputType(text) { res ->
                    replyResult(result, res) { true }
                }
            }

            "input_key" -> {
                val service = requireAccessibility(result) ?: return
                val keys = call.argument<String>("keys")
                if (keys.isNullOrBlank()) {
                    result.error(DeviceErrorCodes.INVALID_ARGS, "input_key requires non-empty 'keys'.", null)
                    return
                }
                service.performInputKey(keys) { res ->
                    replyResult(result, res) { true }
                }
            }

            "input_scroll" -> {
                val service = requireAccessibility(result) ?: return
                val x = call.argument<Number>("x")?.toFloat()
                val y = call.argument<Number>("y")?.toFloat()
                val dx = call.argument<Number>("dx")?.toFloat()
                val dy = call.argument<Number>("dy")?.toFloat()
                if (x == null || y == null || dx == null || dy == null) {
                    result.error(
                        DeviceErrorCodes.INVALID_ARGS,
                        "input_scroll requires numeric x, y, dx, and dy.",
                        null,
                    )
                    return
                }
                val metrics = screenCaptureManager.getScreenMetrics(Display.DEFAULT_DISPLAY)
                val w = metrics?.width ?: 1080
                val h = metrics?.height ?: 1920
                service.performScroll(x, y, dx, dy, w, h) { res ->
                    replyResult(result, res) { true }
                }
            }

            "input_drag" -> {
                val service = requireAccessibility(result) ?: return
                val x1 = call.argument<Number>("x1")?.toFloat()
                val y1 = call.argument<Number>("y1")?.toFloat()
                val x2 = call.argument<Number>("x2")?.toFloat()
                val y2 = call.argument<Number>("y2")?.toFloat()
                if (x1 == null || y1 == null || x2 == null || y2 == null) {
                    result.error(
                        DeviceErrorCodes.INVALID_ARGS,
                        "input_drag requires numeric x1, y1, x2, and y2.",
                        null,
                    )
                    return
                }
                val durationMs = call.argument<Number>("durationMs")?.toInt() ?: 300
                service.performDrag(x1, y1, x2, y2, durationMs) { res ->
                    replyResult(result, res) { true }
                }
            }

            "ui_tree" -> {
                val service = requireAccessibility(result) ?: return
                val maxDepth = call.argument<Number>("maxDepth")?.toInt() ?: 25
                val packageName = call.argument<String>("packageName")?.takeIf { it.isNotBlank() }
                val timeoutMs = call.argument<Number>("timeoutMs")?.toInt() ?: 120_000
                val metrics = screenCaptureManager.getScreenMetrics(Display.DEFAULT_DISPLAY)
                val w = metrics?.width ?: 1080
                val h = metrics?.height ?: 1920
                service.dumpUiTree(maxDepth, packageName, w, h, timeoutMs) { res ->
                    replyResult(result, res) { jsonStr ->
                        mapOf("json" to jsonStr)
                    }
                }
            }

            "ui_action" -> {
                val service = requireAccessibility(result) ?: return
                val nodeId = call.argument<String>("nodeId")
                val action = call.argument<String>("action")
                val text = call.argument<String>("text")
                if (nodeId.isNullOrBlank() || action.isNullOrBlank()) {
                    result.error(
                        DeviceErrorCodes.INVALID_ARGS,
                        "ui_action requires 'nodeId' and 'action'.",
                        null,
                    )
                    return
                }
                service.performUiAction(nodeId, action, text) { res ->
                    replyResult(result, res) { true }
                }
            }

            "app_launch" -> {
                val target = call.argument<String>("target") ?: ""
                val res = AppManager.launch(appContext, target)
                replyResult(result, res) { it }
            }

            "app_install" -> {
                val requestId = call.argument<String>("requestId") ?: ""
                val path = call.argument<String>("path") ?: ""
                val timeoutMs = call.argument<Number>("timeoutMs")?.toInt() ?: 120_000
                AppManager.install(
                    appContext = appContext,
                    activityProvider = { activityRef?.get() },
                    requestId = requestId,
                    apkPath = path,
                    timeoutMs = timeoutMs,
                ) { res ->
                    replyResult(result, res) { it }
                }
            }

            "cancelTool" -> {
                val requestId = call.argument<String>("requestId") ?: ""
                val tool = call.argument<String>("tool") ?: ""
                val cancelled = if (tool.isEmpty() || tool == "app_install") {
                    AppManager.cancelInstall(appContext, requestId)
                } else {
                    false
                }
                result.success(cancelled)
            }

            else -> result.notImplemented()
        }
    }

    private fun requireAccessibility(result: MethodChannel.Result): EnsembleAccessibilityService? {
        val service = EnsembleAccessibilityService.instance
        if (service == null) {
            result.error(
                DeviceErrorCodes.CAPABILITY_DISABLED,
                accessibilityMissingHint(),
                null,
            )
            return null
        }
        return service
    }

    private fun getCapabilityStatus(capability: String): Map<String, Any?> {
        return when (capability) {
            "screen" -> {
                if (screenCaptureManager.hasMediaProjectionConsent()) {
                    mapOf("state" to "granted", "hint" to null)
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                    EnsembleAccessibilityService.isEnabled(appContext)
                ) {
                    mapOf(
                        "state" to "granted",
                        "hint" to "Using Accessibility screenshot fallback (Android 11+).",
                    )
                } else {
                    mapOf(
                        "state" to "missing",
                        "hint" to "Grant screen capture permission so Ensemble can capture frames.",
                    )
                }
            }

            "input", "uiTree" -> {
                if (EnsembleAccessibilityService.isEnabled(appContext)) {
                    mapOf("state" to "granted", "hint" to null)
                } else {
                    mapOf("state" to "missing", "hint" to accessibilityMissingHint())
                }
            }

            "apps" -> {
                if (appContext.packageManager.canRequestPackageInstalls()) {
                    mapOf("state" to "granted", "hint" to null)
                } else {
                    mapOf(
                        "state" to "missing",
                        "hint" to "Allow \"Install unknown apps\" for Ensemble so APK installation (app_install) can run.",
                    )
                }
            }

            "notifications" -> {
                if (hasPostNotificationsPermission()) {
                    mapOf("state" to "granted", "hint" to null)
                } else {
                    mapOf(
                        "state" to "missing",
                        "hint" to "Grant notification permission so Remote Control status and approval prompts remain visible.",
                    )
                }
            }

            else -> mapOf("state" to "unsupported", "hint" to null)
        }
    }

    private fun isCapabilityGranted(capability: String): Boolean {
        return when (capability) {
            "screen" -> screenCaptureManager.hasMediaProjectionConsent() ||
                (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                    EnsembleAccessibilityService.isEnabled(appContext))
            "input", "uiTree" -> EnsembleAccessibilityService.isEnabled(appContext)
            "apps" -> appContext.packageManager.canRequestPackageInstalls()
            "notifications" -> hasPostNotificationsPermission()
            else -> false
        }
    }

    private fun handleRequestCapability(capability: String, result: MethodChannel.Result) {
        when (capability) {
            "screen" -> {
                val act = activityRef?.get()
                if (act == null || act.isFinishing || act.isDestroyed) {
                    result.error(
                        DeviceErrorCodes.EXECUTION_FAILED,
                        "MainActivity is not active to show screen capture consent.",
                        null,
                    )
                    return
                }
                screenCaptureManager.requestConsent(act) { granted ->
                    mainHandler.post {
                        result.success(granted)
                    }
                }
            }

            "input", "uiTree" -> {
                val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                launchSettingsAndAwaitResume(capability, intent, result)
            }

            "apps" -> {
                val intent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${appContext.packageName}"),
                )
                launchSettingsAndAwaitResume(capability, intent, result)
            }

            "notifications" -> {
                requestPostNotifications { granted ->
                    mainHandler.post {
                        result.success(granted)
                    }
                }
            }

            else -> result.success(false)
        }
    }

    private fun launchSettingsAndAwaitResume(
        capability: String,
        intent: Intent,
        result: MethodChannel.Result,
    ) {
        val act = activityRef?.get()
        if (act == null || act.isFinishing || act.isDestroyed) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivitySafe(intent)
            result.success(false)
            return
        }
        pendingSettingsRequest?.let { stale ->
            pendingSettingsRequest = null
            stale.result.success(false)
        }
        val pending = PendingSettingsRequest(capability, result, sawPause = false)
        pendingSettingsRequest = pending
        try {
            act.startActivity(intent)
        } catch (_: Throwable) {
            try {
                act.startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                        data = Uri.parse("package:${appContext.packageName}")
                    },
                )
            } catch (_: Throwable) {
                if (pendingSettingsRequest === pending) {
                    pendingSettingsRequest = null
                }
                result.success(false)
            }
        }
    }

    private fun showPermissionPromptDialog(
        capability: String,
        title: String,
        message: String,
        positiveLabel: String,
        negativeLabel: String,
        result: MethodChannel.Result,
    ) {
        if (capability == "notifications") {
            promptedNotificationsOnce = true
        }
        val act = activityRef?.get()
        if (act == null || act.isFinishing || act.isDestroyed) {
            result.success(false)
            return
        }
        dismissActiveDialog()
        var dialog: AlertDialog? = null
        lateinit var handle: ActivePermissionDialogHandle
        handle = ActivePermissionDialogHandle(
            dismissView = {
                val d = dialog
                if (d != null && d.isShowing) {
                    d.dismiss()
                }
            },
            onResolve = { accepted ->
                if (activeDialogHandle === handle) {
                    activeDialogHandle = null
                }
                result.success(accepted)
            },
        )
        dialog = AlertDialog.Builder(act)
            .setTitle(title)
            .setMessage(message)
            .setPositiveButton(positiveLabel) { _, _ -> handle.complete(true) }
            .setNegativeButton(negativeLabel) { _, _ -> handle.complete(false) }
            .setOnCancelListener { handle.complete(false) }
            .setOnDismissListener { handle.complete(false) }
            .create()
        activeDialogHandle = handle
        try {
            dialog.show()
        } catch (_: Throwable) {
            handle.complete(false)
        }
    }

    private fun showPermissionSummaryDialog(
        title: String,
        message: String,
        buttonLabel: String,
        result: MethodChannel.Result,
    ) {
        val act = activityRef?.get()
        if (act == null || act.isFinishing || act.isDestroyed) {
            result.success(false)
            return
        }
        dismissActiveDialog()
        var dialog: AlertDialog? = null
        lateinit var handle: ActivePermissionDialogHandle
        handle = ActivePermissionDialogHandle(
            dismissView = {
                val d = dialog
                if (d != null && d.isShowing) {
                    d.dismiss()
                }
            },
            onResolve = { accepted ->
                if (activeDialogHandle === handle) {
                    activeDialogHandle = null
                }
                result.success(accepted)
            },
        )
        dialog = AlertDialog.Builder(act)
            .setTitle(title)
            .setMessage(message)
            .setPositiveButton(buttonLabel) { _, _ -> handle.complete(true) }
            .setOnCancelListener { handle.complete(true) }
            .setOnDismissListener { handle.complete(false) }
            .create()
        activeDialogHandle = handle
        try {
            dialog.show()
        } catch (_: Throwable) {
            handle.complete(false)
        }
    }

    private fun dismissActiveDialog() {
        val handle = activeDialogHandle
        activeDialogHandle = null
        handle?.dismiss()
    }

    private fun accessibilityMissingHint(): String {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            "Enable Ensemble Remote Control in Accessibility settings. On Android 13+, if restricted, open App info → ⋮ → Allow restricted settings first."
        } else {
            "Enable Ensemble Remote Control in Accessibility settings."
        }
    }

    private fun hasPostNotificationsPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return appContext.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun maybePromptNotificationsOnStart() {
        if (promptedNotificationsOnce || hasPostNotificationsPermission()) return
        val act = activityRef?.get() ?: return
        if (act.isFinishing || act.isDestroyed) return
        promptedNotificationsOnce = true
        requestPostNotifications { _ -> }
    }

    private fun requestPostNotifications(callback: (Boolean) -> Unit) {
        promptedNotificationsOnce = true
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || hasPostNotificationsPermission()) {
            callback(true)
            return
        }
        val act = activityRef?.get()
        if (act == null || act.isFinishing || act.isDestroyed) {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, appContext.packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivitySafe(intent)
            callback(false)
            return
        }
        pendingNotificationPermissionResult?.invoke(false)
        pendingNotificationPermissionResult = callback
        act.requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_CODE_POST_NOTIFICATIONS,
        )
    }

    private fun startActivitySafe(intent: Intent) {
        val act = activityRef?.get()
        try {
            if (act != null && !act.isFinishing && !act.isDestroyed) {
                act.startActivity(intent)
            } else {
                appContext.startActivity(intent)
            }
        } catch (_: Throwable) {
            try {
                appContext.startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                        data = Uri.parse("package:${appContext.packageName}")
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    },
                )
            } catch (_: Throwable) {}
        }
    }

    private fun <T, R> replyResult(
        result: MethodChannel.Result,
        res: Result<T>,
        transform: (T) -> R,
    ) {
        mainHandler.post {
            res.fold(
                onSuccess = { value -> result.success(transform(value)) },
                onFailure = { err ->
                    val ex = err as? DeviceToolException
                    result.error(
                        ex?.code ?: DeviceErrorCodes.EXECUTION_FAILED,
                        err.message ?: "Android device execution failed.",
                        null,
                    )
                },
            )
        }
    }

    companion object {
        const val CHANNEL_NAME = "dev.ensemble.ensemble_client/device"
        const val REQUEST_CODE_POST_NOTIFICATIONS = 9202
    }
}

/**
 * Ensures an active permission prompt or summary dialog resolves its
 * MethodChannel.Result exactly once even if dismissed programmatically,
 * replaced by another dialog, or racing with OnDismissListener/OnCancelListener.
 */
internal class ActivePermissionDialogHandle(
    private val dismissView: () -> Unit,
    private val onResolve: (Boolean) -> Unit,
) {
    private val resolved = AtomicBoolean(false)

    fun complete(accepted: Boolean): Boolean {
        if (!resolved.compareAndSet(false, true)) return false
        onResolve(accepted)
        return true
    }

    fun dismiss(): Boolean {
        if (resolved.get()) return false
        try {
            dismissView()
        } catch (_: Throwable) {}
        return complete(false)
    }
}
