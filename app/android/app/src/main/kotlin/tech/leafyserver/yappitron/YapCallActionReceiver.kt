package tech.leafyserver.yappitron

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Handles Broadcast PendingIntent action taps from CallStyle notifications (Decline, HangUp, Mute).
 *
 * Incoming call Accept uses a direct Activity PendingIntent targeting [MainActivity] to comply with
 * Android 12+ notification trampoline restrictions; [ACTION_ACCEPT] is kept only as a fallback.
 */
class YapCallActionReceiver : BroadcastReceiver() {

    companion object {
        const val ACTION_ACCEPT = "tech.leafyserver.yappitron.call.ACTION_ACCEPT"
        const val ACTION_DECLINE = "tech.leafyserver.yappitron.call.ACTION_DECLINE"
        const val ACTION_HANGUP = "tech.leafyserver.yappitron.call.ACTION_HANGUP"
        const val ACTION_TOGGLE_MUTE = "tech.leafyserver.yappitron.call.ACTION_TOGGLE_MUTE"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        val uuid = intent.getStringExtra(YapCallService.EXTRA_UUID).orEmpty()
        val convId = intent.getStringExtra(YapCallService.EXTRA_CONV_ID).orEmpty()
        val callId = intent.getStringExtra(YapCallService.EXTRA_CALL_ID).orEmpty()
        val caller = intent.getStringExtra(YapCallService.EXTRA_CALLER).orEmpty()
        val video = intent.getBooleanExtra(YapCallService.EXTRA_VIDEO, false)

        when (action) {
            ACTION_ACCEPT -> {
                YapCallService.acceptCall(context, uuid, convId, callId, caller, video)
            }
            ACTION_DECLINE -> {
                YapCallService.declineCall(context, uuid, convId, callId)
            }
            ACTION_HANGUP -> {
                YapCallService.endCallFromNative(context, uuid, convId, callId)
            }
            ACTION_TOGGLE_MUTE -> {
                YapCallService.toggleMuteFromNative(context, uuid)
            }
        }
    }
}
