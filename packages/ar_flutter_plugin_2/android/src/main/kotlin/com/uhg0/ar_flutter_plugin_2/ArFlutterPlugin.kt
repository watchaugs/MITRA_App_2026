package com.uhg0.ar_flutter_plugin_2

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding

class ArFlutterPlugin : FlutterPlugin, ActivityAware {
    private var activityBinding: ActivityPluginBinding? = null
    private val cameraPermission = CameraPermission()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        // Registered once, here. The factory reads the current activity each time a view is
        // created, so a configuration change no longer needs a second registration.
        binding.platformViewRegistry.registerViewFactory(
            "ar_flutter_plugin_2",
            ArViewFactory(
                messenger = binding.binaryMessenger,
                activityProvider = { activityBinding?.activity },
                cameraPermission = cameraPermission,
            ),
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {}

    private fun attach(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(cameraPermission)
    }

    private fun detach() {
        activityBinding?.removeRequestPermissionsResultListener(cameraPermission)
        activityBinding = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = attach(binding)
    override fun onDetachedFromActivityForConfigChanges() = detach()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = attach(binding)
    override fun onDetachedFromActivity() = detach()
}
