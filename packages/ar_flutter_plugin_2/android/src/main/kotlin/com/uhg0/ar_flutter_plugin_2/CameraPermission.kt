package com.uhg0.ar_flutter_plugin_2

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.PluginRegistry

/**
 * Camera permission for the AR view. SceneView 2.x asked for it inside its view; SceneView 4
 * only does so for a ComponentActivity, and MITRA's MainActivity is a plain FlutterActivity,
 * so the plugin asks itself and receives the answer through Flutter's activity binding.
 */
class CameraPermission : PluginRegistry.RequestPermissionsResultListener {

    private val waiting = mutableListOf<(Boolean) -> Unit>()

    fun isGranted(activity: Activity): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED

    /** Calls [onResult] with true/false once the student has answered (at once if already granted). */
    fun request(activity: Activity, onResult: (Boolean) -> Unit) {
        if (isGranted(activity)) {
            onResult(true)
            return
        }
        val first = waiting.isEmpty()
        waiting += onResult
        if (first) {
            ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.CAMERA), REQUEST_CODE)
        }
    }

    /** Drop a pending callback (the AR view was closed before the answer came). */
    fun cancel(onResult: (Boolean) -> Unit) {
        waiting -= onResult
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val callbacks = waiting.toList()
        waiting.clear()
        callbacks.forEach { it(granted) }
        return true
    }

    companion object {
        const val REQUEST_CODE = 0xA4C // arbitrary, unique within the app
    }
}
