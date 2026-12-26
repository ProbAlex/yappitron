package tech.leafyserver.yappitron

import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL_WINDOW = "yappitron/window"
        private const val CHANNEL_SCREEN = "tech.leafyserver.yappitron/screen"
        private const val CHANNEL_CALLKIT = "tech.leafyserver.yappitron/callkit"
        private const val CHANNEL_MEDIA = "tech.leafyserver.yappitron/media"
    }

    private var callkitChannel: MethodChannel? = null
    private var mediaHandler: YapMediaHandler? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        YapNotificationChannels.ensure(this)
        YapConnectionService.registerPhoneAccount(this)
        captureCallIntent(intent, deliverImmediately = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureCallIntent(intent, deliverImmediately = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // Screen-capture protection (FLAG_SECURE). Exposed under both the existing channel name
        // ("yappitron/window") and the canonical namespace ("tech.leafyserver.yappitron/screen").
        val secureHandler = MethodChannel.MethodCallHandler { call, result ->
            handleScreenSecurity(call, result)
        }
        MethodChannel(messenger, CHANNEL_WINDOW).setMethodCallHandler(secureHandler)
        MethodChannel(messenger, CHANNEL_SCREEN).setMethodCallHandler(secureHandler)

        // Native call lifecycle, Telecom/CallStyle, and screen-share FGS channel.
        val callChannel = MethodChannel(messenger, CHANNEL_CALLKIT)
        callkitChannel = callChannel
        callChannel.setMethodCallHandler { call, result ->
            handleCallkitMethod(call, result)
        }

        // Native photo encoding, MediaStore gallery saving, and OS settings channel.
        mediaHandler?.dispose()
        val media = YapMediaHandler(applicationContext)
        mediaHandler = media
        MethodChannel(messenger, CHANNEL_MEDIA).setMethodCallHandler(media)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        YapCallCoordinator.setListener(null)
        callkitChannel?.setMethodCallHandler(null)
        callkitChannel = null
        mediaHandler?.dispose()
        mediaHandler = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun handleScreenSecurity(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "setSecure") {
            val enabled = call.argument<Boolean>("enabled") ?: false
            if (enabled) {
                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
            result.success(null)
        } else {
            result.notImplemented()
        }
    }

    private fun handleCallkitMethod(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "init" -> {
                YapNotificationChannels.ensure(this)
                YapConnectionService.registerPhoneAccount(this)
                attachCallListener()
                val pending = YapCallCoordinator.consumePendingLaunchCall()
                val response = HashMap<String, Any>()
                response["callKitEnabled"] = true
                response["audioSessionActivated"] = false
                if (pending != null) {
                    response.putAll(pending)
                    response["launchCall"] = pending
                }
                result.success(response)
            }

            "reportIncomingCallAnswered" -> {
                val uuid = call.argument<String>("uuid").orEmpty()
                if (uuid.isBlank()) {
                    result.success(null)
                    return
                }
                val active = YapCallCoordinator.activeCall
                val convId = call.argument<String>("convId").orEmpty().ifBlank { active?.convId.orEmpty() }
                val callId = call.argument<String>("callId").orEmpty()
                    .ifBlank { active?.callId.orEmpty().ifBlank { uuid } }
                val caller = call.argument<String>("caller").orEmpty()
                    .ifBlank { call.argument<String>("handle").orEmpty() }
                    .ifBlank { active?.caller.orEmpty().ifBlank { "Yappitron Call" } }
                val video = call.argument<Boolean>("video") ?: active?.video ?: false
                YapCallService.acceptCall(
                    context = this,
                    uuid = uuid,
                    convId = convId,
                    callId = callId,
                    caller = caller,
                    video = video,
                    launchActivity = false,
                    notifyCoordinator = false
                )
                result.success(null)
            }

            "reportOutgoingCall" -> {
                val uuid = call.argument<String>("uuid").orEmpty()
                val convId = call.argument<String>("convId").orEmpty()
                val callId = call.argument<String>("callId").orEmpty()
                val handle = call.argument<String>("handle").orEmpty()
                val video = call.argument<Boolean>("video") ?: false
                if (uuid.isBlank()) {
                    result.error("INVALID_ARGS", "reportOutgoingCall requires uuid", null)
                    return
                }
                YapCallService.startOutgoingCall(this, uuid, convId, callId, handle, video)
                result.success(null)
            }

            "reportCallConnected" -> {
                val uuid = call.argument<String>("uuid").orEmpty()
                YapCallService.markConnected(this, uuid)
                result.success(null)
            }

            "reportCallEnded" -> {
                val uuid = call.argument<String>("uuid").orEmpty()
                val reason = call.argument<String>("reason") ?: "localEnded"
                YapCallService.endCall(this, uuid, reason)
                result.success(null)
            }

            "setMuted" -> {
                val uuid = call.argument<String>("uuid").orEmpty()
                val muted = call.argument<Boolean>("muted") ?: false
                YapCallService.setMuted(this, uuid, muted)
                result.success(null)
            }

            "setScreenShare" -> {
                val active = call.argument<Boolean>("active") ?: false
                YapCallService.setScreenShare(this, active)
                result.success(null)
            }

            "dismissIncomingCall" -> {
                val uuid = call.argument<String>("uuid").orEmpty()
                YapCallService.dismissIncomingCall(this, uuid)
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun attachCallListener() {
        YapCallCoordinator.setListener(object : YapCallCoordinator.Listener {
            override fun onIncomingCall(
                uuid: String,
                convId: String,
                callId: String,
                caller: String,
                video: Boolean
            ) {
                runOnUiThread {
                    callkitChannel?.invokeMethod(
                        "onIncomingCall",
                        mapOf(
                            "uuid" to uuid,
                            "convId" to convId,
                            "callId" to callId,
                            "caller" to caller,
                            "video" to video
                        )
                    )
                }
            }

            override fun onAnswerCall(uuid: String, convId: String, callId: String, video: Boolean) {
                runOnUiThread {
                    callkitChannel?.invokeMethod(
                        "onAnswerCall",
                        mapOf(
                            "uuid" to uuid,
                            "convId" to convId,
                            "callId" to callId,
                            "video" to video
                        )
                    )
                }
            }

            override fun onEndCall(uuid: String, convId: String, callId: String) {
                runOnUiThread {
                    callkitChannel?.invokeMethod(
                        "onEndCall",
                        mapOf(
                            "uuid" to uuid,
                            "convId" to convId,
                            "callId" to callId
                        )
                    )
                }
            }

            override fun onMuteChanged(uuid: String, muted: Boolean) {
                runOnUiThread {
                    callkitChannel?.invokeMethod(
                        "onMuteChanged",
                        mapOf(
                            "uuid" to uuid,
                            "muted" to muted
                        )
                    )
                }
            }
        })
    }

    private fun captureCallIntent(source: Intent?, deliverImmediately: Boolean) {
        if (source == null) return
        val action = source.getStringExtra(YapCallService.EXTRA_ACTION) ?: return
        val uuid = source.getStringExtra(YapCallService.EXTRA_UUID).orEmpty()
        if (uuid.isBlank()) return
        val convId = source.getStringExtra(YapCallService.EXTRA_CONV_ID).orEmpty()
        val callId = source.getStringExtra(YapCallService.EXTRA_CALL_ID).orEmpty().ifBlank { uuid }
        val caller = source.getStringExtra(YapCallService.EXTRA_CALLER).orEmpty()
        val video = source.getBooleanExtra(YapCallService.EXTRA_VIDEO, false)

        // Strip extras so activity recreation never replays the same call action twice.
        source.removeExtra(YapCallService.EXTRA_ACTION)

        if (action == YapCallService.ACTION_ACCEPT_CALL) {
            // Direct Accept from the CallStyle notification PendingIntent: transition the service
            // to ongoing call and stop ringtone without firing a duplicate startActivity().
            YapCallService.acceptCall(
                context = this,
                uuid = uuid,
                convId = convId,
                callId = callId,
                caller = caller,
                video = video,
                launchActivity = false,
                notifyCoordinator = false
            )
            if (deliverImmediately && callkitChannel != null) {
                YapCallCoordinator.notifyAnswerCall(uuid, convId, callId, caller, video)
            } else {
                YapCallCoordinator.recordPendingLaunchCall(uuid, convId, callId, caller, video, "answer")
            }
            return
        }

        if (!deliverImmediately || callkitChannel == null) {
            YapCallCoordinator.recordPendingLaunchCall(uuid, convId, callId, caller, video, action)
        }
    }
}
