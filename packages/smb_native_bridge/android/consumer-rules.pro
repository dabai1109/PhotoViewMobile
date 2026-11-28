# smbj 与底层事件总线 mbassy 在 Android 上不使用的桌面 JVM 可选类（Kerberos GSSAPI / EL）
-dontwarn org.ietf.jgss.**
-dontwarn javax.el.**
-dontwarn javax.security.auth.kerberos.**
-dontwarn org.bouncycastle.**
-dontwarn net.engio.mbassy.**
-dontwarn com.hierynomus.smbj.**

# 保留插件与 smbj 核心反射类
-keep class com.photoview.smbnativebridge.** { *; }
-keep class com.hierynomus.smbj.** { *; }
-keep class com.hierynomus.mssmb2.** { *; }
-keep class com.hierynomus.msfscc.** { *; }
