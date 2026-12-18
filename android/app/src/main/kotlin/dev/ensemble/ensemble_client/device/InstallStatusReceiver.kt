package dev.ensemble.ensemble_client.device

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Non-exported receiver for PackageInstaller status callbacks.
 *
 * Declared `android:exported="false"` in AndroidManifest.xml so external apps cannot
 * spoof install status or inject confirmation intents on any API level (26+).
 */
class InstallStatusReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context?, intent: Intent?) {
        if (context == null || intent == null) return
        val sessionId = intent.getIntExtra(EXTRA_SESSION_ID, -1)
        val nonce = intent.getStringExtra(EXTRA_NONCE)
        AppManager.handleInstallStatusBroadcast(context.applicationContext, sessionId, nonce, intent)
    }

    companion object {
        const val EXTRA_SESSION_ID = "dev.ensemble.ensemble_client.device.extra.INSTALL_SESSION_ID"
        const val EXTRA_NONCE = "dev.ensemble.ensemble_client.device.extra.INSTALL_NONCE"
    }
}
