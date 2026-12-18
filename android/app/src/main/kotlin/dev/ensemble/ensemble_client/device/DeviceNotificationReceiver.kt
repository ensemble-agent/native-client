package dev.ensemble.ensemble_client.device

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Non-exported receiver for Remote Control notification actions (Stop, Allow, Deny).
 *
 * Notification PendingIntents target this non-exported receiver explicitly with
 * FLAG_IMMUTABLE rather than routing actions through extras on the exported MainActivity.
 */
class DeviceNotificationReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context?, intent: Intent?) {
        if (context == null || intent == null) return
        val appContext = context.applicationContext
        when (intent.action) {
            DeviceForegroundService.ACTION_NOTIF_STOP -> {
                DeviceForegroundService.handleStopAction(appContext)
            }
            DeviceForegroundService.ACTION_APPROVAL_ALLOW -> {
                val approvalId = intent.getStringExtra(DeviceForegroundService.EXTRA_APPROVAL_ID)
                DeviceForegroundService.handleApprovalAction(appContext, approvalId, "allow")
            }
            DeviceForegroundService.ACTION_APPROVAL_DENY -> {
                val approvalId = intent.getStringExtra(DeviceForegroundService.EXTRA_APPROVAL_ID)
                DeviceForegroundService.handleApprovalAction(appContext, approvalId, "deny")
            }
        }
    }
}
