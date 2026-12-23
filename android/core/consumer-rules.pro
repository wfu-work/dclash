-keep class go.** { *; }
-keep class com.cloudrift.dclash.core.mobile.** { *; }
-keep class * implements go.Seq$Proxy { *; }
-keep class * implements com.cloudrift.dclash.core.mobile.TunHandler { *; }
-keep class * implements com.cloudrift.dclash.core.mobile.ResultHandler { *; }
-keepclasseswithmembernames class * {
    native <methods>;
}
