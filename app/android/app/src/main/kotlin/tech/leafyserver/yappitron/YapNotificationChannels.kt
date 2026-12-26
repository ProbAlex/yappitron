package tech.leafyserver.yappitron

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.os.Build

/**
 * Registers Yappitron's Android notification channels (API 26+).
 *
 * The incoming calls channel (`calls_v2`) uses `IMPORTANCE_HIGH` for heads-up / FullScreenIntent
 * presentation, with channel sound and vibration explicitly disabled so [YapCallService] is the
 * single owner of incoming ringtone and vibration playback (avoiding overlapping system + service
 * ringtones and double vibration).
 *
 * Safe to invoke repeatedly from MainActivity, YapCallService, or YapFirebaseMessagingService.
 */
object YapNotificationChannels {
    const val CHANNEL_MESSAGES = "messages"
    const val CHANNEL_CALLS = "calls_v2"
    const val CHANNEL_ONGOING_CALL = "ongoing_call"

    private const val LEGACY_CHANNEL_CALLS = "calls"

    fun ensure(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return

        // Remove the legacy ringing channel (which had system sound/vibration enabled) so upgrades
        // cleanly migrate to the silent/non-vibrating `calls_v2` channel owned by YapCallService.
        manager.deleteNotificationChannel(LEGACY_CHANNEL_CALLS)

        val messagesChannel = NotificationChannel(
            CHANNEL_MESSAGES,
            "Messages",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Encrypted chat messages"
            enableVibration(true)
            setShowBadge(true)
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        }

        val callsChannel = NotificationChannel(
            CHANNEL_CALLS,
            "Incoming calls",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Incoming encrypted voice and video calls"
            setSound(null, null)
            enableVibration(false)
            setBypassDnd(false)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }

        val ongoingCallChannel = NotificationChannel(
            CHANNEL_ONGOING_CALL,
            "Ongoing calls",
            NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            description = "Active voice, video, and screen sharing calls"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }

        manager.createNotificationChannels(
            listOf(messagesChannel, callsChannel, ongoingCallChannel)
        )
    }

    /**
     * Resolves `@drawable/ic_stat_yappitron` dynamically so Kotlin compiles cleanly across parallel
     * asset updates and always falls back safely if missing.
     */
    fun resolveSmallIcon(context: Context): Int {
        val statIcon = context.resources.getIdentifier(
            "ic_stat_yappitron",
            "drawable",
            context.packageName
        )
        if (statIcon != 0) return statIcon
        val appIcon = context.applicationInfo.icon
        return if (appIcon != 0) appIcon else android.R.drawable.sym_action_call
    }
}
