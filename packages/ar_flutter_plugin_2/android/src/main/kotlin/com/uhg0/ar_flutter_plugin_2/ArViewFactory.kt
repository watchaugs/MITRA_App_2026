package com.uhg0.ar_flutter_plugin_2

import android.app.Activity
import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class ArViewFactory(
    private val messenger: BinaryMessenger,
    private val activityProvider: () -> Activity?,
    private val cameraPermission: CameraPermission,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val activity = activityProvider()
            ?: throw IllegalStateException("ar_flutter_plugin_2: the AR view needs an Activity")
        return ArView(context, activity, messenger, viewId, cameraPermission)
    }
}
