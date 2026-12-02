// Adapted from SceneView's flutter plugin (io.github.sceneview.flutter.PlatformViewOwners,
// SceneView 4.78.0, Apache License 2.0, https://github.com/sceneview/sceneview).
// Changes for MITRA: always installed (MainActivity is a plain FlutterActivity, which sets
// no view-tree owners), and an app-requested pause (disableCamera / enableCamera).
package com.uhg0.ar_flutter_plugin_2

import android.app.Activity
import android.app.Application
import android.os.Build
import android.os.Bundle
import androidx.compose.runtime.Recomposer
import androidx.compose.ui.platform.AndroidUiDispatcher
import androidx.compose.ui.platform.ComposeView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.ViewModelStoreOwner
import androidx.lifecycle.setViewTreeLifecycleOwner
import androidx.lifecycle.setViewTreeViewModelStoreOwner
import androidx.savedstate.SavedStateRegistry
import androidx.savedstate.SavedStateRegistryController
import androidx.savedstate.SavedStateRegistryOwner
import androidx.savedstate.setViewTreeSavedStateRegistryOwner
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Lifecycle, saved-state and view-model owners for the AR [ComposeView] inside a Flutter
 * platform view, plus the [Recomposer] it renders with.
 *
 * The lifecycle follows the host [Activity] (paused → STARTED, stopped → CREATED,
 * resumed → RESUMED), so ARSceneView pauses and resumes the ARCore session with the app.
 * [setPausedByApp] holds it at STARTED (session paused, camera released) while true.
 * [destroy] ends at DESTROYED; call it after the composition is disposed.
 */
internal class PlatformViewOwners(private val activity: Activity) :
    LifecycleOwner, SavedStateRegistryOwner, ViewModelStoreOwner {

    private val lifecycleRegistry = LifecycleRegistry(this)
    private val savedStateController = SavedStateRegistryController.create(this)
    private val recomposerScope = CoroutineScope(AndroidUiDispatcher.CurrentThread)
    val recomposer = Recomposer(recomposerScope.coroutineContext)

    override val lifecycle: Lifecycle get() = lifecycleRegistry
    override val savedStateRegistry: SavedStateRegistry
        get() = savedStateController.savedStateRegistry
    override val viewModelStore = ViewModelStore()

    private var hostState: Lifecycle.State = initialState(activity)
    private var pausedByApp = false

    private val activityCallbacks = object : Application.ActivityLifecycleCallbacks {
        private fun follow(a: Activity, state: Lifecycle.State) {
            if (a !== activity) return // below API 29 these callbacks are application-wide
            hostState = state
            apply()
        }

        override fun onActivityStarted(a: Activity) = follow(a, Lifecycle.State.STARTED)
        override fun onActivityResumed(a: Activity) = follow(a, Lifecycle.State.RESUMED)
        override fun onActivityPaused(a: Activity) = follow(a, Lifecycle.State.STARTED)
        override fun onActivityStopped(a: Activity) = follow(a, Lifecycle.State.CREATED)
        override fun onActivityCreated(a: Activity, savedInstanceState: Bundle?) {}
        override fun onActivitySaveInstanceState(a: Activity, outState: Bundle) {}
        override fun onActivityDestroyed(a: Activity) {} // Flutter disposes the view → destroy()
    }

    init {
        savedStateController.performAttach()
        savedStateController.performRestore(null)
        apply()
        recomposerScope.launch(start = CoroutineStart.UNDISPATCHED) {
            recomposer.runRecomposeAndApplyChanges()
        }
        if (Build.VERSION.SDK_INT >= 29) {
            activity.registerActivityLifecycleCallbacks(activityCallbacks)
        } else {
            activity.application.registerActivityLifecycleCallbacks(activityCallbacks)
        }
    }

    fun install(view: ComposeView) {
        view.setViewTreeLifecycleOwner(this)
        view.setViewTreeSavedStateRegistryOwner(this)
        view.setViewTreeViewModelStoreOwner(this)
        view.setParentCompositionContext(recomposer)
    }

    /** Pause (true) or resume (false) the AR session at the app's request. */
    fun setPausedByApp(paused: Boolean) {
        pausedByApp = paused
        apply()
    }

    private fun apply() {
        if (lifecycleRegistry.currentState == Lifecycle.State.DESTROYED) return
        val target = if (pausedByApp && hostState == Lifecycle.State.RESUMED) {
            Lifecycle.State.STARTED
        } else {
            hostState
        }
        if (lifecycleRegistry.currentState != target) lifecycleRegistry.currentState = target
    }

    /** Moves to DESTROYED and stops the recomposer. Safe to call more than once. */
    fun destroy() {
        if (lifecycleRegistry.currentState == Lifecycle.State.DESTROYED) return
        if (Build.VERSION.SDK_INT >= 29) {
            activity.unregisterActivityLifecycleCallbacks(activityCallbacks)
        } else {
            activity.application.unregisterActivityLifecycleCallbacks(activityCallbacks)
        }
        lifecycleRegistry.currentState = Lifecycle.State.DESTROYED
        viewModelStore.clear()
        recomposer.cancel()
        recomposerScope.cancel()
    }

    private companion object {
        /** FlutterActivity is a LifecycleOwner: start from its state (RESUMED while Flutter runs). */
        fun initialState(activity: Activity): Lifecycle.State =
            when (val state = (activity as? LifecycleOwner)?.lifecycle?.currentState) {
                null -> Lifecycle.State.RESUMED
                Lifecycle.State.INITIALIZED, Lifecycle.State.DESTROYED -> Lifecycle.State.CREATED
                else -> state
            }
    }
}
