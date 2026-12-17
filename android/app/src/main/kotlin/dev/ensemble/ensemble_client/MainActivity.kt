package dev.ensemble.ensemble_client

import android.app.role.RoleManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    private val audioLock = Any()
    private var liveAudioTrack: AudioTrack? = null
    private var audioQueue: LinkedBlockingQueue<ByteArray>? = null
    private var audioThread: Thread? = null
    private val audioRunning = AtomicBoolean(false)
    private val needsPrebuffer = AtomicBoolean(true)
    private val prebufferTargetBytes = 5760 // ~120ms @ 24kHz mono PCM16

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
                    openAssistantPicker()
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initLivePlayback" -> {
                        val sampleRate = call.argument<Int>("sampleRate") ?: 24000
                        initLiveAudioTrack(sampleRate)
                        result.success(true)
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

                    else -> result.notImplemented()
                }
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableHighRefreshRate()
        handleAssistantIntent(intent)
    }

    private fun enableHighRefreshRate() {
        try {
            val activeDisplay = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display ?: @Suppress("DEPRECATION") windowManager.defaultDisplay
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            } ?: return
            val currentMode = activeDisplay.mode
            val highestMode = activeDisplay.supportedModes
                .filter {
                    it.physicalWidth == currentMode.physicalWidth &&
                        it.physicalHeight == currentMode.physicalHeight
                }
                .maxByOrNull { it.refreshRate }
                ?: activeDisplay.supportedModes.maxByOrNull { it.refreshRate }
            if (highestMode != null && highestMode.modeId != currentMode.modeId) {
                val params = window.attributes
                params.preferredDisplayModeId = highestMode.modeId
                window.attributes = params
            }
        } catch (_: Throwable) {}
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleAssistantIntent(intent)
    }

    private fun handleAssistantIntent(intent: Intent?) {
        if (intent == null) return
        val fromAssistant = intent.getBooleanExtra(EXTRA_FROM_ASSISTANT, false)
        if (!fromAssistant) return
        EnsembleApplication.dispatchPendingIfReady()
    }

    private fun initLiveAudioTrack(sampleRate: Int) {
        synchronized(audioLock) {
            stopLiveAudioTrackLocked()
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
            stopLiveAudioTrackLocked()
        }
    }

    private fun stopLiveAudioTrackLocked() {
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
    }

    override fun onDestroy() {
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

    private fun openAssistantPicker() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rm = getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleAvailable(RoleManager.ROLE_ASSISTANT) &&
                !rm.isRoleHeld(RoleManager.ROLE_ASSISTANT)
            ) {
                try {
                    startActivityForResult(rm.createRequestRoleIntent(RoleManager.ROLE_ASSISTANT), 9104)
                    return
                } catch (_: Throwable) {
                }
            }
        }
        try {
            startActivity(Intent(Settings.ACTION_VOICE_INPUT_SETTINGS))
        } catch (_: Throwable) {
            startActivity(Intent(Settings.ACTION_SETTINGS))
        }
    }

    companion object {
        const val AUDIO_CHANNEL = "dev.ensemble.ensemble_client/audio"
        const val EXTRA_FROM_ASSISTANT = "ensemble.from_assistant"
        const val EXTRA_PROMPT = "ensemble.prompt"
        const val EXTRA_MODEL_ID = "ensemble.model_id"
        const val EXTRA_SCREENSHOT_PATH = "ensemble.screenshot_path"
    }
}
