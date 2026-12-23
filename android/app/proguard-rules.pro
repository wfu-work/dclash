
# Keep stack traces deobfuscatable via mapping.txt without leaking source filenames.
-keepattributes SourceFile,LineNumberTable,Signature,InnerClasses,EnclosingMethod,RuntimeVisibleAnnotations,RuntimeVisibleParameterAnnotations,AnnotationDefault
-renamesourcefileattribute SourceFile

# Preserve native JNI methods across all classes.
-keepclasseswithmembernames class * {
    native <methods>;
}

# Flutter embedding & engine entry points.
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Gson reflection contracts: keep TypeToken subclasses, @SerializedName members,
# and all Kotlin data/enum models exchanged with Flutter or the Go core.
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken
-keepclassmembers class * {
    @com.google.gson.annotations.SerializedName <fields>;
}

-keep class com.cloudrift.dclash.models.** { *; }
-keep class com.cloudrift.dclash.service.models.** { *; }
-keep enum com.cloudrift.dclash.common.** { *; }

# Keep Android manifest components & custom Flutter plugins referenced at startup.
-keep class com.cloudrift.dclash.DClashApplication { *; }
-keep class com.cloudrift.dclash.MainActivity { *; }
-keep class com.cloudrift.dclash.QuickActionActivity { *; }
-keep class com.cloudrift.dclash.TileService { *; }
-keep class com.cloudrift.dclash.ServiceBroadcastReceiver { *; }
-keep class com.cloudrift.dclash.service.VpnService { *; }
-keep class com.cloudrift.dclash.service.ProxyService { *; }
-keep class com.cloudrift.dclash.service.FilesProvider { *; }
-keep class com.cloudrift.dclash.plugins.** { *; }

# Gomobile / Go JNI bridge & Java/Kotlin callback implementations invoked from Go.
-keep class go.** { *; }
-keep class com.cloudrift.dclash.core.mobile.** { *; }
-keep class * implements go.Seq$Proxy { *; }
-keep class * implements com.cloudrift.dclash.core.mobile.TunHandler { *; }
-keep class * implements com.cloudrift.dclash.core.mobile.ResultHandler { *; }

# Flutter's PlayStoreDeferredComponentManager references Play Core optionally.
-dontwarn com.google.android.play.core.**

# Avoid missing-class noise for optional JVM annotations referenced by dependencies.
-dontwarn javax.annotation.**
-dontwarn org.codehaus.mojo.animal_sniffer.**
-dontwarn com.google.errorprone.annotations.**

