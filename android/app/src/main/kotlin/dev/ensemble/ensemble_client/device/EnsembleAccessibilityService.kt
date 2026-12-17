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
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

class EnsembleAccessibilityService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val snapshotLock = Any()
    private var snapshotSeq: Long = 0
    private val snapshotNodes = mutableMapOf<String, AccessibilityNodeInfo>()

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Events keep accessibility state fresh; queries pull the live node tree on demand.
    }

    override fun onInterrupt() {
        // No continuous feedback state to interrupt.
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        clearSnapshot()
        if (instance === this) {
            instance = null
        }
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        clearSnapshot()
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
        dispatchSingleStroke(
            x1.coerceAtLeast(0f),
            y1.coerceAtLeast(0f),
            x2.coerceAtLeast(0f),
            y2.coerceAtLeast(0f),
            durationMs.toLong().coerceIn(1L, 60_000L),
            callback,
        )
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
        callback: (Result<String>) -> Unit,
    ) {
        mainHandler.post {
            try {
                val roots = collectWindowRoots(packageName)
                try {
                    val boundedMaxDepth = maxDepth.coerceIn(1, 50)
                    var depthLimit = boundedMaxDepth
                    var jsonStr = ""
                    while (depthLimit >= 1) {
                        clearSnapshot()
                        val seq: Long
                        synchronized(snapshotLock) {
                            snapshotSeq += 1
                            seq = snapshotSeq
                        }
                        val counter = IntArray(1)
                        val rootJson: JSONObject = when {
                            roots.isEmpty() -> JSONObject().apply {
                                put("id", "empty")
                                put("class", JSONObject.NULL)
                                put("text", JSONObject.NULL)
                                put("desc", JSONObject.NULL)
                                put("resourceId", JSONObject.NULL)
                                put("bounds", JSONArray(listOf(0, 0, 0, 0)))
                                put("clickable", false)
                                put("editable", false)
                                put("scrollable", false)
                                put("children", JSONArray())
                            }
                            roots.size == 1 -> serializeNode(roots[0], 0, depthLimit, seq, counter)
                            else -> JSONObject().apply {
                                put("id", "root")
                                put("class", "WindowList")
                                put("text", JSONObject.NULL)
                                put("desc", JSONObject.NULL)
                                put("resourceId", JSONObject.NULL)
                                put("bounds", JSONArray(listOf(0, 0, screenWidth, screenHeight)))
                                put("clickable", false)
                                put("editable", false)
                                put("scrollable", false)
                                val children = JSONArray()
                                for (r in roots) {
                                    children.put(serializeNode(r, 1, depthLimit, seq, counter))
                                }
                                put("children", children)
                            }
                        }
                        jsonStr = rootJson.toString()
                        if (jsonStr.toByteArray(Charsets.UTF_8).size <= MAX_UI_TREE_BYTES || depthLimit == 1) {
                            break
                        }
                        depthLimit = (depthLimit * 3) / 4
                        if (depthLimit >= boundedMaxDepth) depthLimit -= 1
                    }
                    callback(Result.success(jsonStr))
                } finally {
                    for (r in roots) {
                        recycleNode(r)
                    }
                }
            } catch (t: Throwable) {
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

    private fun serializeNode(
        node: AccessibilityNodeInfo,
        depth: Int,
        maxDepth: Int,
        seq: Long,
        counter: IntArray,
    ): JSONObject {
        val id = "n_${seq}_${counter[0]++}"
        synchronized(snapshotLock) {
            snapshotNodes[id] = cloneNode(node)
        }
        val rect = Rect()
        node.getBoundsInScreen(rect)
        val childrenJson = JSONArray()
        if (depth < maxDepth) {
            for (i in 0 until node.childCount) {
                val child = node.getChild(i) ?: continue
                try {
                    childrenJson.put(serializeNode(child, depth + 1, maxDepth, seq, counter))
                } finally {
                    recycleNode(child)
                }
            }
        }
        return JSONObject().apply {
            put("id", id)
            put("class", node.className?.toString() ?: JSONObject.NULL)
            put("text", node.text?.toString() ?: JSONObject.NULL)
            put("desc", node.contentDescription?.toString() ?: JSONObject.NULL)
            put("resourceId", node.viewIdResourceName ?: JSONObject.NULL)
            put("bounds", JSONArray(listOf(rect.left, rect.top, rect.right, rect.bottom)))
            put("clickable", node.isClickable)
            put("editable", node.isEditable)
            put("scrollable", node.isScrollable)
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
