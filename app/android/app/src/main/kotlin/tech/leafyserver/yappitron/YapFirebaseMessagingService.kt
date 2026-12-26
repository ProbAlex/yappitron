package tech.leafyserver.yappitron

import com.google.firebase.messaging.RemoteMessage
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService
import java.util.UUID

/**
 * Native FirebaseMessagingService that intercepts high-priority data-only incoming call pushes
 * (`t == "call"` and `t == "call_cancel"`) directly in native Kotlin so CallStyle +
 * IncomingCallActivity wake immediately even when the app is killed or in Doze.
 *
 * Subclasses [FlutterFirebaseMessagingService] so `onNewToken`, `onRegistered`, and
 * `onUnregistered` continue forwarding transparently to the `firebase_messaging` Flutter plugin.
 */
class YapFirebaseMessagingService : FlutterFirebaseMessagingService() {

    override fun onMessageReceived(remoteMessage: RemoteMessage) {
        val data = remoteMessage.data
        when (data["t"]) {
            "call" -> {
                val callId = data["call_id"] ?: data["callId"] ?: ""
                val uuid = data["uuid"]?.takeIf { it.isNotBlank() }
                    ?: callId.takeIf { it.isNotBlank() }
                    ?: UUID.randomUUID().toString()
                val convId = data["c"]?.takeIf { it.isNotBlank() }
                    ?: data["conv_id"]?.takeIf { it.isNotBlank() }
                    ?: data["convId"].orEmpty()
                val caller = data["caller"]?.takeIf { it.isNotBlank() }
                    ?: data["caller_name"]?.takeIf { it.isNotBlank() }
                    ?: "Incoming call"
                val videoFlag = data["video"]?.lowercase()
                val video = videoFlag == "true" || videoFlag == "1"

                YapNotificationChannels.ensure(applicationContext)
                YapCallService.showIncomingCall(
                    context = applicationContext,
                    uuid = uuid,
                    convId = convId,
                    callId = callId.ifBlank { uuid },
                    caller = caller,
                    video = video
                )
            }

            "call_cancel" -> {
                val callId = data["call_id"] ?: data["callId"] ?: ""
                val uuid = data["uuid"]?.takeIf { it.isNotBlank() } ?: callId
                YapCallService.dismissIncomingCall(
                    context = applicationContext,
                    uuid = uuid,
                    callId = callId
                )
            }

            else -> {
                super.onMessageReceived(remoteMessage)
            }
        }
    }
}
