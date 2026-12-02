# ar_flutter_plugin_2 (SceneView 4.30.0) — rules passed to the app's R8 (release builds).
#
# SceneView 4 compiles against two optional libraries it does not ship (declared compileOnly
# in arsceneview): Android XR ARCore and Play Services Nearby. The app keeps every
# io.github.sceneview class, so R8 sees the references and would stop the release build with
# "Missing classes detected". MITRA uses neither feature.
-dontwarn androidx.xr.**
-dontwarn com.google.android.gms.nearby.**

# Filament, ARCore and the math library are kept by SceneView's own consumer rules and by the
# app's proguard-rules.pro; repeated here so the plugin is safe in any app.
-keep class com.google.android.filament.** { *; }
-keep class com.google.ar.core.** { *; }
-keep class dev.romainguy.kotlin.math.** { *; }
-keep class io.github.sceneview.** { *; }
-dontwarn io.github.sceneview.**
