package tech.leafyserver.yappitron

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.telecom.CallAudioState
import android.telecom.Connection
import android.telecom.ConnectionRequest
import android.telecom.ConnectionService
import android.telecom.DisconnectCause
import android.telecom.PhoneAccount
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.telecom.VideoProfile
import android.util.Log
import androidx.annotation.RequiresApi
import java.util.concurrent.ConcurrentHashMap

/**
 * Self-managed Android Telecom ConnectionService for Yappitron VoIP calls (API 26+).
 *
 * Registers a self-managed PhoneAccount so Android's audio routing, Bluetooth headsets, and
 * concurrent cellular call handling interoperate cleanly with Yappitron voice & video calls.
 */
class YapConnectionService : ConnectionService() {

    companion object {
        private const val TAG = "YapConnectionService"
        private const val PHONE_ACCOUNT_ID = "yappitron_voip"
        private const val SCHEME_YAPPITRON = "yappitron"

        private const val EXTRA_UUID = "yap_uuid"
        private const val EXTRA_CONV_ID = "yap_conv_id"
        private const val EXTRA_CALL_ID = "yap_call_id"
        private const val EXTRA_CALLER = "yap_caller"
        private const val EXTRA_VIDEO = "yap_video"

        private val connections = ConcurrentHashMap<String, YapTelecomConnection>()

        fun phoneAccountHandle(context: Context): PhoneAccountHandle {
            val component = ComponentName(context.applicationContext, YapConnectionService::class.java)
            return PhoneAccountHandle(component, PHONE_ACCOUNT_ID)
        }

        fun registerPhoneAccount(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            try {
                val telecom = context.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
                    ?: return
                val handle = phoneAccountHandle(context)
                val account = PhoneAccount.builder(handle, "Yappitron")
                    .setCapabilities(
                        PhoneAccount.CAPABILITY_SELF_MANAGED or
                            PhoneAccount.CAPABILITY_SUPPORTS_VIDEO_CALLING
                    )
                    .addSupportedUriScheme(SCHEME_YAPPITRON)
                    .build()
                telecom.registerPhoneAccount(account)
            } catch (e: SecurityException) {
                Log.w(TAG, "Unable to register self-managed PhoneAccount: ${e.message}")
            } catch (e: UnsupportedOperationException) {
                Log.w(TAG, "Telecom self-managed calls unsupported on this device: ${e.message}")
            } catch (e: RuntimeException) {
                Log.w(TAG, "Failed to register PhoneAccount: ${e.message}")
            }
        }

        fun addIncomingCall(
            context: Context,
            uuid: String,
            convId: String,
            callId: String,
            caller: String,
            video: Boolean
        ) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            try {
                registerPhoneAccount(context)
                val telecom = context.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
                    ?: return
                val extras = Bundle().apply {
                    putString(EXTRA_UUID, uuid)
                    putString(EXTRA_CONV_ID, convId)
                    putString(EXTRA_CALL_ID, callId)
                    putString(EXTRA_CALLER, caller)
                    putBoolean(EXTRA_VIDEO, video)
                    putInt(
                        TelecomManager.EXTRA_INCOMING_VIDEO_STATE,
                        if (video) VideoProfile.STATE_BIDIRECTIONAL else VideoProfile.STATE_AUDIO_ONLY
                    )
                }
                telecom.addNewIncomingCall(phoneAccountHandle(context), extras)
            } catch (e: SecurityException) {
                Log.w(TAG, "Telecom addNewIncomingCall rejected: ${e.message}")
            } catch (e: RuntimeException) {
                Log.w(TAG, "Telecom addNewIncomingCall failed: ${e.message}")
            }
        }

