package tech.leafyserver.yappitron

import android.Manifest
import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.telecom.DisconnectCause
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Shared in-process state and Dart callback bridge for Android VoIP call events.
 */
object YapCallCoordinator {
    interface Listener {
        fun onIncomingCall(uuid: String, convId: String, callId: String, caller: String, video: Boolean)
        fun onAnswerCall(uuid: String, convId: String, callId: String, video: Boolean)
        fun onEndCall(uuid: String, convId: String, callId: String)
        fun onMuteChanged(uuid: String, muted: Boolean)
    }

    data class ActiveCall(
        val uuid: String,
        val convId: String,
        val callId: String,
        val caller: String,
        val video: Boolean,
        val isIncomingRinging: Boolean,
        val connected: Boolean,
        val muted: Boolean
    )

    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var listener: Listener? = null

    @Volatile
    var activeCall: ActiveCall? = null
        private set

    private var pendingLaunchCall: Map<String, Any>? = null

    fun setListener(newListener: Listener?) {
        listener = newListener
    }

    fun updateActiveCall(call: ActiveCall?) {
        synchronized(lock) {
            activeCall = call
        }
    }

    fun recordPendingLaunchCall(
        uuid: String,
        convId: String,
        callId: String,
        caller: String,
        video: Boolean,
        action: String
    ) {
        synchronized(lock) {
            pendingLaunchCall = mapOf(
                "uuid" to uuid,
                "convId" to convId,
                "callId" to callId,
                "caller" to caller,
                "video" to video,
                "action" to action
            )
        }
    }

    fun consumePendingLaunchCall(): Map<String, Any>? {
        synchronized(lock) {
            val payload = pendingLaunchCall
            pendingLaunchCall = null
            return payload
        }
    }

    fun clearPendingIfMatches(uuid: String?, callId: String?) {
        synchronized(lock) {
            val pending = pendingLaunchCall ?: return
            val pUuid = pending["uuid"] as? String
            val pCallId = pending["callId"] as? String
            val matches = (uuid.isNullOrBlank() && callId.isNullOrBlank()) ||
                (!uuid.isNullOrBlank() && pUuid == uuid) ||
                (!callId.isNullOrBlank() && pCallId == callId)
            if (matches) {
                pendingLaunchCall = null
            }
        }
    }

    fun notifyIncomingCall(uuid: String, convId: String, callId: String, caller: String, video: Boolean) {
        val current = listener
        if (current != null) {
            mainHandler.post { current.onIncomingCall(uuid, convId, callId, caller, video) }
        } else {
            recordPendingLaunchCall(uuid, convId, callId, caller, video, "incoming")
        }
    }

    fun notifyAnswerCall(uuid: String, convId: String, callId: String, caller: String, video: Boolean) {
        val current = listener
        if (current != null) {
            clearPendingIfMatches(uuid, callId)
            mainHandler.post { current.onAnswerCall(uuid, convId, callId, video) }
        } else {
            recordPendingLaunchCall(uuid, convId, callId, caller, video, "answer")
        }
    }

    fun notifyEndCall(uuid: String, convId: String, callId: String) {
        clearPendingIfMatches(uuid, callId)
        val current = listener ?: return
        mainHandler.post { current.onEndCall(uuid, convId, callId) }
    }

    fun notifyMuteChanged(uuid: String, muted: Boolean) {
        synchronized(lock) {
            activeCall = activeCall?.let {
                if (it.uuid == uuid) it.copy(muted = muted) else it
            }
        }
        val current = listener ?: return
        mainHandler.post { current.onMuteChanged(uuid, muted) }
    }
}

/**
 * Foreground service managing incoming call ringing (CallStyle + FullScreenIntent + Ringtone),
 * ongoing VoIP calls (CallStyle + microphone/phoneCall FGS), and dynamic mediaProjection FGS
 * for screen sharing (replacing flutter_background completely).
 */
class YapCallService : Service() {

