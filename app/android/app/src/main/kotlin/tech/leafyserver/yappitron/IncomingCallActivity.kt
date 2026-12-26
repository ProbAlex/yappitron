package tech.leafyserver.yappitron

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.Space
import android.widget.TextView
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import java.lang.ref.WeakReference

/**
 * Native dark Tidepool incoming-call screen presented over the lock screen via FullScreenIntent.
 *
 * Uses pure Android Views with zero AppCompat or Flutter engine startup latency so the ringing UI
 * appears instantly even when the app process was cold-started from an FCM wake-up.
 */
class IncomingCallActivity : Activity() {

    companion object {
        private const val COLOR_BG_DEEP = 0xFF0B1920.toInt()
        private const val COLOR_SURFACE = 0xFF132833.toInt()
        private const val COLOR_AVATAR_BG = 0xFF1A6B69.toInt()
        private const val COLOR_AVATAR_STROKE = 0xFF2FA8A1.toInt()
        private const val COLOR_TEXT_PRIMARY = 0xFFF2F7F9.toInt()
        private const val COLOR_TEXT_SECONDARY = 0xFF93B3BF.toInt()
        private const val COLOR_ACCEPT = 0xFF1E9E66.toInt()
        private const val COLOR_DECLINE = 0xFFD93B3E.toInt()

        @Volatile
        private var currentInstance: WeakReference<IncomingCallActivity>? = null

        fun dismissIfShowing(uuid: String?) {
            val activity = currentInstance?.get() ?: return
            if (uuid.isNullOrBlank() || activity.callUuid == uuid) {
                activity.runOnUiThread {
                    if (!activity.isFinishing) {
                        activity.finish()
                    }
                }
            }
        }
    }

    private var callUuid: String = ""
    private var convId: String = ""
    private var callId: String = ""
    private var callerName: String = "Incoming call"
    private var isVideoCall: Boolean = false

    private lateinit var avatarInitialView: TextView
    private lateinit var callerNameView: TextView
    private lateinit var callTypeView: TextView
    private var backInvokedCallback: Any? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        currentInstance = WeakReference(this)

