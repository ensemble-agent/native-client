package dev.ensemble.ensemble_client

import android.app.Application
import android.content.Context
import android.os.Handler
import android.os.Looper
import dev.ensemble.ensemble_client.device.DeviceChannelHandler
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

data class PendingAssistantPrompt(
    val requestId: String = UUID.randomUUID().toString(),
    val prompt: String,
    val modelId: String?,
    val screenshotPath: String?,
)

class EnsembleApplication : Application() {
    override fun onCreate() {
        super.onCreate()
    }

    companion object {
        const val WARM_ENGINE_ID = "ensemble_warm_engine"
        const val ASSISTANT_CHANNEL = "dev.ensemble.ensemble_client/assistant"

        private val lock = Any()
        private val deliveredIds = LinkedHashSet<String>()
        private var dispatchInFlightId: String? = null

        @Volatile
        var pendingPrompt: PendingAssistantPrompt? = null

        @Volatile
        private var channel: MethodChannel? = null

        @Volatile
        private var deviceHandler: DeviceChannelHandler? = null

        fun deviceChannelHandler(context: Context): DeviceChannelHandler {
            val existing = deviceHandler
            if (existing != null) return existing
            synchronized(lock) {
                val again = deviceHandler
                if (again != null) return again
                val created = DeviceChannelHandler(context.applicationContext)
                deviceHandler = created
                return created
            }
        }

        fun bindDeviceChannel(context: Context, engine: FlutterEngine): MethodChannel {
            return deviceChannelHandler(context).bind(engine)
        }

        fun ensureWarmEngine(context: Context): FlutterEngine {
            val cache = FlutterEngineCache.getInstance()
            val existing = cache.get(WARM_ENGINE_ID)
            if (existing != null) return existing

            val appContext = context.applicationContext
            val engine = FlutterEngine(appContext)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault()
            )
            cache.put(WARM_ENGINE_ID, engine)
            bindChannel(engine)
            bindDeviceChannel(appContext, engine)
            return engine
        }

        fun bindChannel(engine: FlutterEngine): MethodChannel {
            val existing = channel
            if (existing != null) return existing
            val created = MethodChannel(engine.dartExecutor.binaryMessenger, ASSISTANT_CHANNEL)
            channel = created
            return created
        }

        fun peekPendingPrompt(): PendingAssistantPrompt? {
            synchronized(lock) {
                return pendingPrompt
            }
        }

        fun consumePendingPrompt(): PendingAssistantPrompt? {
            synchronized(lock) {
                val p = pendingPrompt ?: return null
                pendingPrompt = null
                if (dispatchInFlightId == p.requestId) {
                    dispatchInFlightId = null
                }
                if (!markDeliveredLocked(p.requestId)) return null
                return p
            }
        }

        fun ackPendingPrompt(requestId: String) {
            synchronized(lock) {
                if (dispatchInFlightId == requestId) {
                    dispatchInFlightId = null
                }
                if (pendingPrompt?.requestId == requestId) {
                    pendingPrompt = null
                }
                markDeliveredLocked(requestId)
            }
        }

        fun dispatchAssistantPrompt(prompt: PendingAssistantPrompt) {
            synchronized(lock) {
                if (deliveredIds.contains(prompt.requestId)) return
                pendingPrompt = prompt
                dispatchInFlightId = null
            }
            dispatchPendingIfReady()
        }

        fun dispatchPendingIfReady() {
            val ch = channel ?: return
            Handler(Looper.getMainLooper()).post {
                val p = synchronized(lock) {
                    val current = pendingPrompt ?: return@post
                    if (deliveredIds.contains(current.requestId)) {
                        pendingPrompt = null
                        return@post
                    }
                    if (dispatchInFlightId == current.requestId) return@post
                    dispatchInFlightId = current.requestId
                    current
                }
                ch.invokeMethod(
                    "onAssistantPrompt",
                    mapOf(
                        "requestId" to p.requestId,
                        "prompt" to p.prompt,
                        "modelId" to p.modelId,
                        "screenshotPath" to p.screenshotPath,
                    ),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            if (result == true) {
                                ackPendingPrompt(p.requestId)
                            } else {
                                synchronized(lock) {
                                    if (dispatchInFlightId == p.requestId) {
                                        dispatchInFlightId = null
                                    }
                                }
                            }
                        }

                        override fun error(
                            errorCode: String,
                            errorMessage: String?,
                            errorDetails: Any?,
                        ) {
                            synchronized(lock) {
                                if (dispatchInFlightId == p.requestId) {
                                    dispatchInFlightId = null
                                }
                            }
                        }

                        override fun notImplemented() {
                            // Keep pendingPrompt queued so Dart can pull it via
                            // consumePendingAssistantPrompt() once initialized.
                            synchronized(lock) {
                                if (dispatchInFlightId == p.requestId) {
                                    dispatchInFlightId = null
                                }
                            }
                        }
                    },
                )
            }
        }

        private fun markDeliveredLocked(requestId: String): Boolean {
            if (deliveredIds.contains(requestId)) return false
            deliveredIds.add(requestId)
            if (deliveredIds.size > 32) {
                val it = deliveredIds.iterator()
                if (it.hasNext()) {
                    it.next()
                    it.remove()
                }
            }
            return true
        }
    }
}