        fun placeOutgoingCall(
            context: Context,
            uuid: String,
            convId: String,
            callId: String,
            handleName: String,
            video: Boolean
        ) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            try {
                registerPhoneAccount(context)
                val telecom = context.getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
                    ?: return
                val callExtras = Bundle().apply {
                    putString(EXTRA_UUID, uuid)
                    putString(EXTRA_CONV_ID, convId)
                    putString(EXTRA_CALL_ID, callId)
                    putString(EXTRA_CALLER, handleName)
                    putBoolean(EXTRA_VIDEO, video)
                }
                val outerExtras = Bundle().apply {
                    putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, phoneAccountHandle(context))
                    putBundle(TelecomManager.EXTRA_OUTGOING_CALL_EXTRAS, callExtras)
                    putInt(
                        TelecomManager.EXTRA_START_CALL_WITH_VIDEO_STATE,
                        if (video) VideoProfile.STATE_BIDIRECTIONAL else VideoProfile.STATE_AUDIO_ONLY
                    )
                }
                val address = Uri.fromParts(SCHEME_YAPPITRON, handleName.ifBlank { uuid }, null)
                telecom.placeCall(address, outerExtras)
            } catch (e: SecurityException) {
                Log.w(TAG, "Telecom placeCall rejected: ${e.message}")
            } catch (e: RuntimeException) {
                Log.w(TAG, "Telecom placeCall failed: ${e.message}")
            }
        }

        fun markActive(uuid: String) {
            connections[uuid]?.let { conn ->
                if (conn.state != Connection.STATE_ACTIVE) {
                    conn.setActive()
                }
            }
        }

        fun disconnect(uuid: String, causeCode: Int) {
            connections.remove(uuid)?.let { conn ->
                conn.markDisconnectingFromApp()
                conn.setDisconnected(DisconnectCause(causeCode))
                conn.destroy()
            }
        }

        fun disconnectAll(causeCode: Int) {
            val keys = connections.keys.toList()
            for (uuid in keys) {
                disconnect(uuid, causeCode)
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    override fun onCreateIncomingConnection(
        connectionManagerPhoneAccount: PhoneAccountHandle?,
        request: ConnectionRequest?
    ): Connection {
        val extras = request?.extras ?: Bundle()
        val conn = buildConnection(extras, isIncoming = true)
        conn.setRinging()
        return conn
    }

    @RequiresApi(Build.VERSION_CODES.O)
    override fun onCreateOutgoingConnection(
        connectionManagerPhoneAccount: PhoneAccountHandle?,
        request: ConnectionRequest?
    ): Connection {
        val extras = request?.extras ?: Bundle()
        val conn = buildConnection(extras, isIncoming = false)
        conn.setDialing()
        return conn
    }

    override fun onCreateIncomingConnectionFailed(
        connectionManagerPhoneAccount: PhoneAccountHandle?,
        request: ConnectionRequest?
    ) {
        val uuid = request?.extras?.getString(EXTRA_UUID)
        Log.w(TAG, "Telecom declined incoming connection for $uuid; continuing via CallStyle FGS.")
    }

    override fun onCreateOutgoingConnectionFailed(
        connectionManagerPhoneAccount: PhoneAccountHandle?,
        request: ConnectionRequest?
    ) {
        val uuid = request?.extras?.getString(EXTRA_UUID)
        Log.w(TAG, "Telecom declined outgoing connection for $uuid; continuing via CallStyle FGS.")
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun buildConnection(extras: Bundle, isIncoming: Boolean): YapTelecomConnection {
        val uuid = extras.getString(EXTRA_UUID).orEmpty().ifBlank { "call-${System.nanoTime()}" }
        val convId = extras.getString(EXTRA_CONV_ID).orEmpty()
        val callId = extras.getString(EXTRA_CALL_ID).orEmpty()
        val caller = extras.getString(EXTRA_CALLER).orEmpty().ifBlank { "Yappitron Call" }
        val video = extras.getBoolean(EXTRA_VIDEO, false)

        return YapTelecomConnection(
            context = applicationContext,
            uuid = uuid,
            convId = convId,
            callId = callId,
            caller = caller,
            video = video
        ).apply {
            connectionProperties = Connection.PROPERTY_SELF_MANAGED
            connectionCapabilities = Connection.CAPABILITY_MUTE
            audioModeIsVoip = true
            videoState = if (video) VideoProfile.STATE_BIDIRECTIONAL else VideoProfile.STATE_AUDIO_ONLY
            setCallerDisplayName(caller, TelecomManager.PRESENTATION_ALLOWED)
            setAddress(
                Uri.fromParts(SCHEME_YAPPITRON, caller, null),
                TelecomManager.PRESENTATION_ALLOWED
            )
            if (isIncoming) {
                setInitializing()
            }
            connections[uuid] = this
        }
    }

    private class YapTelecomConnection(
        private val context: Context,
        val uuid: String,
        val convId: String,
        val callId: String,
        val caller: String,
        val video: Boolean
    ) : Connection() {

        @Volatile
        private var appInitiatedDisconnect = false
        private var lastMuted: Boolean? = null

        fun markDisconnectingFromApp() {
            appInitiatedDisconnect = true
        }

        override fun onShowIncomingCallUi() {
            // Incoming UI is already presented by YapCallService (CallStyle + IncomingCallActivity).
        }

        override fun onAnswer() {
            onAnswer(videoState)
        }

        override fun onAnswer(videoState: Int) {
            val answerVideo = video || VideoProfile.isVideo(videoState)
            setActive()
            YapCallService.acceptCall(context, uuid, convId, callId, caller, answerVideo)
        }

        override fun onReject() {
            connections.remove(uuid)
            setDisconnected(DisconnectCause(DisconnectCause.REJECTED))
            destroy()
            if (!appInitiatedDisconnect) {
                YapCallService.declineCall(context, uuid, convId, callId)
            }
        }

        override fun onDisconnect() {
            connections.remove(uuid)
            setDisconnected(DisconnectCause(DisconnectCause.LOCAL))
            destroy()
            if (!appInitiatedDisconnect) {
                YapCallService.endCallFromNative(context, uuid, convId, callId)
            }
        }

        override fun onAbort() {
            connections.remove(uuid)
            setDisconnected(DisconnectCause(DisconnectCause.CANCELED))
            destroy()
            if (!appInitiatedDisconnect) {
                YapCallService.endCallFromNative(context, uuid, convId, callId)
            }
        }

        @Deprecated("Deprecated in Java")
        @Suppress("DEPRECATION")
        override fun onCallAudioStateChanged(state: CallAudioState?) {
            val muted = state?.isMuted ?: return
            val previous = lastMuted
            lastMuted = muted
            if (previous != null && previous != muted) {
                YapCallCoordinator.notifyMuteChanged(uuid, muted)
            }
        }
    }
}
