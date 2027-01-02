package dev.ensemble.ensemble_client.device

import android.Manifest
import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.TypedValue
import android.view.Display
import android.view.Gravity
import android.view.ViewGroup
import android.view.Window
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import dev.ensemble.ensemble_client.R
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
    private val shizukuShellManager = ShizukuShellManager(appContext) {
        notifyCapabilitiesChanged()
    }
    private var activityRef: WeakReference<Activity>? = null
    private var boundMessenger: io.flutter.plugin.common.BinaryMessenger? = null
    private var channel: MethodChannel? = null
    private var pendingNotificationPermissionResult: ((Boolean) -> Unit)? = null
    private var pendingSettingsRequest: PendingSettingsRequest? = null
    private var activeDialogHandle: ActivePermissionDialogHandle? = null

    @Volatile
    private var overlayShowCursor: Boolean = true

    @Volatile
    private var overlayShowBorder: Boolean = true

    @Volatile
    private var overlayAgentWorking: Boolean = false

    private val activeCapturesCount = java.util.concurrent.atomic.AtomicInteger(0)

    init {
        screenCaptureManager.onProjectionStopped = {
            notifyCapabilitiesChanged()
        }
        shizukuShellManager.ensureListenersRegistered()
    }

    fun applyOverlayStateTo(service: EnsembleAccessibilityService) {
        service.updateOverlayPreferences(overlayShowCursor, overlayShowBorder)
        service.setAgentWorking(overlayAgentWorking)
    }

    private fun pushOverlayState() {
        EnsembleAccessibilityService.instance?.let { applyOverlayStateTo(it) }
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
                overlayAgentWorking = false
                pushOverlayState()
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
                if (activeCapturesCount.incrementAndGet() == 1) {
                    EnsembleAccessibilityService.instance?.setOverlayHiddenForCapture(true)
                }
                val startCapture = {
                    screenCaptureManager.capture(displayId, maxWidth) { res ->
                        if (activeCapturesCount.decrementAndGet() <= 0) {
                            activeCapturesCount.set(0)
                            EnsembleAccessibilityService.instance?.setOverlayHiddenForCapture(false)
                        }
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
                // Wait briefly so the compositor commits the hidden overlay frame before capture.
                if (EnsembleAccessibilityService.instance != null) {
                    mainHandler.postDelayed(startCapture, 40L)
                } else {
                    startCapture()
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
                val cancelled = when (tool) {
                    "app_install" -> AppManager.cancelInstall(appContext, requestId)
                    "shell_exec" -> shizukuShellManager.cancel(requestId)
                    "" -> AppManager.cancelInstall(appContext, requestId) ||
                        shizukuShellManager.cancel(requestId)
                    else -> false
                }
                result.success(cancelled)
            }

            "shizukuStatus" -> {
                result.success(shizukuShellManager.getStatusMap())
            }

            "shizukuRequestPermission" -> {
                shizukuShellManager.requestPermission { granted ->
                    mainHandler.post {
                        result.success(granted)
                    }
                }
            }

            "shizukuOpenApp" -> {
                result.success(shizukuShellManager.openShizukuApp())
            }

            "shizukuExec" -> {
                val requestId = call.argument<String>("requestId") ?: ""
                val command = call.argument<String>("command") ?: ""
                val cwd = call.argument<String>("cwd")
                val rawEnv = call.argument<Map<*, *>>("env")
                val env = rawEnv?.entries?.mapNotNull { (k, v) ->
                    if (k is String && v is String) k to v else null
                }?.toMap()
                val timeoutMs = call.argument<Number>("timeoutMs")?.toInt() ?: 120_000
                shizukuShellManager.exec(requestId, command, cwd, env, timeoutMs) { res ->
                    replyResult(result, res) { it }
                }
            }

            "setVisualOverlayState" -> {
                call.argument<Boolean>("showCursor")?.let { overlayShowCursor = it }
                call.argument<Boolean>("showBorder")?.let { overlayShowBorder = it }
                call.argument<Boolean>("working")?.let { overlayAgentWorking = it }
                pushOverlayState()
                result.success(true)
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
        showStyledPermissionDialog(
            title = title,
            message = message,
            positiveLabel = positiveLabel,
            negativeLabel = negativeLabel,
            cancelValue = false,
            result = result,
        )
    }

    private fun showPermissionSummaryDialog(
        title: String,
        message: String,
        buttonLabel: String,
        result: MethodChannel.Result,
    ) {
        showStyledPermissionDialog(
            title = title,
            message = message,
            positiveLabel = buttonLabel,
            negativeLabel = null,
            cancelValue = true,
            result = result,
        )
    }

    private fun showStyledPermissionDialog(
        title: String,
        message: String,
        positiveLabel: String,
        negativeLabel: String?,
        cancelValue: Boolean,
        result: MethodChannel.Result,
    ) {
        val act = activityRef?.get()
        if (act == null || act.isFinishing || act.isDestroyed) {
            result.success(false)
            return
        }
        dismissActiveDialog()

        val density = act.resources.displayMetrics.density
        fun dp(v: Float): Int = (v * density + 0.5f).toInt()

        val isDark = (act.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val bgColor = if (isDark) 0xFF171717.toInt() else 0xFFFFFFFF.toInt()
        val borderColor = if (isDark) 0xFF2F2F2F.toInt() else 0xFFE5E7EB.toInt()
        val surfaceColor = if (isDark) 0xFF262626.toInt() else 0xFFF4F4F5.toInt()
        val textColor = if (isDark) 0xFFECECEC.toInt() else 0xFF0D0D0D.toInt()
        val textSecondary = if (isDark) 0xFFB4B4B4.toInt() else 0xFF525252.toInt()
        val rippleColor = if (isDark) 0x28FFFFFF else 0x1A000000
        val accentMint = 0xFF10B981.toInt()

        var dialog: Dialog? = null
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

        val d = Dialog(act)
        d.requestWindowFeature(Window.FEATURE_NO_TITLE)

        val card = LinearLayout(act).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20f), dp(20f), dp(20f), dp(18f))
            background = GradientDrawable().apply {
                setColor(bgColor)
                cornerRadius = dp(16f).toFloat()
                setStroke(dp(1f), borderColor)
            }
        }

        val headerRow = LinearLayout(act).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val badge = ImageView(act).apply {
            setImageResource(R.drawable.ic_notification)
            imageTintList = ColorStateList.valueOf(accentMint)
            setPadding(dp(7f), dp(7f), dp(7f), dp(7f))
            background = GradientDrawable().apply {
                setColor(0x1F10B981)
                cornerRadius = dp(8f).toFloat()
                setStroke(dp(1f), 0x4D10B981)
            }
        }
        headerRow.addView(badge, LinearLayout.LayoutParams(dp(32f), dp(32f)))

        val titleView = TextView(act).apply {
            text = title
            setTextColor(textColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setPadding(dp(12f), 0, 0, 0)
        }
        headerRow.addView(
            titleView,
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
        )
        card.addView(
            headerRow,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )

        val scrollView = ScrollView(act).apply {
            isVerticalScrollBarEnabled = true
        }
        val bodyView = TextView(act).apply {
            text = message
            setTextColor(textSecondary)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setLineSpacing(dp(2f).toFloat(), 1.15f)
            setPadding(0, dp(12f), 0, dp(18f))
        }
        scrollView.addView(bodyView)
        card.addView(
            scrollView,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                1f,
            ),
        )

        val actionsRow = LinearLayout(act).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
        }

        if (!negativeLabel.isNullOrBlank()) {
            val cancelBg = GradientDrawable().apply {
                setColor(surfaceColor)
                cornerRadius = dp(8f).toFloat()
                setStroke(dp(1f), borderColor)
            }
            val cancelBtn = TextView(act).apply {
                text = negativeLabel
                setTextColor(textColor)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                gravity = Gravity.CENTER
                minHeight = dp(36f)
                setPadding(dp(14f), 0, dp(14f), 0)
                background = RippleDrawable(ColorStateList.valueOf(rippleColor), cancelBg, null)
                isClickable = true
                isFocusable = true
                setOnClickListener {
                    handle.complete(false)
                    if (d.isShowing) d.dismiss()
                }
            }
            actionsRow.addView(
                cancelBtn,
                LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    dp(36f),
                ).apply { marginEnd = dp(8f) },
            )
        }

        val okBg = GradientDrawable().apply {
            setColor(textColor)
            cornerRadius = dp(8f).toFloat()
        }
        val okBtn = TextView(act).apply {
            text = positiveLabel
            setTextColor(bgColor)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            gravity = Gravity.CENTER
            minHeight = dp(36f)
            setPadding(dp(16f), 0, dp(16f), 0)
            background = RippleDrawable(ColorStateList.valueOf(rippleColor), okBg, null)
            isClickable = true
            isFocusable = true
            setOnClickListener {
                handle.complete(true)
                if (d.isShowing) d.dismiss()
            }
        }
        actionsRow.addView(
            okBtn,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                dp(36f),
            ),
        )

        card.addView(
            actionsRow,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )

        d.setContentView(card)
        d.setCancelable(true)
        d.setCanceledOnTouchOutside(true)
        d.setOnCancelListener { handle.complete(cancelValue) }
        d.setOnDismissListener { handle.complete(false) }

        val maxWidth = (act.resources.displayMetrics.widthPixels - dp(32f))
            .coerceAtMost(dp(420f))
            .coerceAtLeast(dp(260f))
        d.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            setDimAmount(0.55f)
            setLayout(maxWidth, ViewGroup.LayoutParams.WRAP_CONTENT)
        }

        dialog = d
        activeDialogHandle = handle
        try {
            d.show()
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

    private fun requestPostNotifications(callback: (Boolean) -> Unit) {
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
