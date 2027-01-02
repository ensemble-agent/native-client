package dev.ensemble.ensemble_client

import android.app.role.RoleManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.hardware.display.DisplayManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.Display
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import dev.ensemble.ensemble_client.device.AppManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    private val audioLock = Any()
    private var audioChannel: MethodChannel? = null
    private lateinit var audioRouteManager: AudioRouteManager
    private var liveAudioTrack: AudioTrack? = null
    private var audioQueue: LinkedBlockingQueue<ByteArray>? = null
    private var audioThread: Thread? = null
    private val audioRunning = AtomicBoolean(false)
    private val needsPrebuffer = AtomicBoolean(true)
    private val prebufferTargetBytes = 5760 // ~120ms @ 24kHz mono PCM16
    private var displayListener: DisplayManager.DisplayListener? = null
    private var hookedSurfaceView: SurfaceView? = null
    private var requestedRefreshRate: Float = 0f
    private var roleRequestStartedAtMs: Long = 0L
    private val insetSyncHandler = Handler(Looper.getMainLooper())
    private val insetSyncRunnable = Runnable { syncWindowInsets() }

    private val surfaceCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            applySurfaceFrameRate(holder.surface)
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            applySurfaceFrameRate(holder.surface)
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {}
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine {
        return EnsembleApplication.ensureWarmEngine(context)
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = EnsembleApplication.bindChannel(flutterEngine)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "syncAssistantConfig" -> {
                    result.success(true)
                }

                "consumePendingAssistantPrompt" -> {
                    val pending = EnsembleApplication.consumePendingPrompt()
                    if (pending != null) {
                        result.success(
                            mapOf(
                                "requestId" to pending.requestId,
                                "prompt" to pending.prompt,
                                "modelId" to pending.modelId,
                                "screenshotPath" to pending.screenshotPath,
                            ),
                        )
                    } else {
                        result.success(null)
                    }
                }

                "isDefaultAssistant" -> {
                    result.success(checkIsDefaultAssistant())
                }

                "openAssistantSettings" -> {
                    val opened = openAssistantPicker()
                    result.success(opened)
                }

                "openVoiceInputSettings" -> {
                    val opened = openVoiceOrDefaultAppsSettings()
                    result.success(opened)
                }

                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FileSaver.CHANNEL)
            .setMethodCallHandler { call, result -> FileSaver.handle(this, call, result) }

        if (!::audioRouteManager.isInitialized) {
            audioRouteManager = AudioRouteManager(applicationContext) { state ->
                try {
                    audioChannel?.invokeMethod("audioRouteChanged", state)
                } catch (_: Throwable) {}
            }
        }
        val createdAudioChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_CHANNEL)
        audioChannel = createdAudioChannel
        createdAudioChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "initLivePlayback" -> {
                        val sampleRate = call.argument<Int>("sampleRate") ?: 24000
                        result.success(initLiveAudioTrack(sampleRate))
                    }

                    "feedPcm16" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes != null && bytes.isNotEmpty()) {
                            audioQueue?.offer(bytes.copyOf())
                        }
                        result.success(true)
                    }

                    "flushLivePlayback" -> {
                        flushLiveAudioTrack()
                        result.success(true)
                    }

                    "stopLivePlayback" -> {
                        stopLiveAudioTrack()
                        result.success(true)
                    }

                    "getAudioRouteState" -> {
                        result.success(audioRouteManager.getState())
                    }

                    "setAudioRoute" -> {
                        val route = call.argument<String>("route") ?: AudioRouteManager.ROUTE_SPEAKER
                        result.success(audioRouteManager.setRoute(route))
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WINDOW_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDisplayInfo" -> result.success(buildDisplayInfoMap())
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canInstallPackages" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(allowed)
                    }

                    "openInstallPermissionSettings" -> {
                        result.success(openUnknownSourcesSettings())
                    }

                    "installApk" -> {
                        val apkPath = call.argument<String>("path")?.trim() ?: ""
                        if (apkPath.isEmpty()) {
                            result.error("INVALID_ARGS", "Missing APK path.", null)
                            return@setMethodCallHandler
                        }
                        val replied = AtomicBoolean(false)
                        val mainHandler = Handler(Looper.getMainLooper())
                        AppManager.install(
                            appContext = applicationContext,
                            activityProvider = { this },
                            requestId = "ota_update_${SystemClock.elapsedRealtime()}",
                            apkPath = apkPath,
                            timeoutMs = 120_000,
                        ) { installResult ->
                            mainHandler.post {
                                if (!replied.compareAndSet(false, true)) return@post
                                installResult.fold(
                                    onSuccess = { result.success(true) },
                                    onFailure = { err ->
                                        result.error(
                                            "INSTALL_FAILED",
                                            err.message ?: "Failed to install update APK.",
                                            null,
                                        )
                                    },
                                )
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        EnsembleApplication.bindDeviceChannel(applicationContext, flutterEngine)
        EnsembleApplication.deviceChannelHandler(applicationContext).setActivity(this)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        EnsembleApplication.deviceChannelHandler(applicationContext).setActivity(this)
        registerDisplayListener()
        enableHighRefreshRate()
        handleAssistantIntent(intent)
        forwardNotificationTap(savedInstanceState)
    }

    // With the warm engine a recreated activity gets a notification tap only in
    // onCreate, which flutter_local_notifications does not report to Dart.
    private fun forwardNotificationTap(savedInstanceState: Bundle?) {
        val launch = intent ?: return
        if (savedInstanceState != null || launch.action != "SELECT_NOTIFICATION") return
        if (launch.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        super.onNewIntent(launch)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        enableHighRefreshRate()
        hookFlutterSurfaceView()
    }

    override fun onResume() {
        super.onResume()
        EnsembleApplication.deviceChannelHandler(applicationContext).onActivityResumed(this)
        enableHighRefreshRate()
        hookFlutterSurfaceView()
        scheduleWindowInsetsSync()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            scheduleWindowInsetsSync()
        }
    }

    override fun onPause() {
        insetSyncHandler.removeCallbacks(insetSyncRunnable)
        if (isFinishing) {
            clearStaleKeyboardIfFinishing()
        }
        EnsembleApplication.deviceChannelHandler(applicationContext).onActivityPaused(this)
        super.onPause()
    }

    private fun scheduleWindowInsetsSync() {
        insetSyncHandler.removeCallbacks(insetSyncRunnable)
        syncWindowInsets()
        insetSyncHandler.postDelayed(insetSyncRunnable, 150L)
    }

    private fun syncWindowInsets() {
        val decor = window?.decorView ?: return
        try {
            decor.requestApplyInsets()
            val rootInsets = decor.rootWindowInsets ?: return
            val imeVisible = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                rootInsets.isVisible(WindowInsets.Type.ime())
            } else {
                false
            }
            val flutterView = findFlutterView(decor)
            if (flutterView != null) {
                flutterView.requestApplyInsets()
                if (!imeVisible) {
                    flutterView.dispatchApplyWindowInsets(rootInsets)
                }
            } else if (!imeVisible) {
                decor.dispatchApplyWindowInsets(rootInsets)
            }
        } catch (_: Throwable) {}
    }

    private fun clearStaleKeyboardIfFinishing() {
        val decor = window?.decorView ?: return
        try {
            val imm = getSystemService(InputMethodManager::class.java)
            imm?.hideSoftInputFromWindow(decor.windowToken, 0)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                decor.windowInsetsController?.hide(WindowInsets.Type.ime())
            }
            decor.rootWindowInsets?.let { insets ->
                findFlutterView(decor)?.dispatchApplyWindowInsets(insets)
            }
        } catch (_: Throwable) {}
    }

    private fun findFlutterView(view: View): FlutterView? {
        if (view is FlutterView) return view
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                val found = findFlutterView(view.getChildAt(i))
                if (found != null) return found
            }
        }
        return null
    }

    private fun resolveActiveDisplay(): Display? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display ?: @Suppress("DEPRECATION") windowManager.defaultDisplay
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay
        }
    }

    private fun enableHighRefreshRate() {
        try {
            val activeDisplay = resolveActiveDisplay() ?: return
            val currentMode = activeDisplay.mode
            val highestMode = activeDisplay.supportedModes
                .filter {
                    it.physicalWidth == currentMode.physicalWidth &&
                        it.physicalHeight == currentMode.physicalHeight
                }
                .maxByOrNull { it.refreshRate }
                ?: activeDisplay.supportedModes.maxByOrNull { it.refreshRate }
            if (highestMode != null) {
                requestedRefreshRate = highestMode.refreshRate
                val params = window.attributes
                var changed = false
                if (params.preferredDisplayModeId != highestMode.modeId) {
                    params.preferredDisplayModeId = highestMode.modeId
                    changed = true
                }
                if (params.preferredRefreshRate != highestMode.refreshRate) {
                    params.preferredRefreshRate = highestMode.refreshRate
                    changed = true
                }
                if (changed) {
                    window.attributes = params
                }
                if ((applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0) {
                    Log.d(
                        "EnsembleDisplay",
                        "activeMode=${currentMode.refreshRate}Hz (id=${currentMode.modeId}), " +
                            "highestMode=${highestMode.refreshRate}Hz (id=${highestMode.modeId}), " +
                            "warmEngineCached=true",
                    )
                }
            }
            applySurfaceFrameRate(hookedSurfaceView?.holder?.surface)
        } catch (_: Throwable) {}
    }

    private fun hookFlutterSurfaceView() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val decor = window?.decorView ?: return
        val surfaceView = findSurfaceView(decor) ?: return
        if (hookedSurfaceView !== surfaceView) {
            hookedSurfaceView?.holder?.removeCallback(surfaceCallback)
            hookedSurfaceView = surfaceView
            surfaceView.holder.addCallback(surfaceCallback)
        }
        applySurfaceFrameRate(surfaceView.holder.surface)
    }

    private fun findSurfaceView(view: View): SurfaceView? {
        if (view is SurfaceView) return view
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                val found = findSurfaceView(view.getChildAt(i))
                if (found != null) return found
            }
        }
        return null
    }

    private fun applySurfaceFrameRate(surface: Surface?) {
        if (surface == null || !surface.isValid || requestedRefreshRate <= 0f) return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                surface.setFrameRate(
                    requestedRefreshRate,
                    Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                    Surface.CHANGE_FRAME_RATE_ALWAYS,
                )
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                surface.setFrameRate(
                    requestedRefreshRate,
                    Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                )
            }
        } catch (_: Throwable) {}
    }

    private fun registerDisplayListener() {
        if (displayListener != null) return
        val dm = getSystemService(DisplayManager::class.java) ?: return
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) {}
            override fun onDisplayRemoved(displayId: Int) {}
            override fun onDisplayChanged(displayId: Int) {
                enableHighRefreshRate()
            }
        }
        displayListener = listener
        dm.registerDisplayListener(listener, Handler(Looper.getMainLooper()))
    }

    private fun buildDisplayInfoMap(): Map<String, Any> {
        val activeDisplay = resolveActiveDisplay()
        val currentMode = activeDisplay?.mode
        val maxSupported = activeDisplay?.supportedModes?.maxOfOrNull { it.refreshRate } ?: 0f
        return mapOf(
            "platform" to "android",
            "refreshRateHz" to (currentMode?.refreshRate?.toDouble() ?: 0.0),
            "maxSupportedHz" to maxSupported.toDouble(),
            "activeModeId" to (currentMode?.modeId ?: -1),
            "preferredDisplayModeId" to (window.attributes?.preferredDisplayModeId ?: 0),
        )
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleAssistantIntent(intent)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_ROLE_ASSISTANT) {
            if (resultCode != RESULT_OK) {
                val elapsed = SystemClock.elapsedRealtime() - roleRequestStartedAtMs
                // On newer Android versions / OEM skins, ROLE_ASSISTANT requests can
                // immediately return RESULT_CANCELED without displaying any dialog.
                if (elapsed < 600L) {
                    openVoiceOrDefaultAppsSettings()
                }
            }
            return
        }
        if (FileSaver.onActivityResult(this, requestCode, resultCode, data)) return
        if (EnsembleApplication.deviceChannelHandler(applicationContext)
                .onActivityResult(requestCode, resultCode, data)
        ) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (EnsembleApplication.deviceChannelHandler(applicationContext)
                .onRequestPermissionsResult(requestCode, permissions, grantResults)
        ) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    private fun handleAssistantIntent(intent: Intent?) {
        if (intent == null) return
        val fromAssistant = intent.getBooleanExtra(EXTRA_FROM_ASSISTANT, false)
        if (!fromAssistant) return

        val extraPrompt = intent.getStringExtra(EXTRA_PROMPT)
        val extraScreenshot = intent.getStringExtra(EXTRA_SCREENSHOT_PATH)
        val extraModelId = intent.getStringExtra(EXTRA_MODEL_ID)
        val extraRequestId = intent.getStringExtra(EXTRA_REQUEST_ID)

        // Clear extras so rotations/recreations never replay the same submission
        intent.removeExtra(EXTRA_FROM_ASSISTANT)
        intent.removeExtra(EXTRA_PROMPT)
        intent.removeExtra(EXTRA_MODEL_ID)
        intent.removeExtra(EXTRA_SCREENSHOT_PATH)
        intent.removeExtra(EXTRA_REQUEST_ID)

        if (EnsembleApplication.peekPendingPrompt() == null &&
            (!extraPrompt.isNullOrBlank() || !extraScreenshot.isNullOrBlank())
        ) {
            EnsembleApplication.dispatchAssistantPrompt(
                PendingAssistantPrompt(
                    requestId = extraRequestId ?: java.util.UUID.randomUUID().toString(),
                    prompt = extraPrompt ?: "",
                    modelId = extraModelId?.takeIf { it.isNotBlank() },
                    screenshotPath = extraScreenshot?.takeIf { it.isNotBlank() },
                ),
            )
            return
        }
        EnsembleApplication.dispatchPendingIfReady()
    }

    private fun initLiveAudioTrack(sampleRate: Int): Map<String, Any> {
        synchronized(audioLock) {
            stopLiveAudioTrackLocked(restoreRoute = false)
            val routeState = if (::audioRouteManager.isInitialized) {
                audioRouteManager.enterCall()
            } else {
                emptyMap()
            }
            val minBuf = AudioTrack.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            // Generous 1-second hardware ring buffer prevents word-2 underrun glitches
            val bufBytes = minBuf.coerceAtLeast(sampleRate * 2)

            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(sampleRate)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build(),
                )
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setBufferSizeInBytes(bufBytes)
                .build()

            val queue = LinkedBlockingQueue<ByteArray>()
            liveAudioTrack = track
            audioQueue = queue
            needsPrebuffer.set(true)
            audioRunning.set(true)

            val t = Thread({
                val pending = mutableListOf<ByteArray>()
                var pendingBytes = 0
                try {
                    while (audioRunning.get()) {
                        val chunk = queue.take()
                        if (!audioRunning.get()) break
                        if (chunk.isEmpty()) continue

                        if (needsPrebuffer.get()) {
                            pending.add(chunk)
                            pendingBytes += chunk.size
                            if (pendingBytes < prebufferTargetBytes && queue.isEmpty()) {
                                continue
                            }
                            needsPrebuffer.set(false)
                            try {
                                if (track.playState != AudioTrack.PLAYSTATE_PLAYING) {
                                    track.play()
                                }
                            } catch (_: Throwable) {}
                            for (p in pending) {
                                if (!audioRunning.get()) break
                                track.write(p, 0, p.size, AudioTrack.WRITE_BLOCKING)
                            }
                            pending.clear()
                            pendingBytes = 0
                        } else {
                            try {
                                if (track.playState != AudioTrack.PLAYSTATE_PLAYING) {
                                    track.play()
                                }
                            } catch (_: Throwable) {}
                            track.write(chunk, 0, chunk.size, AudioTrack.WRITE_BLOCKING)
                        }
                    }
                } catch (_: InterruptedException) {
                } catch (_: Throwable) {
                }
            }, "EnsembleLiveAudio")
            t.priority = Thread.MAX_PRIORITY
            t.isDaemon = true
            audioThread = t
            t.start()
            return routeState
        }
    }

    private fun flushLiveAudioTrack() {
        synchronized(audioLock) {
            audioQueue?.clear()
            needsPrebuffer.set(true)
            val track = liveAudioTrack ?: return
            try {
                track.pause()
                track.flush()
            } catch (_: Throwable) {}
        }
    }

    private fun stopLiveAudioTrack() {
        synchronized(audioLock) {
            stopLiveAudioTrackLocked(restoreRoute = true)
        }
    }

    private fun stopLiveAudioTrackLocked(restoreRoute: Boolean = true) {
        audioRunning.set(false)
        audioThread?.interrupt()
        audioThread = null
        audioQueue?.clear()
        audioQueue = null
        val track = liveAudioTrack
        liveAudioTrack = null
        if (track != null) {
            try {
                track.pause()
                track.flush()
                track.release()
            } catch (_: Throwable) {}
        }
        if (restoreRoute && ::audioRouteManager.isInitialized) {
            audioRouteManager.exitCall()
        }
    }

    override fun onDestroy() {
        insetSyncHandler.removeCallbacks(insetSyncRunnable)
        EnsembleApplication.deviceChannelHandler(applicationContext).clearActivity(this)
        val dm = getSystemService(DisplayManager::class.java)
        val listener = displayListener
        displayListener = null
        if (dm != null && listener != null) {
            dm.unregisterDisplayListener(listener)
        }
        hookedSurfaceView?.holder?.removeCallback(surfaceCallback)
        hookedSurfaceView = null
        stopLiveAudioTrack()
        super.onDestroy()
    }

    private fun checkIsDefaultAssistant(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rm = getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleHeld(RoleManager.ROLE_ASSISTANT)) {
                return true
            }
        }
        val assistantSetting = Settings.Secure.getString(contentResolver, "assistant")
        if (!assistantSetting.isNullOrEmpty()) {
            val comp = ComponentName.unflattenFromString(assistantSetting)
            if (comp?.packageName == packageName) return true
        }
        return false
    }

    private fun openAssistantPicker(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rm = getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleAvailable(RoleManager.ROLE_ASSISTANT) &&
                !rm.isRoleHeld(RoleManager.ROLE_ASSISTANT)
            ) {
                try {
                    roleRequestStartedAtMs = SystemClock.elapsedRealtime()
                    @Suppress("DEPRECATION")
                    startActivityForResult(
                        rm.createRequestRoleIntent(RoleManager.ROLE_ASSISTANT),
                        REQUEST_ROLE_ASSISTANT,
                    )
                    return true
                } catch (_: Throwable) {
                }
            }
        }
        return openVoiceOrDefaultAppsSettings()
    }

    private fun openVoiceOrDefaultAppsSettings(): Boolean {
        val candidates = listOf(
            Settings.ACTION_VOICE_INPUT_SETTINGS,
            Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS,
            Settings.ACTION_SETTINGS,
        )
        for (action in candidates) {
            try {
                startActivity(Intent(action))
                return true
            } catch (_: Throwable) {
            }
        }
        return false
    }

    private fun openUnknownSourcesSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        return try {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:$packageName"),
            )
            startActivity(intent)
            true
        } catch (_: Throwable) {
            try {
                startActivity(Intent(Settings.ACTION_SECURITY_SETTINGS))
                true
            } catch (_: Throwable) {
                false
            }
        }
    }

    companion object {
        const val AUDIO_CHANNEL = "dev.ensemble.ensemble_client/audio"
        const val WINDOW_CHANNEL = "dev.ensemble.ensemble_client/window"
        const val UPDATER_CHANNEL = "dev.ensemble.ensemble_client/updater"
        const val REQUEST_ROLE_ASSISTANT = 9104
        const val EXTRA_FROM_ASSISTANT = "ensemble.from_assistant"
        const val EXTRA_REQUEST_ID = "ensemble.request_id"
        const val EXTRA_PROMPT = "ensemble.prompt"
        const val EXTRA_MODEL_ID = "ensemble.model_id"
        const val EXTRA_SCREENSHOT_PATH = "ensemble.screenshot_path"
    }
}
