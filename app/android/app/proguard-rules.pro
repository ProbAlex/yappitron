# Yappitron native classes (MethodChannel handlers, services, Telecom, FCM)
-keep class tech.leafyserver.yappitron.** { *; }

# FlutterSecureStorage cipher classes instantiated reflectively by algorithm enum
-keep class com.it_nomads.fluttersecurestorage.ciphers.** { *; }
-keepclassmembers enum com.it_nomads.fluttersecurestorage.ciphers.** {
    public static **[] values();
    public static ** valueOf(java.lang.String);
}

# LiveKit & WebRTC native bindings and audio routing
-keep class io.livekit.** { *; }
-keep class com.twilio.audioswitch.** { *; }
-keep class com.cloudwebrtc.webrtc.** { *; }
-keep class org.webrtc.** { *; }
-keep class org.jni_zero.** { *; }
-dontwarn org.jni_zero.JniZeroJni

# Firebase Messaging Flutter bridge subclassed by YapFirebaseMessagingService
-keep class io.flutter.plugins.firebase.messaging.** { *; }
