package dev.ensemble.ensemble_client.device

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import dev.ensemble.ensemble_client.EnsembleApplication
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

class EnsembleAccessibilityService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val uiTreeExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "EnsembleUiTree").apply { isDaemon = true }
    }
    private lateinit var overlayManager: AgentVisualOverlayManager
    private val snapshotLock = Any()
    private var snapshotSeq: Long = 0
    private val snapshotNodes = mutableMapOf<String, AccessibilityNodeInfo>()

    private data class UiSnapshotNode(
        val id: String,
        val className: String?,
        val text: String?,
        val desc: String?,
        val resourceId: String?,
        val left: Int,
        val top: Int,
        val right: Int,
        val bottom: Int,
        val clickable: Boolean,
        val editable: Boolean,
        val scrollable: Boolean,
        val children: List<UiSnapshotNode>,
    )

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        overlayManager = AgentVisualOverlayManager(this)
        try {
            val handler = EnsembleApplication.deviceChannelHandler(applicationContext)
            handler.applyOverlayStateTo(this)
            handler.notifyCapabilitiesChanged()
        } catch (_: Throwable) {}
    }

    fun updateOverlayPreferences(showCursor: Boolean, showBorder: Boolean) {
        if (::overlayManager.isInitialized) {
            overlayManager.updatePreferences(showCursor, showBorder)
        }
    }

    fun setAgentWorking(working: Boolean) {
        if (::overlayManager.isInitialized) {
            overlayManager.setWorking(working)
        }
    }

    fun setOverlayHiddenForCapture(hidden: Boolean) {
        if (::overlayManager.isInitialized) {
            overlayManager.setTemporarilyHiddenForCapture(hidden)
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Events keep accessibility state fresh; queries pull the live node tree on demand.
    }

    override fun onInterrupt() {
        // No continuous feedback state to interrupt.
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        clearSnapshot()
        if (::overlayManager.isInitialized) {
            overlayManager.destroy()
        }
        if (instance === this) {
            instance = null
        }
        try {
            EnsembleApplication.deviceChannelHandler(applicationContext).notifyCapabilitiesChanged()
        } catch (_: Throwable) {}
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        clearSnapshot()
        if (::overlayManager.isInitialized) {
            overlayManager.destroy()
        }
        uiTreeExecutor.shutdownNow()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    fun performClick(
        x: Float,
        y: Float,
        button: String,
        count: Int,
        callback: (Result<Unit>) -> Unit,
    ) {
        val safeX = x.coerceAtLeast(0f)
        val safeY = y.coerceAtLeast(0f)
        when (button.lowercase()) {
            "left", "" -> {
                val taps = count.coerceAtLeast(1)
                dispatchTapSequence(safeX, safeY, taps, callback)
            }
            "right" -> {
                if (::overlayManager.isInitialized) {
                    overlayManager.showTap(safeX, safeY, longPress = true)
                }
                dispatchSingleStroke(safeX, safeY, safeX, safeY, 600L, callback)
            }
            else -> {
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.NOT_SUPPORTED,
                            "Mouse button '$button' is not supported on Android.",
                        ),
                    ),
                )
            }
        }
    }

    private fun dispatchTapSequence(
        x: Float,
        y: Float,
        remaining: Int,
        callback: (Result<Unit>) -> Unit,
    ) {
        if (::overlayManager.isInitialized) {
            overlayManager.showTap(x, y, longPress = false)
        }
        dispatchSingleStroke(x, y, x, y, 50L) { res ->
            if (res.isFailure || remaining <= 1) {
                callback(res)
            } else {
                mainHandler.postDelayed(
                    { dispatchTapSequence(x, y, remaining - 1, callback) },
                    60L,
                )
            }
        }
    }

    fun performDrag(
        x1: Float,
        y1: Float,
        x2: Float,
        y2: Float,
        durationMs: Int,
        callback: (Result<Unit>) -> Unit,
    ) {
        val sx1 = x1.coerceAtLeast(0f)
        val sy1 = y1.coerceAtLeast(0f)
        val sx2 = x2.coerceAtLeast(0f)
        val sy2 = y2.coerceAtLeast(0f)
        val safeDuration = durationMs.toLong().coerceIn(1L, 60_000L)
        if (::overlayManager.isInitialized) {
            overlayManager.showDrag(sx1, sy1, sx2, sy2, safeDuration)
        }
        dispatchSingleStroke(sx1, sy1, sx2, sy2, safeDuration, callback)
    }

    fun performScroll(
        x: Float,
        y: Float,
        dx: Float,
        dy: Float,
        screenWidth: Int,
        screenHeight: Int,
        callback: (Result<Unit>) -> Unit,
    ) {
        if (dx == 0f && dy == 0f) {
            callback(Result.success(Unit))
            return
        }
        val maxX = (screenWidth - 1).coerceAtLeast(1).toFloat()
        val maxY = (screenHeight - 1).coerceAtLeast(1).toFloat()
        val startX = x.coerceIn(1f, maxX)
        val startY = y.coerceIn(1f, maxY)
        // Positive dy scrolls content down (finger swipes up); positive dx scrolls right (finger swipes left).
        val endX = (startX - dx).coerceIn(1f, maxX)
        val endY = (startY - dy).coerceIn(1f, maxY)
        if (startX == endX && startY == endY) {
            callback(Result.success(Unit))
            return
        }
        if (::overlayManager.isInitialized) {
            overlayManager.showDrag(startX, startY, endX, endY, 300L)
        }
        dispatchSingleStroke(startX, startY, endX, endY, 300L, callback)
    }

    private fun dispatchSingleStroke(
        x1: Float,
        y1: Float,
        x2: Float,
        y2: Float,
        durationMs: Long,
        callback: (Result<Unit>) -> Unit,
    ) {
        mainHandler.post {
            try {
                val path = Path().apply {
                    moveTo(x1, y1)
                    if (x1 != x2 || y1 != y2) {
                        lineTo(x2, y2)
                    }
                }
                val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
                val gesture = GestureDescription.Builder().addStroke(stroke).build()
                val done = AtomicBoolean(false)
                val accepted = dispatchGesture(
                    gesture,
                    object : GestureResultCallback() {
                        override fun onCompleted(gestureDescription: GestureDescription?) {
                            if (done.compareAndSet(false, true)) {
                                callback(Result.success(Unit))
                            }
                        }

                        override fun onCancelled(gestureDescription: GestureDescription?) {
                            if (done.compareAndSet(false, true)) {
                                callback(
                                    Result.failure(
                                        DeviceToolException(
                                            DeviceErrorCodes.EXECUTION_FAILED,
                                            "Gesture was cancelled by the system.",
                                        ),
                                    ),
                                )
                            }
                        }
                    },
                    mainHandler,
                )
                if (!accepted && done.compareAndSet(false, true)) {
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                "AccessibilityService failed to dispatch gesture.",
                            ),
                        ),
                    )
                }
            } catch (t: Throwable) {
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            t.message ?: "Gesture dispatch failed.",
                        ),
                    ),
                )
            }
        }
    }

    fun performInputType(text: String, callback: (Result<Unit>) -> Unit) {
        mainHandler.post {
            val target = findFocusedEditableNode()
            if (target == null) {
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            "No focused editable input field found.",
                        ),
                    ),
                )
                return@post
            }
            try {
                val ok = setTextOrPaste(target, text)
                if (ok) {
                    callback(Result.success(Unit))
                } else {
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                "Focused field rejected ACTION_SET_TEXT and ACTION_PASTE.",
                            ),
                        ),
                    )
                }
            } finally {
                recycleNode(target)
            }
        }
    }

    fun performInputKey(keys: String, callback: (Result<Unit>) -> Unit) {
        val normalized = keys.trim().lowercase()
        mainHandler.post {
            when (normalized) {
                "back" -> dispatchGlobal(GLOBAL_ACTION_BACK, normalized, callback)
                "home" -> dispatchGlobal(GLOBAL_ACTION_HOME, normalized, callback)
                "recents", "overview", "app_switch" ->
                    dispatchGlobal(GLOBAL_ACTION_RECENTS, normalized, callback)
                "notifications" ->
                    dispatchGlobal(GLOBAL_ACTION_NOTIFICATIONS, normalized, callback)
                "quick_settings" ->
                    dispatchGlobal(GLOBAL_ACTION_QUICK_SETTINGS, normalized, callback)
                "power_dialog" ->
                    dispatchGlobal(GLOBAL_ACTION_POWER_DIALOG, normalized, callback)
                "enter", "return", "ime_enter", "done", "search", "send", "go", "next" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                        callback(
                            Result.failure(
                                DeviceToolException(
                                    DeviceErrorCodes.NOT_SUPPORTED,
                                    "IME enter action requires Android 11 (API 30+).",
                                ),
                            ),
                        )
                        return@post
                    }
                    val focused = findFocusedInputNode()
                    if (focused == null) {
                        callback(
                            Result.failure(
                                DeviceToolException(
                                    DeviceErrorCodes.EXECUTION_FAILED,
                                    "No focused input node for IME enter action.",
                                ),
                            ),
                        )
                        return@post
                    }
                    try {
                        val performed = focused.performAction(
                            AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id,
                        )
                        if (performed) {
                            callback(Result.success(Unit))
                        } else {
                            callback(
                                Result.failure(
                                    DeviceToolException(
                                        DeviceErrorCodes.EXECUTION_FAILED,
                                        "Focused input node does not support IME enter action.",
                                    ),
                                ),
                            )
                        }
                    } finally {
                        recycleNode(focused)
                    }
                }
                else -> {
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.NOT_SUPPORTED,
                                "Key '$keys' is not supported on Android.",
                            ),
                        ),
                    )
                }
            }
        }
    }

    private fun dispatchGlobal(
        action: Int,
        name: String,
        callback: (Result<Unit>) -> Unit,
    ) {
        if (performGlobalAction(action)) {
            callback(Result.success(Unit))
        } else {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.EXECUTION_FAILED,
                        "performGlobalAction($name) returned false.",
                    ),
                ),
            )
        }
    }

    fun dumpUiTree(
        maxDepth: Int,
        packageName: String?,
        screenWidth: Int,
        screenHeight: Int,
        timeoutMs: Int = 120_000,
        callback: (Result<String>) -> Unit,
    ) {
        if (timeoutMs <= 0) {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.INVALID_ARGS,
                        "ui_tree timeoutMs must be a positive integer.",
                    ),
                ),
            )
            return
        }

        val completed = AtomicBoolean(false)
        val cancelled = AtomicBoolean(false)
        val futureRef = AtomicReference<Future<*>?>(null)

        val timeoutRunnable = Runnable {
            cancelled.set(true)
            futureRef.get()?.cancel(true)
            if (completed.compareAndSet(false, true)) {
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.TIMEOUT,
                            "ui_tree timed out after ${timeoutMs}ms.",
                        ),
                    ),
                )
            }
        }
        mainHandler.postDelayed(timeoutRunnable, timeoutMs.toLong())

        try {
            futureRef.set(uiTreeExecutor.submit {
                try {
                    val boundedMaxDepth = maxDepth.coerceIn(1, 50)
                    val seq: Long
                    synchronized(snapshotLock) {
                        snapshotSeq += 1
                        seq = snapshotSeq
                    }
                    val counter = IntArray(1)
                    val newNodes = HashMap<String, AccessibilityNodeInfo>()
                    val rootSnapshot: UiSnapshotNode
                    val roots = collectWindowRoots(packageName)
                    try {
                        rootSnapshot = when {
                            roots.isEmpty() -> UiSnapshotNode(
                                id = "empty",
                                className = null,
                                text = null,
                                desc = null,
                                resourceId = null,
                                left = 0,
                                top = 0,
                                right = 0,
                                bottom = 0,
                                clickable = false,
                                editable = false,
                                scrollable = false,
                                children = emptyList(),
                            )
                            roots.size == 1 -> snapshotNode(
                                node = roots[0],
                                depth = 0,
                                maxDepth = boundedMaxDepth,
                                seq = seq,
                                counter = counter,
                                newNodes = newNodes,
                                cancelled = cancelled,
                            )
                            else -> {
                                val children = ArrayList<UiSnapshotNode>(roots.size)
                                for (r in roots) {
                                    if (cancelled.get() || Thread.currentThread().isInterrupted) break
                                    children.add(
                                        snapshotNode(
                                            node = r,
                                            depth = 1,
                                            maxDepth = boundedMaxDepth,
                                            seq = seq,
                                            counter = counter,
                                            newNodes = newNodes,
                                            cancelled = cancelled,
                                        ),
                                    )
                                }
                                UiSnapshotNode(
                                    id = "root",
                                    className = "WindowList",
                                    text = null,
                                    desc = null,
                                    resourceId = null,
                                    left = 0,
                                    top = 0,
                                    right = screenWidth,
                                    bottom = screenHeight,
                                    clickable = false,
                                    editable = false,
                                    scrollable = false,
                                    children = children,
                                )
                            }
                        }
                    } finally {
                        for (r in roots) {
                            recycleNode(r)
                        }
                    }

                    if (cancelled.get() || Thread.currentThread().isInterrupted) {
                        for (n in newNodes.values) {
                            recycleNode(n)
                        }
                        return@submit
                    }

                    val oldNodes: List<AccessibilityNodeInfo>
                    synchronized(snapshotLock) {
                        oldNodes = snapshotNodes.values.toList()
                        snapshotNodes.clear()
                        snapshotNodes.putAll(newNodes)
                    }
                    for (n in oldNodes) {
                        recycleNode(n)
                    }

                    var depthLimit = boundedMaxDepth
                    var jsonStr = ""
                    while (depthLimit >= 1) {
                        if (cancelled.get() || Thread.currentThread().isInterrupted) {
                            return@submit
                        }
                        jsonStr = serializeSnapshot(rootSnapshot, depth = 0, maxDepth = depthLimit).toString()
                        if (jsonStr.toByteArray(Charsets.UTF_8).size <= MAX_UI_TREE_BYTES || depthLimit == 1) {
                            break
                        }
                        depthLimit = (depthLimit * 3) / 4
                        if (depthLimit >= boundedMaxDepth) depthLimit -= 1
                    }

                    mainHandler.removeCallbacks(timeoutRunnable)
                    if (!cancelled.get() && completed.compareAndSet(false, true)) {
                        callback(Result.success(jsonStr))
                    }
                } catch (t: Throwable) {
                    mainHandler.removeCallbacks(timeoutRunnable)
                    if (!cancelled.get() && completed.compareAndSet(false, true)) {
                        callback(
                            Result.failure(
                                DeviceToolException(
                                    DeviceErrorCodes.EXECUTION_FAILED,
                                    t.message ?: "Failed to inspect UI tree.",
                                ),
                            ),
                        )
                    }
                }
            })
        } catch (t: Throwable) {
            mainHandler.removeCallbacks(timeoutRunnable)
            if (completed.compareAndSet(false, true)) {
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            t.message ?: "Failed to schedule UI tree inspection.",
                        ),
                    ),
                )
            }
        }
    }

    fun performUiAction(
        nodeId: String,
        action: String,
        text: String?,
        callback: (Result<Unit>) -> Unit,
    ) {
        mainHandler.post {
            val node = synchronized(snapshotLock) { snapshotNodes[nodeId] }
            if (node == null) {
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            "Node '$nodeId' not found in latest ui_tree snapshot.",
                        ),
                    ),
                )
                return@post
            }
            if (!node.refresh()) {
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            "Node '$nodeId' is stale (view hierarchy changed); call ui_tree again.",
                        ),
                    ),
                )
                return@post
            }
            val bounds = Rect()
            node.getBoundsInScreen(bounds)
            if (::overlayManager.isInitialized && !bounds.isEmpty) {
                overlayManager.showTap(
                    bounds.exactCenterX(),
                    bounds.exactCenterY(),
                    longPress = action == "long_click",
                )
            }
            val ok = when (action) {
                "click" -> node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                "long_click" -> node.performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK)
                "set_text" -> {
                    if (text == null) {
                        callback(
                            Result.failure(
                                DeviceToolException(
                                    DeviceErrorCodes.INVALID_ARGS,
                                    "set_text requires 'text'.",
                                ),
                            ),
                        )
                        return@post
                    }
                    setTextOrPaste(node, text)
                }
                "scroll_forward" -> node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
                "scroll_backward" -> node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)
                "focus" -> node.performAction(AccessibilityNodeInfo.ACTION_FOCUS) ||
                    node.performAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS)
                else -> {
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.INVALID_ARGS,
                                "Unsupported ui_action '$action'.",
                            ),
                        ),
                    )
                    return@post
                }
            }
            if (ok) {
                callback(Result.success(Unit))
            } else {
                callback(
                    Result.failure(
                        DeviceToolException(
                            DeviceErrorCodes.EXECUTION_FAILED,
                            "Action '$action' failed on node '$nodeId'.",
                        ),
                    ),
                )
            }
        }
    }

    fun takeAccessibilityScreenshot(callback: (Result<Bitmap>) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            callback(
                Result.failure(
                    DeviceToolException(
                        DeviceErrorCodes.NOT_SUPPORTED,
                        "AccessibilityService.takeScreenshot requires Android 11 (API 30+).",
                    ),
                ),
            )
            return
        }
        takeAccessibilityScreenshotWithRetry(retried = false, callback = callback)
    }

    private fun takeAccessibilityScreenshotWithRetry(
        retried: Boolean,
        callback: (Result<Bitmap>) -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        takeScreenshot(
            Display.DEFAULT_DISPLAY,
            mainExecutor,
            object : TakeScreenshotCallback {
                override fun onSuccess(screenshot: ScreenshotResult) {
                    val hwBuffer = screenshot.hardwareBuffer
                    try {
                        val hwBitmap = Bitmap.wrapHardwareBuffer(hwBuffer, screenshot.colorSpace)
                        if (hwBitmap == null) {
                            callback(
                                Result.failure(
                                    DeviceToolException(
                                        DeviceErrorCodes.EXECUTION_FAILED,
                                        "Failed to wrap screenshot hardware buffer.",
                                    ),
                                ),
                            )
                            return
                        }
                        try {
                            val swBitmap = hwBitmap.copy(Bitmap.Config.ARGB_8888, false)
                            if (swBitmap == null) {
                                callback(
                                    Result.failure(
                                        DeviceToolException(
                                            DeviceErrorCodes.EXECUTION_FAILED,
                                            "Failed to copy screenshot bitmap.",
                                        ),
                                    ),
                                )
                            } else {
                                callback(Result.success(swBitmap))
                            }
                        } finally {
                            hwBitmap.recycle()
                        }
                    } finally {
                        hwBuffer.close()
                    }
                }

                override fun onFailure(errorCode: Int) {
                    if (!retried && errorCode == ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT) {
                        mainHandler.postDelayed(
                            { takeAccessibilityScreenshotWithRetry(retried = true, callback = callback) },
                            350L,
                        )
                        return
                    }
                    callback(
                        Result.failure(
                            DeviceToolException(
                                DeviceErrorCodes.EXECUTION_FAILED,
                                "AccessibilityService.takeScreenshot failed (errorCode=$errorCode).",
                            ),
                        ),
                    )
                }
            },
        )
    }

    private fun setTextOrPaste(node: AccessibilityNodeInfo, text: String): Boolean {
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            return true
        }
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return false
        cm.setPrimaryClip(ClipData.newPlainText("ensemble_input", text))
        return node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
    }

    private fun findFocusedInputNode(): AccessibilityNodeInfo? {
        val activeRoot = rootInActiveWindow
        if (activeRoot != null) {
            val focused = activeRoot.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            recycleNode(activeRoot)
            if (focused != null) return focused
        }
        val windowList = windows ?: return null
        for (w in windowList) {
            val root = w.root ?: continue
            val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            recycleNode(root)
            if (focused != null) return focused
        }
        return null
    }

    private fun findFocusedEditableNode(): AccessibilityNodeInfo? {
        val focused = findFocusedInputNode()
        if (focused != null) {
            if (focused.isEditable) return focused
            val childEditable = findEditableDescendant(focused, preferFocused = true)
                ?: findEditableDescendant(focused, preferFocused = false)
            recycleNode(focused)
            if (childEditable != null) return childEditable
        }
        val activeRoot = rootInActiveWindow ?: return null
        val editable = findEditableDescendant(activeRoot, preferFocused = true)
        recycleNode(activeRoot)
        return editable
    }

    private fun findEditableDescendant(
        node: AccessibilityNodeInfo,
        preferFocused: Boolean,
    ): AccessibilityNodeInfo? {
        if (node.isEditable && (!preferFocused || node.isFocused)) {
            return cloneNode(node)
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = findEditableDescendant(child, preferFocused)
            recycleNode(child)
            if (found != null) return found
        }
        return null
    }

    private fun collectWindowRoots(packageName: String?): List<AccessibilityNodeInfo> {
        val result = mutableListOf<AccessibilityNodeInfo>()
        val windowList = windows
        if (!windowList.isNullOrEmpty()) {
            for (w in windowList) {
                if (w.type == AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY) continue
                val root = w.root ?: continue
                if (packageName == null || root.packageName?.toString() == packageName) {
                    result.add(root)
                } else {
                    recycleNode(root)
                }
            }
        }
        if (result.isEmpty()) {
            val active = rootInActiveWindow
            if (active != null) {
                if (packageName == null || active.packageName?.toString() == packageName) {
                    result.add(active)
                } else {
                    recycleNode(active)
                }
            }
        }
        return result
    }

    private fun snapshotNode(
        node: AccessibilityNodeInfo,
        depth: Int,
        maxDepth: Int,
        seq: Long,
        counter: IntArray,
        newNodes: MutableMap<String, AccessibilityNodeInfo>,
        cancelled: AtomicBoolean,
    ): UiSnapshotNode {
        val id = "n_${seq}_${counter[0]++}"
        newNodes[id] = cloneNode(node)
        val rect = Rect()
        node.getBoundsInScreen(rect)
        val children = if (depth < maxDepth && !cancelled.get() && !Thread.currentThread().isInterrupted) {
            val count = node.childCount
            val list = ArrayList<UiSnapshotNode>(count)
            for (i in 0 until count) {
                if (cancelled.get() || Thread.currentThread().isInterrupted) break
                val child = node.getChild(i) ?: continue
                try {
                    list.add(snapshotNode(child, depth + 1, maxDepth, seq, counter, newNodes, cancelled))
                } finally {
                    recycleNode(child)
                }
            }
            list
        } else {
            emptyList()
        }
        return UiSnapshotNode(
            id = id,
            className = node.className?.toString(),
            text = node.text?.toString(),
            desc = node.contentDescription?.toString(),
            resourceId = node.viewIdResourceName,
            left = rect.left,
            top = rect.top,
            right = rect.right,
            bottom = rect.bottom,
            clickable = node.isClickable,
            editable = node.isEditable,
            scrollable = node.isScrollable,
            children = children,
        )
    }

    private fun serializeSnapshot(
        node: UiSnapshotNode,
        depth: Int,
        maxDepth: Int,
    ): JSONObject {
        val childrenJson = JSONArray()
        if (depth < maxDepth) {
            for (child in node.children) {
                childrenJson.put(serializeSnapshot(child, depth + 1, maxDepth))
            }
        }
        return JSONObject().apply {
            put("id", node.id)
            put("class", node.className ?: JSONObject.NULL)
            put("text", node.text ?: JSONObject.NULL)
            put("desc", node.desc ?: JSONObject.NULL)
            put("resourceId", node.resourceId ?: JSONObject.NULL)
            put("bounds", JSONArray(listOf(node.left, node.top, node.right, node.bottom)))
            put("clickable", node.clickable)
            put("editable", node.editable)
            put("scrollable", node.scrollable)
            put("children", childrenJson)
        }
    }

    private fun clearSnapshot() {
        val toRecycle: List<AccessibilityNodeInfo>
        synchronized(snapshotLock) {
            toRecycle = snapshotNodes.values.toList()
            snapshotNodes.clear()
        }
        for (n in toRecycle) {
            recycleNode(n)
        }
    }

    private fun cloneNode(node: AccessibilityNodeInfo): AccessibilityNodeInfo {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            AccessibilityNodeInfo(node)
        } else {
            @Suppress("DEPRECATION")
            AccessibilityNodeInfo.obtain(node)
        }
    }

    private fun recycleNode(node: AccessibilityNodeInfo) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            @Suppress("DEPRECATION")
            node.recycle()
        }
    }

    companion object {
        private const val MAX_UI_TREE_BYTES = 250_000

        @Volatile
        var instance: EnsembleAccessibilityService? = null
            private set

        fun isEnabled(context: Context): Boolean {
            if (instance != null) return true
            val expected = ComponentName(context, EnsembleAccessibilityService::class.java)
                .flattenToString()
            val shortExpected = ComponentName(context, EnsembleAccessibilityService::class.java)
                .flattenToShortString()
            val enabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            ) ?: return false
            return enabled.split(':').any {
                it.equals(expected, ignoreCase = true) ||
                    it.equals(shortExpected, ignoreCase = true)
            }
        }
    }
}
