package dev.ensemble.ensemble_client.assistant

import android.content.Intent
import android.speech.RecognitionService

class EnsembleRecognitionService : RecognitionService() {
    override fun onStartListening(recognizerIntent: Intent?, listener: Callback?) {}
    override fun onCancel(listener: Callback?) {}
    override fun onStopListening(listener: Callback?) {}
}