    companion object {
        private const val TAG = "YapCallService"
        private const val NOTIFICATION_ID_CALL = 4101
        private const val INCOMING_RING_TIMEOUT_MS = 45_000L

        const val ACTION_INCOMING_CALL = "tech.leafyserver.yappitron.action.INCOMING_CALL"
        const val ACTION_ACCEPT_CALL = "tech.leafyserver.yappitron.action.ACCEPT_CALL"
        const val ACTION_DECLINE_CALL = "tech.leafyserver.yappitron.action.DECLINE_CALL"
        const val ACTION_START_OUTGOING = "tech.leafyserver.yappitron.action.START_OUTGOING"
        const val ACTION_CALL_CONNECTED = "tech.leafyserver.yappitron.action.CALL_CONNECTED"
        const val ACTION_END_CALL = "tech.leafyserver.yappitron.action.END_CALL"
        const val ACTION_SET_MUTED = "tech.leafyserver.yappitron.action.SET_MUTED"
        const val ACTION_TOGGLE_MUTE = "tech.leafyserver.yappitron.action.TOGGLE_MUTE"
        const val ACTION_SET_SCREEN_SHARE = "tech.leafyserver.yappitron.action.SET_SCREEN_SHARE"
        const val ACTION_DISMISS_INCOMING = "tech.leafyserver.yappitron.action.DISMISS_INCOMING"

        const val EXTRA_UUID = "yap_uuid"
        const val EXTRA_CONV_ID = "yap_conv_id"
        const val EXTRA_CALL_ID = "yap_call_id"
        const val EXTRA_CALLER = "yap_caller"
        const val EXTRA_VIDEO = "yap_video"
        const val EXTRA_MUTED = "yap_muted"
        const val EXTRA_REASON = "yap_reason"
        const val EXTRA_SCREEN_SHARE = "yap_screen_share"
        const val EXTRA_ACTION = "yap_action"
        const val EXTRA_FROM_NATIVE = "yap_from_native"
        const val EXTRA_LAUNCH_ACTIVITY = "yap_launch_activity"
        const val EXTRA_NOTIFY_COORDINATOR = "yap_notify_coordinator"
        const val EXTRA_STARTED_FOREGROUND = "yap_started_foreground"

        private val RING_VIBRATION_PATTERN = longArrayOf(0L, 1000L, 1000L)

        fun showIncomingCall(
            context: Context,
            uuid: String,
            convId: String,
            callId: String,
            caller: String,
            video: Boolean
        ) {
            YapNotificationChannels.ensure(context)
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_INCOMING_CALL
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_CONV_ID, convId)
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_CALLER, caller)
                putExtra(EXTRA_VIDEO, video)
            }
            startForegroundSafe(context, intent)
        }

        fun acceptCall(
            context: Context,
            uuid: String,
            convId: String,
            callId: String,
            caller: String,
            video: Boolean,
            launchActivity: Boolean = true,
            notifyCoordinator: Boolean = true
        ) {
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_ACCEPT_CALL
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_CONV_ID, convId)
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_CALLER, caller)
                putExtra(EXTRA_VIDEO, video)
                putExtra(EXTRA_LAUNCH_ACTIVITY, launchActivity)
                putExtra(EXTRA_NOTIFY_COORDINATOR, notifyCoordinator)
            }
            startForegroundSafe(context, intent)
        }

        fun declineCall(context: Context, uuid: String, convId: String, callId: String) {
            IncomingCallActivity.dismissIfShowing(uuid)
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_DECLINE_CALL
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_CONV_ID, convId)
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_FROM_NATIVE, true)
            }
            startOrNotifyStop(context, intent, uuid, convId, callId, emitEnd = true)
        }

        fun startOutgoingCall(
            context: Context,
            uuid: String,
            convId: String,
            callId: String,
            handle: String,
            video: Boolean
        ) {
            YapNotificationChannels.ensure(context)
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_START_OUTGOING
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_CONV_ID, convId)
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_CALLER, handle)
                putExtra(EXTRA_VIDEO, video)
            }
            startForegroundSafe(context, intent)
        }

        fun markConnected(context: Context, uuid: String) {
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_CALL_CONNECTED
                putExtra(EXTRA_UUID, uuid)
            }
            try {
                context.startService(intent)
            } catch (e: IllegalStateException) {
                startForegroundSafe(context, intent)
            }
        }

        fun endCall(context: Context, uuid: String, reason: String) {
            IncomingCallActivity.dismissIfShowing(uuid)
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_END_CALL
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_REASON, reason)
                putExtra(EXTRA_FROM_NATIVE, false)
            }
            try {
                context.startService(intent)
            } catch (_: IllegalStateException) {
                YapConnectionService.disconnect(uuid, mapDisconnectCause(reason))
                YapCallCoordinator.clearPendingIfMatches(uuid, null)
                YapCallCoordinator.updateActiveCall(null)
                NotificationManagerCompat.from(context).cancel(NOTIFICATION_ID_CALL)
            }
        }

        fun endCallFromNative(context: Context, uuid: String, convId: String, callId: String) {
            IncomingCallActivity.dismissIfShowing(uuid)
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_END_CALL
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_CONV_ID, convId)
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_REASON, "localEnded")
                putExtra(EXTRA_FROM_NATIVE, true)
            }
            startOrNotifyStop(context, intent, uuid, convId, callId, emitEnd = true)
        }

        fun setMuted(context: Context, uuid: String, muted: Boolean) {
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_SET_MUTED
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_MUTED, muted)
                putExtra(EXTRA_FROM_NATIVE, false)
            }
            try {
                context.startService(intent)
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Ignoring setMuted while service not running: ${e.message}")
            }
        }

        fun toggleMuteFromNative(context: Context, uuid: String) {
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_TOGGLE_MUTE
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_FROM_NATIVE, true)
            }
            try {
                context.startService(intent)
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Ignoring toggleMute while service not running: ${e.message}")
            }
        }

        fun setScreenShare(context: Context, active: Boolean) {
            YapNotificationChannels.ensure(context)
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_SET_SCREEN_SHARE
                putExtra(EXTRA_SCREEN_SHARE, active)
            }
            if (active) {
                startForegroundSafe(context, intent)
            } else {
                try {
                    context.startService(intent)
                } catch (e: IllegalStateException) {
                    Log.w(TAG, "Screen share stop while service not running: ${e.message}")
                }
            }
        }

        fun dismissIncomingCall(context: Context, uuid: String, callId: String = "") {
            IncomingCallActivity.dismissIfShowing(uuid)
            val intent = Intent(context, YapCallService::class.java).apply {
                action = ACTION_DISMISS_INCOMING
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_CALL_ID, callId)
            }
            try {
                context.startService(intent)
            } catch (_: IllegalStateException) {
                YapConnectionService.disconnect(uuid, DisconnectCause.CANCELED)
                YapCallCoordinator.clearPendingIfMatches(uuid, callId)
                if (YapCallCoordinator.activeCall?.isIncomingRinging == true) {
                    YapCallCoordinator.updateActiveCall(null)
                }
                NotificationManagerCompat.from(context).cancel(NOTIFICATION_ID_CALL)
            }
        }

        private fun startForegroundSafe(context: Context, intent: Intent) {
            intent.putExtra(EXTRA_STARTED_FOREGROUND, true)
            try {
                ContextCompat.startForegroundService(context.applicationContext, intent)
            } catch (e: RuntimeException) {
                Log.e(TAG, "Unable to start YapCallService in foreground: ${e.message}", e)
            }
        }

        private fun startOrNotifyStop(
            context: Context,
            intent: Intent,
            uuid: String,
            convId: String,
            callId: String,
            emitEnd: Boolean
        ) {
            try {
                context.startService(intent)
            } catch (_: IllegalStateException) {
                YapConnectionService.disconnect(uuid, DisconnectCause.LOCAL)
                YapCallCoordinator.updateActiveCall(null)
                NotificationManagerCompat.from(context).cancel(NOTIFICATION_ID_CALL)
                if (emitEnd) {
                    YapCallCoordinator.notifyEndCall(uuid, convId, callId)
                }
            }
        }

        private fun mapDisconnectCause(reason: String?): Int = when (reason) {
            "remoteEnded" -> DisconnectCause.REMOTE
            "localEnded" -> DisconnectCause.LOCAL
            "failed" -> DisconnectCause.ERROR
            "unanswered" -> DisconnectCause.MISSED
            else -> DisconnectCause.REMOTE
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var currentCall: YapCallCoordinator.ActiveCall? = null
    private var screenSharing: Boolean = false
    private var callStartTimestampMs: Long = 0L
    private var isInForeground: Boolean = false
    private var needsForegroundStart: Boolean = false

    private val ringTimeoutRunnable = Runnable {
        val ringing = currentCall
        if (ringing != null && ringing.isIncomingRinging) {
            Log.i(TAG, "Incoming call ${ringing.uuid} timed out without answer.")
            IncomingCallActivity.dismissIfShowing(ringing.uuid)
            YapConnectionService.disconnect(ringing.uuid, DisconnectCause.MISSED)
            YapCallCoordinator.clearPendingIfMatches(ringing.uuid, ringing.callId)
            stopCallService()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        YapNotificationChannels.ensure(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            stopCallService()
            return START_NOT_STICKY
        }

        val startedForeground = intent.getBooleanExtra(EXTRA_STARTED_FOREGROUND, false)
        if (startedForeground && !isInForeground) {
            needsForegroundStart = true
        }

        try {
            when (intent.action) {
                ACTION_INCOMING_CALL -> handleIncomingCall(intent)
                ACTION_ACCEPT_CALL -> handleAcceptCall(intent)
                ACTION_DECLINE_CALL -> handleDeclineCall(intent)
                ACTION_START_OUTGOING -> handleStartOutgoing(intent)
                ACTION_CALL_CONNECTED -> handleCallConnected(intent)
                ACTION_END_CALL -> handleEndCall(intent)
                ACTION_SET_MUTED -> handleSetMuted(intent)
                ACTION_TOGGLE_MUTE -> handleToggleMute(intent)
                ACTION_SET_SCREEN_SHARE -> handleSetScreenShare(intent)
                ACTION_DISMISS_INCOMING -> handleDismissIncoming(intent)
                else -> Unit
            }
        } catch (e: RuntimeException) {
            Log.e(TAG, "Error handling YapCallService action=${intent.action}: ${e.message}", e)
            stopRingtoneAndVibration()
            if (intent.action == ACTION_SET_SCREEN_SHARE) {
                screenSharing = false
            }
        }

        // Satisfy Android's startForegroundService() contract on every path (early return, ignored
        // duplicate/mismatched action, or SecurityException) before stopping or returning.
        if ((startedForeground || needsForegroundStart) && !isInForeground) {
            promoteMinimalFallbackForeground()
        }

        // Never leave YapCallService alive in memory when neither an active call nor screen share
        // is running.
        if (currentCall == null && !screenSharing) {
            stopCallService()
        }

        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopRingtoneAndVibration()
        releaseWakeLock()
        mainHandler.removeCallbacks(ringTimeoutRunnable)
        currentCall = null
        screenSharing = false
        isInForeground = false
        needsForegroundStart = false
        YapCallCoordinator.updateActiveCall(null)
        super.onDestroy()
    }

    private fun handleIncomingCall(intent: Intent) {
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty().ifBlank { return }
        val convId = intent.getStringExtra(EXTRA_CONV_ID).orEmpty()
        val callId = intent.getStringExtra(EXTRA_CALL_ID).orEmpty().ifBlank { uuid }
        val caller = intent.getStringExtra(EXTRA_CALLER).orEmpty().ifBlank { "Incoming call" }
        val video = intent.getBooleanExtra(EXTRA_VIDEO, false)

        // Do not clobber an active connected call with a duplicate ring.
        val existing = currentCall
        if (existing != null && !existing.isIncomingRinging && existing.uuid != uuid) {
            Log.i(TAG, "Already in call ${existing.uuid}; ignoring incoming ring $uuid.")
            return
        }

        val incoming = YapCallCoordinator.ActiveCall(
            uuid = uuid,
            convId = convId,
            callId = callId,
            caller = caller,
            video = video,
            isIncomingRinging = true,
            connected = false,
            muted = false
        )
        currentCall = incoming
        YapCallCoordinator.updateActiveCall(incoming)

        acquireRingWakeLock()
        val notification = buildIncomingCallNotification(incoming)
        promoteForeground(notification, isIncomingRing = true)
        startRingtoneAndVibration()

        mainHandler.removeCallbacks(ringTimeoutRunnable)
        mainHandler.postDelayed(ringTimeoutRunnable, INCOMING_RING_TIMEOUT_MS)

        YapConnectionService.addIncomingCall(this, uuid, convId, callId, caller, video)
        YapCallCoordinator.notifyIncomingCall(uuid, convId, callId, caller, video)
    }

    private fun handleAcceptCall(intent: Intent) {
        val existing = currentCall
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty().ifBlank { existing?.uuid.orEmpty() }
        if (uuid.isBlank()) {
            stopCallService()
            return
        }
        val convId = intent.getStringExtra(EXTRA_CONV_ID).orEmpty().ifBlank { existing?.convId.orEmpty() }
        val callId = intent.getStringExtra(EXTRA_CALL_ID).orEmpty().ifBlank { existing?.callId.orEmpty().ifBlank { uuid } }
        val caller = intent.getStringExtra(EXTRA_CALLER).orEmpty().ifBlank { existing?.caller.orEmpty().ifBlank { "Yappitron Call" } }
        val video = intent.getBooleanExtra(EXTRA_VIDEO, existing?.video ?: false)
        val launchActivity = intent.getBooleanExtra(EXTRA_LAUNCH_ACTIVITY, true)
        val notifyCoordinator = intent.getBooleanExtra(EXTRA_NOTIFY_COORDINATOR, true)

        stopRingtoneAndVibration()
        releaseWakeLock()
        mainHandler.removeCallbacks(ringTimeoutRunnable)
        IncomingCallActivity.dismissIfShowing(uuid)

        callStartTimestampMs = System.currentTimeMillis()
        val ongoing = YapCallCoordinator.ActiveCall(
            uuid = uuid,
            convId = convId,
            callId = callId,
            caller = caller,
            video = video,
            isIncomingRinging = false,
            connected = false,
            muted = false
        )
        currentCall = ongoing
        YapCallCoordinator.updateActiveCall(ongoing)
        YapConnectionService.markActive(uuid)

        promoteForeground(buildOngoingCallNotification(ongoing), isIncomingRing = false)
        if (notifyCoordinator) {
            YapCallCoordinator.notifyAnswerCall(uuid, convId, callId, caller, video)
        }

        if (launchActivity) {
            val launchIntent = Intent(this, MainActivity::class.java).apply {
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP
                )
                putExtra(EXTRA_UUID, uuid)
                putExtra(EXTRA_CONV_ID, convId)
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_CALLER, caller)
                putExtra(EXTRA_VIDEO, video)
                putExtra(EXTRA_ACTION, "answer")
            }
            try {
                startActivity(launchIntent)
            } catch (e: RuntimeException) {
                Log.w(TAG, "Unable to bring MainActivity to foreground on accept: ${e.message}")
            }
        }
    }

    private fun handleDeclineCall(intent: Intent) {
        val existing = currentCall
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty().ifBlank { existing?.uuid.orEmpty() }
        val convId = intent.getStringExtra(EXTRA_CONV_ID).orEmpty().ifBlank { existing?.convId.orEmpty() }
        val callId = intent.getStringExtra(EXTRA_CALL_ID).orEmpty().ifBlank { existing?.callId.orEmpty() }

        IncomingCallActivity.dismissIfShowing(uuid)
        if (uuid.isNotBlank()) {
            YapConnectionService.disconnect(uuid, DisconnectCause.REJECTED)
            YapCallCoordinator.notifyEndCall(uuid, convId, callId)
        }
        stopCallService()
    }

    private fun handleStartOutgoing(intent: Intent) {
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty().ifBlank { return }
        val convId = intent.getStringExtra(EXTRA_CONV_ID).orEmpty()
        val callId = intent.getStringExtra(EXTRA_CALL_ID).orEmpty().ifBlank { uuid }
        val caller = intent.getStringExtra(EXTRA_CALLER).orEmpty().ifBlank { "Yappitron Call" }
        val video = intent.getBooleanExtra(EXTRA_VIDEO, false)

        stopRingtoneAndVibration()
        releaseWakeLock()
        mainHandler.removeCallbacks(ringTimeoutRunnable)

        callStartTimestampMs = System.currentTimeMillis()
        val outgoing = YapCallCoordinator.ActiveCall(
            uuid = uuid,
            convId = convId,
            callId = callId,
            caller = caller,
            video = video,
            isIncomingRinging = false,
            connected = false,
            muted = false
        )
        currentCall = outgoing
        YapCallCoordinator.updateActiveCall(outgoing)

        promoteForeground(buildOngoingCallNotification(outgoing), isIncomingRing = false)
        YapConnectionService.placeOutgoingCall(this, uuid, convId, callId, caller, video)
    }

    private fun handleCallConnected(intent: Intent) {
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty()
        stopRingtoneAndVibration()
        releaseWakeLock()
        mainHandler.removeCallbacks(ringTimeoutRunnable)

        val existing = currentCall
        if (existing != null && (uuid.isBlank() || existing.uuid == uuid)) {
            if (callStartTimestampMs == 0L) {
                callStartTimestampMs = System.currentTimeMillis()
            }
            val updated = existing.copy(isIncomingRinging = false, connected = true)
            currentCall = updated
            YapCallCoordinator.updateActiveCall(updated)
            YapConnectionService.markActive(updated.uuid)
            promoteForeground(buildOngoingCallNotification(updated), isIncomingRing = false)
        }
    }

    private fun handleEndCall(intent: Intent) {
        val existing = currentCall
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty().ifBlank { existing?.uuid.orEmpty() }
        val convId = intent.getStringExtra(EXTRA_CONV_ID).orEmpty().ifBlank { existing?.convId.orEmpty() }
        val callId = intent.getStringExtra(EXTRA_CALL_ID).orEmpty().ifBlank { existing?.callId.orEmpty() }
        val reason = intent.getStringExtra(EXTRA_REASON) ?: "localEnded"
        val fromNative = intent.getBooleanExtra(EXTRA_FROM_NATIVE, false)

        IncomingCallActivity.dismissIfShowing(uuid)
        if (uuid.isNotBlank()) {
            YapConnectionService.disconnect(uuid, mapDisconnectCause(reason))
            YapCallCoordinator.clearPendingIfMatches(uuid, callId)
            if (fromNative) {
                YapCallCoordinator.notifyEndCall(uuid, convId, callId)
            }
        } else {
            YapConnectionService.disconnectAll(mapDisconnectCause(reason))
        }

        if (existing == null || uuid.isBlank() || existing.uuid == uuid) {
            stopCallService()
        }
    }

    private fun handleSetMuted(intent: Intent) {
        val existing = currentCall ?: return
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty()
        if (uuid.isNotBlank() && existing.uuid != uuid) return
        val muted = intent.getBooleanExtra(EXTRA_MUTED, false)
        val updated = existing.copy(muted = muted)
        currentCall = updated
        YapCallCoordinator.updateActiveCall(updated)
        if (!updated.isIncomingRinging) {
            promoteForeground(buildOngoingCallNotification(updated), isIncomingRing = false)
        }
    }

    private fun handleToggleMute(intent: Intent) {
        val existing = currentCall ?: return
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty()
        if (uuid.isNotBlank() && existing.uuid != uuid) return
        val updated = existing.copy(muted = !existing.muted)
        currentCall = updated
        YapCallCoordinator.updateActiveCall(updated)
        if (!updated.isIncomingRinging) {
            promoteForeground(buildOngoingCallNotification(updated), isIncomingRing = false)
        }
        YapCallCoordinator.notifyMuteChanged(updated.uuid, updated.muted)
    }

    private fun handleSetScreenShare(intent: Intent) {
        val active = intent.getBooleanExtra(EXTRA_SCREEN_SHARE, false)
        screenSharing = active
        val call = currentCall
        if (call != null) {
            if (!call.isIncomingRinging) {
                promoteForeground(buildOngoingCallNotification(call), isIncomingRing = false)
            }
        } else if (active) {
            // Allow screen sharing even if the call was started without reportOutgoingCall.
            promoteForeground(buildScreenShareOnlyNotification(), isIncomingRing = false)
        } else {
            stopCallService()
        }
    }

    private fun handleDismissIncoming(intent: Intent) {
        val uuid = intent.getStringExtra(EXTRA_UUID).orEmpty()
        val callId = intent.getStringExtra(EXTRA_CALL_ID).orEmpty()
        IncomingCallActivity.dismissIfShowing(uuid)
        YapCallCoordinator.clearPendingIfMatches(uuid, callId)

        val existing = currentCall
        val matches = existing != null && existing.isIncomingRinging && (
            (uuid.isBlank() && callId.isBlank()) ||
                (uuid.isNotBlank() && existing.uuid == uuid) ||
                (callId.isNotBlank() && existing.callId == callId)
            )
        if (matches) {
            YapConnectionService.disconnect(existing!!.uuid, DisconnectCause.CANCELED)
            stopCallService()
        }
    }

    private fun promoteForeground(notification: Notification, isIncomingRing: Boolean) {
        val serviceType = computeForegroundServiceType(isIncomingRing)
        ServiceCompat.startForeground(this, NOTIFICATION_ID_CALL, notification, serviceType)
        isInForeground = true
        needsForegroundStart = false
    }

    private fun promoteMinimalFallbackForeground() {
        val fallback = buildMinimalFallbackNotification()
        val serviceType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
        } else {
            0
        }
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID_CALL, fallback, serviceType)
            isInForeground = true
            needsForegroundStart = false
        } catch (e: SecurityException) {
            Log.w(TAG, "Fallback startForeground with PHONE_CALL failed, retrying bare: ${e.message}")
            try {
                startForeground(NOTIFICATION_ID_CALL, fallback)
                isInForeground = true
                needsForegroundStart = false
            } catch (inner: RuntimeException) {
                Log.e(TAG, "Minimal fallback startForeground failed: ${inner.message}", inner)
            }
        } catch (e: RuntimeException) {
            Log.e(TAG, "Fallback startForeground failed: ${e.message}", e)
        }
    }

    private fun buildMinimalFallbackNotification(): Notification =
        NotificationCompat.Builder(this, YapNotificationChannels.CHANNEL_ONGOING_CALL)
            .setSmallIcon(YapNotificationChannels.resolveSmallIcon(this))
            .setContentTitle("Yappitron")
            .setContentText("Updating call status")
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setSilent(true)
            .setOngoing(false)
            .build()

    private fun computeForegroundServiceType(isIncomingRing: Boolean): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return 0

        var type = 0
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            if (isIncomingRing || currentCall != null) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
            }
            if (!isIncomingRing && currentCall != null && hasRecordAudioPermission()) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            if (screenSharing) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            }
            if (type == 0) {
                type = ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
            }
        } else {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && !isIncomingRing && hasRecordAudioPermission()) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            if (screenSharing) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            }
            if (type == 0) {
                type = ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
            }
        }
        return type
    }

    private fun hasRecordAudioPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun buildIncomingCallNotification(call: YapCallCoordinator.ActiveCall): Notification {
        val person = Person.Builder()
            .setName(call.caller)
            .setImportant(true)
            .build()

        val fullScreenIntent = Intent(this, IncomingCallActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_USER_ACTION)
            putExtra(EXTRA_UUID, call.uuid)
            putExtra(EXTRA_CONV_ID, call.convId)
            putExtra(EXTRA_CALL_ID, call.callId)
            putExtra(EXTRA_CALLER, call.caller)
            putExtra(EXTRA_VIDEO, call.video)
        }
        val fullScreenPendingIntent = PendingIntent.getActivity(
            this,
            1001,
            fullScreenIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Target MainActivity directly (never a BroadcastReceiver) to comply with Android 12+
        // notification trampoline restrictions.
        val acceptIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(EXTRA_ACTION, ACTION_ACCEPT_CALL)
            putExtra(EXTRA_UUID, call.uuid)
            putExtra(EXTRA_CONV_ID, call.convId)
            putExtra(EXTRA_CALL_ID, call.callId)
            putExtra(EXTRA_CALLER, call.caller)
            putExtra(EXTRA_VIDEO, call.video)
        }
        val acceptPendingIntent = PendingIntent.getActivity(
            this,
            1002,
            acceptIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val declineIntent = Intent(this, YapCallActionReceiver::class.java).apply {
            action = YapCallActionReceiver.ACTION_DECLINE
            putExtra(EXTRA_UUID, call.uuid)
            putExtra(EXTRA_CONV_ID, call.convId)
            putExtra(EXTRA_CALL_ID, call.callId)
        }
        val declinePendingIntent = PendingIntent.getBroadcast(
            this,
            1003,
            declineIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val subtitle = if (call.video) "Yappitron Video Call" else "Yappitron Voice Call"

        return NotificationCompat.Builder(this, YapNotificationChannels.CHANNEL_CALLS)
            .setSmallIcon(YapNotificationChannels.resolveSmallIcon(this))
            .setContentTitle(call.caller)
            .setContentText(subtitle)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setDefaults(0)
            .setOngoing(true)
            .setAutoCancel(false)
            .setContentIntent(fullScreenPendingIntent)
            .setFullScreenIntent(fullScreenPendingIntent, true)
            .setStyle(
                NotificationCompat.CallStyle.forIncomingCall(
                    person,
                    declinePendingIntent,
                    acceptPendingIntent
                ).setIsVideo(call.video)
            )
            .build()
    }

    private fun buildOngoingCallNotification(call: YapCallCoordinator.ActiveCall): Notification {
        val person = Person.Builder()
            .setName(call.caller)
            .setImportant(true)
            .build()

        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val openAppPendingIntent = PendingIntent.getActivity(
            this,
            2001,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val hangUpIntent = Intent(this, YapCallActionReceiver::class.java).apply {
            action = YapCallActionReceiver.ACTION_HANGUP
            putExtra(EXTRA_UUID, call.uuid)
            putExtra(EXTRA_CONV_ID, call.convId)
            putExtra(EXTRA_CALL_ID, call.callId)
        }
        val hangUpPendingIntent = PendingIntent.getBroadcast(
            this,
            2002,
            hangUpIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val toggleMuteIntent = Intent(this, YapCallActionReceiver::class.java).apply {
            action = YapCallActionReceiver.ACTION_TOGGLE_MUTE
            putExtra(EXTRA_UUID, call.uuid)
        }
        val toggleMutePendingIntent = PendingIntent.getBroadcast(
            this,
            2003,
            toggleMuteIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val statusText = when {
            screenSharing -> "Sharing screen · Encrypted call"
            call.connected && call.video -> "Video call · Encrypted"
            call.connected -> "Voice call · Encrypted"
            else -> "Connecting…"
        }
        val muteLabel = if (call.muted) "Unmute" else "Mute"

        val builder = NotificationCompat.Builder(this, YapNotificationChannels.CHANNEL_ONGOING_CALL)
            .setSmallIcon(YapNotificationChannels.resolveSmallIcon(this))
            .setContentTitle(call.caller)
            .setContentText(statusText)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(openAppPendingIntent)
            .setStyle(
                NotificationCompat.CallStyle.forOngoingCall(person, hangUpPendingIntent)
                    .setIsVideo(call.video)
            )
            .addAction(0, muteLabel, toggleMutePendingIntent)

        if (call.connected && callStartTimestampMs > 0L) {
            builder.setWhen(callStartTimestampMs).setUsesChronometer(true)
        }

        return builder.build()
    }

    private fun buildScreenShareOnlyNotification(): Notification {
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val openAppPendingIntent = PendingIntent.getActivity(
            this,
            2010,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, YapNotificationChannels.CHANNEL_ONGOING_CALL)
            .setSmallIcon(YapNotificationChannels.resolveSmallIcon(this))
            .setContentTitle("Yappitron")
            .setContentText("Sharing your screen")
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(openAppPendingIntent)
            .build()
    }

    private fun startRingtoneAndVibration() {
        stopRingtoneAndVibration()

        val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        val ringerMode = audioManager?.ringerMode ?: AudioManager.RINGER_MODE_NORMAL

        if (ringerMode == AudioManager.RINGER_MODE_NORMAL) {
            try {
                val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                val tone = RingtoneManager.getRingtone(applicationContext, uri)
                if (tone != null) {
                    tone.audioAttributes = AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        tone.isLooping = true
                    }
                    tone.play()
                    ringtone = tone
                }
            } catch (e: RuntimeException) {
                Log.w(TAG, "Could not start ringtone: ${e.message}")
            }
        }

        if (ringerMode != AudioManager.RINGER_MODE_SILENT) {
            try {
                val vib = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
                } else {
                    @Suppress("DEPRECATION")
                    getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                }
                if (vib != null && vib.hasVibrator()) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        vib.vibrate(VibrationEffect.createWaveform(RING_VIBRATION_PATTERN, 0))
                    } else {
                        @Suppress("DEPRECATION")
                        vib.vibrate(RING_VIBRATION_PATTERN, 0)
                    }
                    vibrator = vib
                }
            } catch (e: RuntimeException) {
                Log.w(TAG, "Could not start ring vibration: ${e.message}")
            }
        }
    }

    private fun stopRingtoneAndVibration() {
        try {
            ringtone?.stop()
        } catch (_: RuntimeException) {
        } finally {
            ringtone = null
        }

        try {
            vibrator?.cancel()
        } catch (_: RuntimeException) {
        } finally {
            vibrator = null
        }
    }

    private fun acquireRingWakeLock() {
        releaseWakeLock()
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "yappitron:incoming_call").apply {
                setReferenceCounted(false)
                acquire(INCOMING_RING_TIMEOUT_MS + 5_000L)
            }
        } catch (e: RuntimeException) {
            Log.w(TAG, "Could not acquire incoming call WakeLock: ${e.message}")
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (_: RuntimeException) {
        } finally {
            wakeLock = null
        }
    }

    private fun stopCallService() {
        if (needsForegroundStart && !isInForeground) {
            promoteMinimalFallbackForeground()
        }
        stopRingtoneAndVibration()
        releaseWakeLock()
        mainHandler.removeCallbacks(ringTimeoutRunnable)
        currentCall = null
        screenSharing = false
        callStartTimestampMs = 0L
        isInForeground = false
        needsForegroundStart = false
        YapCallCoordinator.updateActiveCall(null)
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        NotificationManagerCompat.from(this).cancel(NOTIFICATION_ID_CALL)
        stopSelf()
    }
}
