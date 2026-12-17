package dev.ensemble.ensemble_client.assistant

import android.os.Handler
import android.os.Looper
import android.service.voice.VoiceInteractionService
import dev.ensemble.ensemble_client.EnsembleApplication

class EnsembleVoiceInteractionService : VoiceInteractionService() {
    override fun onReady() {
        super.onReady()
        // Pre-warm FlutterEngine in background when Ensemble is selected as Digital Assistant
        // so opening the full app after sending a prompt is instantaneous with zero cold-start delay.
        Handler(Looper.getMainLooper()).post {
            try {
                EnsembleApplication.ensureWarmEngine(applicationContext)
            } catch (_: Throwable) {
            }
        }
    }
}