        configureLockScreenWindow()
        readExtras(intent)
        setContentView(buildContentView())
        bindCallDetails()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val callback = OnBackInvokedCallback {
                // Ignore predictive back while ringing; user must explicitly Accept or Decline.
            }
            onBackInvokedDispatcher.registerOnBackInvokedCallback(
                OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                callback
            )
            backInvokedCallback = callback
        }
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        if (intent != null) {
            setIntent(intent)
            readExtras(intent)
            bindCallDetails()
        }
    }

    override fun onDestroy() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            (backInvokedCallback as? OnBackInvokedCallback)?.let {
                onBackInvokedDispatcher.unregisterOnBackInvokedCallback(it)
            }
            backInvokedCallback = null
        }
        if (currentInstance?.get() === this) {
            currentInstance = null
        }
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        // Ignore accidental Back press while ringing; user must explicitly Accept or Decline.
    }

    private fun configureLockScreenWindow() {
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }
        @Suppress("DEPRECATION")
        window.statusBarColor = COLOR_BG_DEEP
        @Suppress("DEPRECATION")
        window.navigationBarColor = COLOR_BG_DEEP
    }

    private fun readExtras(source: Intent?) {
        callUuid = source?.getStringExtra(YapCallService.EXTRA_UUID).orEmpty()
        convId = source?.getStringExtra(YapCallService.EXTRA_CONV_ID).orEmpty()
        callId = source?.getStringExtra(YapCallService.EXTRA_CALL_ID).orEmpty().ifBlank { callUuid }
        callerName = source?.getStringExtra(YapCallService.EXTRA_CALLER).orEmpty().ifBlank { "Incoming call" }
        isVideoCall = source?.getBooleanExtra(YapCallService.EXTRA_VIDEO, false) ?: false
    }

    private fun bindCallDetails() {
        val initial = callerName.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "Y"
        avatarInitialView.text = initial
        callerNameView.text = callerName
        callTypeView.text = if (isVideoCall) "Yappitron Video Call" else "Yappitron Voice Call"
    }

    private fun buildContentView(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setBackgroundColor(COLOR_BG_DEEP)
            setPadding(dp(28), dp(64), dp(28), dp(52))
            fitsSystemWindows = true
        }

        // Encrypted badge pill
        val badge = TextView(this).apply {
            text = "End-to-end encrypted"
            setTextColor(COLOR_TEXT_SECONDARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setPadding(dp(14), dp(6), dp(14), dp(6))
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(999).toFloat()
                setColor(COLOR_SURFACE)
            }
        }
        root.addView(
            badge,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )

        root.addView(Space(this), LinearLayout.LayoutParams(0, dp(48)))

        // Tidepool monogram avatar circle
        avatarInitialView = TextView(this).apply {
            gravity = Gravity.CENTER
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 40f)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(COLOR_AVATAR_BG)
                setStroke(dp(2), COLOR_AVATAR_STROKE)
            }
        }
        root.addView(avatarInitialView, LinearLayout.LayoutParams(dp(104), dp(104)))

        root.addView(Space(this), LinearLayout.LayoutParams(0, dp(24)))

        callerNameView = TextView(this).apply {
            gravity = Gravity.CENTER
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 30f)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            maxLines = 2
        }
        root.addView(
            callerNameView,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )

        root.addView(Space(this), LinearLayout.LayoutParams(0, dp(10)))

        callTypeView = TextView(this).apply {
            gravity = Gravity.CENTER
            setTextColor(COLOR_TEXT_SECONDARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = Typeface.create("sans-serif", Typeface.NORMAL)
        }
        root.addView(
            callTypeView,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )

        // Flexible spacer pushes action controls into comfortable thumb reach.
        root.addView(
            Space(this),
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f)
        )

        // Action row: Decline & Accept
        val actionsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }

        val declineControl = buildCallActionButton(
            label = "Decline",
            symbol = "✕",
            fillColor = COLOR_DECLINE,
            contentDescriptionText = "Decline call"
        ) {
            onDeclineClicked()
        }

        val acceptControl = buildCallActionButton(
            label = "Accept",
            symbol = "✓",
            fillColor = COLOR_ACCEPT,
            contentDescriptionText = "Accept call"
        ) {
            onAcceptClicked()
        }

        actionsRow.addView(declineControl)
        actionsRow.addView(Space(this), LinearLayout.LayoutParams(dp(56), 0))
        actionsRow.addView(acceptControl)

        root.addView(
            actionsRow,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )

        return root
    }

    private fun buildCallActionButton(
        label: String,
        symbol: String,
        fillColor: Int,
        contentDescriptionText: String,
        onClick: () -> Unit
    ): View {
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            isClickable = true
            isFocusable = true
            contentDescription = contentDescriptionText
            setOnClickListener { onClick() }
        }

        val circle = TextView(this).apply {
            text = symbol
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 28f)
            typeface = Typeface.create("sans-serif", Typeface.BOLD)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(fillColor)
            }
        }
        column.addView(circle, LinearLayout.LayoutParams(dp(76), dp(76)))

        column.addView(Space(this), LinearLayout.LayoutParams(0, dp(12)))

        val caption = TextView(this).apply {
            text = label
            gravity = Gravity.CENTER
            setTextColor(COLOR_TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        }
        column.addView(
            caption,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )

        return column
    }

    private fun onAcceptClicked() {
        val accept = {
            YapCallService.acceptCall(this, callUuid, convId, callId, callerName, isVideoCall)
            finish()
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            if (km != null && km.isKeyguardLocked) {
                km.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                    override fun onDismissSucceeded() {
                        if (!isFinishing && !isDestroyed) {
                            accept()
                        }
                    }

                    override fun onDismissCancelled() {
                        // Do not accept or launch MainActivity when unlock is cancelled; keep the
                        // ringing screen visible so the user can unlock or explicitly decline.
                    }

                    override fun onDismissError() {
                        // Do not bypass keyguard on dismiss error; keep the ringing screen visible.
                    }
                })
                return
            }
        }
        accept()
    }

    private fun onDeclineClicked() {
        YapCallService.declineCall(this, callUuid, convId, callId)
        finish()
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics
        ).toInt()
}
