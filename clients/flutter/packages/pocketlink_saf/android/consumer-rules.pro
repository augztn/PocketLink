# NewPipeExtractor's Rhino dependency references JavaBeans APIs that Android does not provide.
-dontwarn java.beans.**

# OkHttp detects these optional TLS providers at runtime; they are not bundled.
-dontwarn org.bouncycastle.jsse.**
-dontwarn org.conscrypt.**
-dontwarn org.openjsse.**

# JNI method names are resolved from the PAC native symbol table.
-keep class io.github.augztn.pocketlink.ssdbridge.PacNativeBridge { *; }

# JNI resolves the token callback by its method name at runtime.
-keep interface io.github.augztn.pocketlink.ssdbridge.NativeLlamaRuntime$TokenCallback { *; }
-keep class io.github.augztn.pocketlink.ssdbridge.NativeLlamaRuntime { *; }

# CastContext loads this provider by its manifest metadata class name.
-keep class io.github.augztn.pocketlink.ssdbridge.PocketLinkCastOptionsProvider { *; }
