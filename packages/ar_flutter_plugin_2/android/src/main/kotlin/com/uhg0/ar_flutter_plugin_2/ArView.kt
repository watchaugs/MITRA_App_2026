package com.uhg0.ar_flutter_plugin_2

// ═════════════════════════════════════════════════════════════════════════════
// AR view for ar_flutter_plugin_2 on SceneView 4 (Filament built for 16 KB pages).
//
// SceneView 4 is Compose-only, so the scene is an ARSceneView inside a ComposeView,
// hosted by this Flutter platform view. Nodes are still created and removed from the
// method-channel handlers exactly as with SceneView 2.x: top-level nodes live in
// [topNodes] and are attached through SceneScope.NodeLifecycle, which gives them the
// per-frame AR updates (anchor poses, hit tests) that SceneView 2 gave its children.
//
// The method-channel contract with the Dart side (arsession_/arobjects_/aranchors_ +
// view id; method names; argument and result shapes) is unchanged.
// ═════════════════════════════════════════════════════════════════════════════

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.opengl.Matrix
import android.os.SystemClock
import android.util.Log
import android.view.LayoutInflater
import android.view.MotionEvent
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.ViewCompositionStrategy
import com.google.android.filament.Engine
import com.google.android.filament.Material
import com.google.android.filament.MaterialInstance
import com.google.ar.core.Anchor.CloudAnchorState
import com.google.ar.core.AugmentedImage
import com.google.ar.core.AugmentedImageDatabase
import com.google.ar.core.Config
import com.google.ar.core.Frame
import com.google.ar.core.Plane
import com.google.ar.core.Pose
import com.google.ar.core.Session
import com.google.ar.core.TrackingState
import com.google.ar.core.exceptions.ImageInsufficientQualityException
import com.google.ar.core.exceptions.SessionPausedException
import com.uhg0.ar_flutter_plugin_2.Serialization.deserializeMatrix4
import com.uhg0.ar_flutter_plugin_2.Serialization.serializeHitResult
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import io.github.sceneview.SurfaceType
import io.github.sceneview.ar.ARSceneScope
import io.github.sceneview.ar.ARSceneView
import io.github.sceneview.ar.arcore.canHostCloudAnchor
import io.github.sceneview.ar.arcore.fps
import io.github.sceneview.ar.node.ARCameraNode
import io.github.sceneview.ar.node.AnchorNode
import io.github.sceneview.ar.node.CloudAnchorNode
import io.github.sceneview.ar.node.HitResultNode
import io.github.sceneview.ar.rememberARCameraNode
import io.github.sceneview.gesture.MoveGestureDetector
import io.github.sceneview.gesture.RotateGestureDetector
import io.github.sceneview.loaders.MaterialLoader
import io.github.sceneview.loaders.ModelLoader
import io.github.sceneview.material.setTexture
import io.github.sceneview.math.Position
import io.github.sceneview.math.Rotation
import io.github.sceneview.math.Scale
import io.github.sceneview.math.Size
import io.github.sceneview.math.Transform
import io.github.sceneview.math.colorOf
import io.github.sceneview.model.ModelInstance
import io.github.sceneview.node.CylinderNode
import io.github.sceneview.node.ModelNode
import io.github.sceneview.node.Node
import io.github.sceneview.node.PlaneNode
import io.github.sceneview.rememberEngine
import io.github.sceneview.rememberMaterialLoader
import io.github.sceneview.rememberModelLoader
import io.github.sceneview.rememberOnGestureListener
import io.github.sceneview.texture.ImageTexture
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.withTimeoutOrNull
import java.io.ByteArrayOutputStream
import java.io.File

class ArView(
    context: Context,
    private val activity: Activity,
    messenger: BinaryMessenger,
    id: Int,
    private val cameraPermission: CameraPermission,
) : PlatformView {

    private val TAG: String = ArView::class.java.name
    private val viewContext: Context = context
    private val mainScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    private val rootLayout: FrameLayout = FrameLayout(context)
    private val composeView = ComposeView(context)
    private val owners = PlatformViewOwners(activity)

    private val sessionChannel = MethodChannel(messenger, "arsession_$id")
    private val objectChannel = MethodChannel(messenger, "arobjects_$id")
    private val anchorChannel = MethodChannel(messenger, "aranchors_$id")

    // ── Scene state (read by the composition) ────────────────────────────────
    private val topNodes = mutableStateListOf<Node>()
    private var cameraGranted by mutableStateOf(false)
    private var planeFindingMode by mutableStateOf(Config.PlaneFindingMode.DISABLED)
    private var depthMode by mutableStateOf(Config.DepthMode.DISABLED)
    private var cloudAnchorMode by mutableStateOf(Config.CloudAnchorMode.DISABLED)
    private var showPlanes by mutableStateOf(true)

    // ── Filament / ARCore objects, set once the composition and session exist ──
    private var engine: Engine? = null
    private var modelLoader: ModelLoader? = null
    private var materialLoader: MaterialLoader? = null
    private var cameraNode: ARCameraNode? = null
    private var session: Session? = null
    private var lastFrame: Frame? = null
    private val permissionDecided = CompletableDeferred<Boolean>()
    private val engineReady = CompletableDeferred<Unit>()
    private val sessionReady = CompletableDeferred<Session>()
    private var disposed = false

    // ── Same bookkeeping as the SceneView 2 version ──────────────────────────
    private val nodesMap = mutableMapOf<String, ModelNode>()
    private val anchorNodesMap = mutableMapOf<String, AnchorNode>()
    private val detectedPlanes = mutableSetOf<Plane>()
    private var worldOriginNode: Node? = null
    private var showAnimatedGuide = true
    private var showFeaturePoints = false
    private var handleTaps = true
    private var handlePans = false
    private var handleRotation = false
    private var depthRequested = false
    private var pendingPlaneTexturePath: String? = null

    // ── MITRA: floor confirmation + placement pointer ────────────────────────
    // 1. While the floor is being found, detected floor shows as saffron dots
    //    (the app's assets/materials/plane_renderer.filamat replaces SceneView's
    //    faint grid).
    // 2. The floor is CONFIRMED when an upward-facing plane is at least
    //    CONFIRM_MIN_AREA and has been tracked for CONFIRM_MIN_TRACKED_MS. Then
    //    Dart is told once (onPlaneDetected → chime + "Floor found!"), and the
    //    saffron dots vanish.
    // 3. A glowing spotlight (assets/materials/mitra_spotlight.filamat) appears
    //    on the BEST spot of the floor: well inside the floor with room around
    //    it, in view, 0.5–3.5 m away, close to where the phone points. It glides
    //    there as the floor grows. A tap anywhere places the model on it.
    private var floorConfirmed by mutableStateOf(false)
    private var floorConfirmedAt = 0L
    private val planeFirstSeen = HashMap<Plane, Long>()
    private var pointerNode: PlaneNode? = null
    private var pointerMaterial: MaterialInstance? = null
    private var pointerTried = false
    private var pointerTarget: FloatArray? = null
    private var pointerPos: FloatArray? = null
    private var pointerAppear = 0f
    private var pointerShowing = false
    private var lastPointerSearch = 0L
    private var lastPointerFrame = 0L

    // Feature points: one parent node; the points are its children (no per-frame AR update needed).
    private var pointCloudRoot: Node? = null
    private val pointCloudNodes = mutableListOf<PointCloudNode>()
    private var pointCloudModelInstances = mutableListOf<ModelInstance>()
    private var lastPointCloudTimestamp: Long? = null
    private var lastPointCloudFrame: Frame? = null

    // ── MITRA: textbook-page image anchoring (ARCore Augmented Images) ──────
    // setImageTarget registers ONE page image; when ARCore fully tracks it we
    // anchor at the page centre (anchor name IMAGE_TARGET_ANCHOR, which Dart
    // then uses with addNode(planeAnchor: ...)), and report found/lost so the
    // app can play/pause narration.
    private val IMAGE_TARGET_ANCHOR = "image_target"
    private var imageTargetActive = false
    private var imageTargetAnchored = false
    private var imageTrackingState: String? = null

    private class PointCloudNode(
        modelInstance: ModelInstance,
        var id: Int,
        var confidence: Float,
    ) : ModelNode(modelInstance)

    private val onPermission: (Boolean) -> Unit = { granted ->
        if (!disposed) {
            permissionDecided.complete(granted)
            if (granted) {
                cameraGranted = true
            } else {
                notifyError("Camera permission denied — allow the camera to use AR")
            }
        }
    }

    // ── Method channels ──────────────────────────────────────────────────────
    private val onSessionMethodCall = MethodChannel.MethodCallHandler { call, result ->
        when (call.method) {
            "init" -> handleInit(call, result)
            "showPlanes" -> handleShowPlanes(call, result)
            "dispose" -> { dispose(); result.success(null) }
            "getAnchorPose" -> handleGetAnchorPose(call, result)
            "getCameraPose" -> handleGetCameraPose(result)
            "snapshot" -> handleSnapshot(result)
            "disableCamera" -> handleDisableCamera(result)
            "enableCamera" -> handleEnableCamera(result)
            "setImageTarget" -> handleSetImageTarget(call, result)
            else -> result.notImplemented()
        }
    }

    private val onObjectMethodCall = MethodChannel.MethodCallHandler { call, result ->
        when (call.method) {
            "addNode" -> {
                @Suppress("UNCHECKED_CAST")
                val nodeData = call.arguments as? Map<String, Any>
                if (nodeData != null) handleAddNode(nodeData, result)
                else result.error("INVALID_ARGUMENTS", "Node data is required", null)
            }
            "addNodeToPlaneAnchor" -> handleAddNodeToPlaneAnchor(call, result)
            "addNodeToScreenPosition" -> handleAddNodeToScreenPosition(call, result)
            "removeNode" -> handleRemoveNode(call, result)
            "transformationChanged" -> handleTransformNode(call, result)
            else -> result.notImplemented()
        }
    }

    private val onAnchorMethodCall = MethodChannel.MethodCallHandler { call, result ->
        when (call.method) {
            "addAnchor" -> handleAddAnchor(call, result)
            "removeAnchor" -> handleRemoveAnchor(call.argument<String>("name"), result)
            "initGoogleCloudAnchorMode" -> handleInitGoogleCloudAnchorMode(result)
            "uploadAnchor" -> handleUploadAnchor(call, result)
            "downloadAnchor" -> handleDownloadAnchor(call, result)
            "hostCloudAnchor" -> handleHostCloudAnchor(call, result)
            "resolveCloudAnchor" -> handleResolveCloudAnchor(call, result)
            else -> result.notImplemented()
        }
    }

    init {
        owners.install(composeView)
        // Keep the scene alive while Flutter detaches/re-attaches the platform view; it is
        // torn down only in dispose() (owners → DESTROYED).
        composeView.setViewCompositionStrategy(ViewCompositionStrategy.DisposeOnLifecycleDestroyed(owners))
        composeView.setContent { ArScene() }
        rootLayout.addView(
            composeView,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )

        sessionChannel.setMethodCallHandler(onSessionMethodCall)
        objectChannel.setMethodCallHandler(onObjectMethodCall)
        anchorChannel.setMethodCallHandler(onAnchorMethodCall)

        if (cameraPermission.isGranted(activity)) {
            cameraGranted = true
            permissionDecided.complete(true)
        } else {
            cameraPermission.request(activity, onPermission)
        }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Composition
    // ═════════════════════════════════════════════════════════════════════════

    @Composable
    private fun ArScene() {
        if (!cameraGranted) return // the AR session starts once the camera is allowed

        val engine = rememberEngine()
        val modelLoader = rememberModelLoader(engine)
        val materialLoader = rememberMaterialLoader(engine)
        val cameraNode = rememberARCameraNode(engine)

        DisposableEffect(engine, modelLoader, materialLoader, cameraNode) {
            this@ArView.engine = engine
            this@ArView.modelLoader = modelLoader
            this@ArView.materialLoader = materialLoader
            this@ArView.cameraNode = cameraNode
            if (!engineReady.isCompleted) engineReady.complete(Unit)
            onDispose {
                // The composition (and with it the engine) is going away: forget everything
                // that belongs to it so no handler touches a destroyed Filament object.
                this@ArView.session = null
                this@ArView.lastFrame = null
                this@ArView.engine = null
                this@ArView.modelLoader = null
                this@ArView.materialLoader = null
                this@ArView.cameraNode = null
            }
        }

        ARSceneView(
            modifier = Modifier.fillMaxSize(),
            // TextureView-backed surface: draws correctly inside a Flutter platform view.
            surfaceType = SurfaceType.TextureSurface,
            engine = engine,
            modelLoader = modelLoader,
            materialLoader = materialLoader,
            cameraNode = cameraNode,
            planeFindingMode = planeFindingMode,
            depthMode = depthMode,
            cloudAnchorMode = cloudAnchorMode,
            instantPlacementMode = Config.InstantPlacementMode.DISABLED,
            focusMode = Config.FocusMode.AUTO,
            updateMode = Config.UpdateMode.LATEST_CAMERA_IMAGE,
            // SPEED: ARCore's own default camera config (640×480 image for tracking).
            // SceneView 4 otherwise picks the HIGHEST camera resolution, and ARCore then
            // finds features and planes on a far larger image every frame: slow, patchy
            // floor detection, worst on budget phones. The picture on screen stays sharp —
            // it comes from the separate full-resolution GPU camera texture.
            sessionCameraConfig = null,
            sessionConfiguration = { _, config ->
                config.lightEstimationMode = Config.LightEstimationMode.ENVIRONMENTAL_HDR
            },
            // MITRA: the saffron floor dots show only while the floor is being found.
            planeRenderer = showPlanes && !floorConfirmed,
            // Camera permission is asked by this plugin (see CameraPermission); ARCore install
            // is checked by the app's AR entry screen before this view opens.
            permissionHandler = null,
            lifecycle = owners.lifecycle,
            onSessionCreated = { s -> onSessionCreated(s) },
            onSessionResumed = { s -> session = s },
            onSessionFailed = { e -> onSessionFailed(e) },
            onSessionUpdated = { s, frame -> onFrame(s, frame) },
            onTrackingFailureChanged = { reason ->
                mainScope.launch { sessionChannel.invokeMethod("onTrackingFailure", reason?.name) }
            },
            onGestureListener = rememberOnGestureListener(
                onSingleTapConfirmed = { e, node -> onSingleTap(e, node) },
            ),
        ) {
            AttachTopNodes(topNodes)
        }
    }

    /** Attaches the nodes created by the handlers as top-level scene nodes. */
    @SuppressLint("RestrictedApi")
    @Composable
    private fun ARSceneScope.AttachTopNodes(nodes: List<Node>) {
        nodes.forEach { node ->
            key(node) { NodeLifecycle(node, null) }
        }
    }

    private fun addTopNode(node: Node) {
        if (!topNodes.contains(node)) topNodes.add(node)
    }

    /** Removes a top-level node; NodeLifecycle then detaches it and calls destroy(). */
    private fun removeTopNode(node: Node): Boolean = topNodes.remove(node)

    private fun onSessionCreated(s: Session) {
        session = s
        if (depthRequested) applyDepthMode(s)
        if (!sessionReady.isCompleted) sessionReady.complete(s)
        pendingPlaneTexturePath?.let { path ->
            pendingPlaneTexturePath = null
            applyCustomPlaneTexture(path)
        }
    }

    private fun onSessionFailed(e: Exception) {
        Log.e(TAG, "AR session failed", e)
        notifyError("AR session failed: ${e.message ?: e.javaClass.simpleName}")
        if (!sessionReady.isCompleted) sessionReady.completeExceptionally(e)
    }

    private fun applyDepthMode(s: Session) {
        depthMode = if (s.isDepthModeSupported(Config.DepthMode.AUTOMATIC)) {
            Config.DepthMode.AUTOMATIC
        } else {
            Config.DepthMode.DISABLED
        }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Per-frame work (SceneView calls session.update(); we only read the frame)
    // ═════════════════════════════════════════════════════════════════════════

    private fun onFrame(s: Session, frame: Frame) {
        session = s
        lastFrame = frame
        try {
            val updatedPlanes = frame.getUpdatedTrackables(Plane::class.java)

            if (showAnimatedGuide && updatedPlanes.any { it.trackingState == TrackingState.TRACKING }) {
                rootLayout.findViewWithTag<View>("hand_motion_layout")?.let { rootLayout.removeView(it) }
                showAnimatedGuide = false
            }

            if (showFeaturePoints) updateFeaturePoints(frame)

            updatedPlanes.forEach { plane ->
                if (plane.trackingState == TrackingState.TRACKING) detectedPlanes.add(plane)
            }
            // MITRA: "floor found" is reported once, when the floor is confirmed
            // (not on every small patch, and never for a ceiling).
            val now = SystemClock.elapsedRealtime()
            checkFloorConfirmed(s, now)
            updatePointer(s, frame, now)

            // getAllTrackables (not getUpdatedTrackables): one image is cheap to poll, and
            // "updated" can miss a change between frames.
            if (imageTargetActive) {
                s.getAllTrackables(AugmentedImage::class.java).forEach { onAugmentedImageUpdate(it) }
            }
        } catch (e: SessionPausedException) {
            Log.d(TAG, "Session paused, skipping frame update")
        } catch (e: Exception) {
            Log.e(TAG, "Error during frame update", e)
        }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Waiting for the engine / session (calls can arrive before the camera is ready)
    // ═════════════════════════════════════════════════════════════════════════

    // First wait (without a time limit) for the student to answer the camera prompt — the
    // wait ends if the view is closed, since mainScope is cancelled — then give the engine /
    // session READY_TIMEOUT_MS to start.
    private suspend fun awaitEngine(): Boolean {
        if (engine != null) return true
        if (!permissionDecided.await()) return false
        return withTimeoutOrNull(READY_TIMEOUT_MS) { engineReady.await(); true } == true
    }

    private suspend fun awaitSession(): Session? {
        session?.let { return it }
        if (!permissionDecided.await()) return null
        val created = runCatching { withTimeoutOrNull(READY_TIMEOUT_MS) { sessionReady.await() } }.getOrNull()
        return session ?: created
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Session channel
    // ═════════════════════════════════════════════════════════════════════════

    private fun handleInit(call: MethodCall, result: MethodChannel.Result) {
        try {
            val argShowAnimatedGuide = call.argument<Boolean>("showAnimatedGuide") ?: true
            val argShowFeaturePoints = call.argument<Boolean>("showFeaturePoints") ?: false
            val argPlaneDetectionConfig: Int? = call.argument<Int>("planeDetectionConfig")
            val argShowPlanes = call.argument<Boolean>("showPlanes") ?: true
            val customPlaneTexturePath = call.argument<String>("customPlaneTexturePath")
            val showWorldOrigin = call.argument<Boolean>("showWorldOrigin") ?: false
            handleTaps = call.argument<Boolean>("handleTaps") ?: true
            handlePans = call.argument<Boolean>("handlePans") ?: false
            handleRotation = call.argument<Boolean>("handleRotation") ?: false

            // Session settings are composition parameters: SceneView applies them to the
            // live session (or at creation if the session doesn't exist yet).
            planeFindingMode = when (argPlaneDetectionConfig) {
                1 -> Config.PlaneFindingMode.HORIZONTAL
                2 -> Config.PlaneFindingMode.VERTICAL
                3 -> Config.PlaneFindingMode.HORIZONTAL_AND_VERTICAL
                else -> Config.PlaneFindingMode.DISABLED
            }
            // SPEED: ARCore Depth stays OFF. Nothing here uses it (depth occlusion is off),
            // and computing a depth map every frame slowed tracking and plane finding.
            showPlanes = argShowPlanes

            showFeaturePoints = argShowFeaturePoints
            if (!argShowFeaturePoints) clearFeaturePoints()

            handleShowWorldOrigin(showWorldOrigin)

            if (argShowAnimatedGuide && showAnimatedGuide) {
                if (rootLayout.findViewWithTag<View>("hand_motion_layout") == null) {
                    val handMotionLayout = LayoutInflater.from(viewContext)
                        .inflate(R.layout.sceneform_hand_layout, rootLayout, false)
                        .apply { tag = "hand_motion_layout" }
                    rootLayout.addView(handMotionLayout)
                }
            } else if (!argShowAnimatedGuide) {
                rootLayout.findViewWithTag<View>("hand_motion_layout")?.let { rootLayout.removeView(it) }
            }

            if (customPlaneTexturePath != null) {
                if (session != null) applyCustomPlaneTexture(customPlaneTexturePath)
                else pendingPlaneTexturePath = customPlaneTexturePath
            }
            result.success(null)
        } catch (e: Exception) {
            result.error("AR_VIEW_ERROR", e.message, null)
        }
    }

    /**
     * Custom plane texture. SceneView 4 keeps its plane renderer private; it builds the plane
     * material through our MaterialLoader, whose material list we read to find it ("AR Core
     * Plane Material") and give it the new texture. Planes found afterwards use it. Looked up
     * by type, not field name, so it also works after R8 renames fields.
     */
    private fun applyCustomPlaneTexture(path: String) {
        val loader = materialLoader ?: return
        val engine = engine ?: return
        try {
            val assetKey = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(path)
            val texture = ImageTexture.Builder().bitmap(loader.assets, assetKey).build(engine)
            val planeMaterial = findLoaderMaterials(loader).firstOrNull { it.name == PLANE_MATERIAL_NAME }
            if (planeMaterial != null) {
                planeMaterial.defaultInstance.setTexture(PLANE_TEXTURE_PARAM, texture)
            } else {
                Log.w(TAG, "Plane material not found; keeping the default plane texture")
            }
        } catch (e: Exception) {
            Log.e(TAG, "Custom plane texture could not be applied: ${e.message}", e)
        }
    }

    private fun findLoaderMaterials(loader: MaterialLoader): List<Material> {
        for (field in MaterialLoader::class.java.declaredFields) {
            if (!List::class.java.isAssignableFrom(field.type)) continue
            field.isAccessible = true
            val list = field.get(loader) as? List<*> ?: continue
            val materials = synchronized(list) { list.filterIsInstance<Material>() }
            if (materials.isNotEmpty()) return materials
        }
        return emptyList()
    }

    private fun handleShowPlanes(call: MethodCall, result: MethodChannel.Result) {
        showPlanes = call.argument<Boolean>("showPlanes") ?: false
        result.success(null)
    }

    private fun handleDisableCamera(result: MethodChannel.Result) {
        owners.setPausedByApp(true) // ARSceneView pauses the session and releases the camera
        result.success(null)
    }

    private fun handleEnableCamera(result: MethodChannel.Result) {
        owners.setPausedByApp(false)
        result.success(null)
    }

    private fun handleGetCameraPose(result: MethodChannel.Result) {
        val cameraPose = lastFrame?.camera?.pose
        if (cameraPose != null) result.success(serializePoseMap(cameraPose))
        else result.error("NO_CAMERA_POSE", "Camera pose is not available yet", null)
    }

    private fun handleGetAnchorPose(call: MethodCall, result: MethodChannel.Result) {
        val anchorId = call.argument<String>("anchorId")
        if (anchorId == null) {
            result.error("INVALID_ARGUMENT", "Anchor ID is required", null)
            return
        }
        // Accepts a cloud anchor id or an anchor name given to addAnchor.
        val anchor = session?.allAnchors?.find { it.cloudAnchorId == anchorId }
            ?: anchorNodesMap[anchorId]?.anchor
        if (anchor != null) result.success(serializePoseMap(anchor.pose))
        else result.error("ANCHOR_NOT_FOUND", "Anchor with ID $anchorId not found", null)
    }

    private fun serializePoseMap(pose: Pose): Map<String, Any> = mapOf(
        "position" to mapOf("x" to pose.tx(), "y" to pose.ty(), "z" to pose.tz()),
        "rotation" to mapOf(
            "x" to pose.rotationQuaternion[0],
            "y" to pose.rotationQuaternion[1],
            "z" to pose.rotationQuaternion[2],
            "w" to pose.rotationQuaternion[3],
        ),
    )

    private fun handleSnapshot(result: MethodChannel.Result) {
        mainScope.launch {
            try {
                val textureView = findTextureView(composeView)
                val bitmap = textureView?.bitmap
                if (bitmap == null) {
                    result.error("SNAPSHOT_ERROR", "The AR camera view is not ready yet", null)
                    return@launch
                }
                val bytes = withContext(Dispatchers.Default) {
                    ByteArrayOutputStream().use { out ->
                        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                        out.toByteArray()
                    }.also { bitmap.recycle() }
                }
                result.success(bytes)
            } catch (e: Exception) {
                result.error("SNAPSHOT_ERROR", e.message, null)
            }
        }
    }

    private fun findTextureView(view: View): TextureView? {
        if (view is TextureView) return view
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) findTextureView(view.getChildAt(i))?.let { return it }
        }
        return null
    }

    // setImageTarget { bytes: ByteArray (JPG/PNG of the page), widthMeters: Double? }
    // widthMeters (printed width) lets ARCore lock on faster; null = estimate.
    private fun handleSetImageTarget(call: MethodCall, result: MethodChannel.Result) {
        val bytes = call.argument<ByteArray>("bytes")
        val widthMeters = call.argument<Double>("widthMeters")
        if (bytes == null || bytes.isEmpty()) {
            result.error("NO_IMAGE", "Target image bytes are missing", null)
            return
        }
        mainScope.launch {
            val bitmap = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }
            if (bitmap == null) {
                result.error("BAD_IMAGE", "Target image could not be decoded", null)
                return@launch
            }
            // The session may still be starting when the page image arrives: wait for it.
            val session = awaitSession()
            if (session == null) {
                result.error("NO_SESSION", "The AR camera could not start", null)
                return@launch
            }
            try {
                val db = AugmentedImageDatabase(session)
                if (widthMeters != null && widthMeters > 0) {
                    db.addImage(IMAGE_TARGET_ANCHOR, bitmap, widthMeters.toFloat())
                } else {
                    db.addImage(IMAGE_TARGET_ANCHOR, bitmap)
                }
                session.configure(session.config.apply {
                    augmentedImageDatabase = db
                    focusMode = Config.FocusMode.AUTO
                })
                imageTargetActive = true
                imageTargetAnchored = false
                imageTrackingState = null
                result.success(true)
            } catch (e: ImageInsufficientQualityException) {
                // Too few distinct features (plain/blurry page) — ARCore can't track it.
                result.error("IMAGE_QUALITY", e.message ?: "Image has too few features", null)
            } catch (e: Exception) {
                Log.e(TAG, "setImageTarget failed", e)
                result.error("IMAGE_TARGET_ERROR", e.message, null)
            }
        }
    }

    private fun onAugmentedImageUpdate(image: AugmentedImage) {
        if (image.name != IMAGE_TARGET_ANCHOR) return
        val full = image.trackingState == TrackingState.TRACKING &&
            image.trackingMethod == AugmentedImage.TrackingMethod.FULL_TRACKING

        if (full && !imageTargetAnchored) {
            val engine = engine ?: return
            try {
                val anchor = image.createAnchor(image.centerPose)
                val anchorNode = AnchorNode(engine, anchor)
                addTopNode(anchorNode)
                anchorNodesMap[IMAGE_TARGET_ANCHOR] = anchorNode
                imageTargetAnchored = true
                val info = mapOf(
                    "name" to IMAGE_TARGET_ANCHOR,
                    "extentX" to image.extentX.toDouble(),
                    "extentZ" to image.extentZ.toDouble(),
                )
                mainScope.launch { sessionChannel.invokeMethod("onImageTargetAnchored", info) }
            } catch (e: Exception) {
                Log.e(TAG, "Image anchor failed", e)
            }
        }

        val state = if (full) "found" else "lost"
        if (state != imageTrackingState) {
            imageTrackingState = state
            mainScope.launch { sessionChannel.invokeMethod("onImageTracking", state) }
        }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Taps
    // ═════════════════════════════════════════════════════════════════════════

    private fun onSingleTap(motionEvent: MotionEvent, node: Node?) {
        if (node != null) {
            var anchorName: String? = null
            var currentNode: Node? = node
            while (currentNode != null && anchorName == null) {
                anchorName = anchorNodesMap.entries.firstOrNull { it.value === currentNode }?.key
                currentNode = currentNode.parent
            }
            if (handleTaps) objectChannel.invokeMethod("onNodeTap", listOf(anchorName))
            return
        }
        val frame = lastFrame ?: return
        // MITRA: the spotlight shows where the model goes: a tap anywhere places it there.
        val spot = pointerPos
        if (pointerShowing && spot != null) {
            val cam = frame.camera.pose
            notifyPlaneOrPointTap(listOf(mapOf(
                "type" to 1,
                "distance" to hypot(hypot(spot[0] - cam.tx(), spot[1] - cam.ty()), spot[2] - cam.tz()).toDouble(),
                "position" to mapOf(
                    "x" to spot[0].toDouble(),
                    "y" to spot[1].toDouble(),
                    "z" to spot[2].toDouble(),
                ),
            )))
            return
        }
        try {
            val planeHits = frame.hitTest(motionEvent)
                .filter { hit ->
                    // MITRA: only the floor itself: an upward-facing plane, inside its
                    // detected outline (not its rough extent, not a ceiling).
                    val trackable = hit.trackable
                    trackable is Plane && trackable.trackingState == TrackingState.TRACKING &&
                        trackable.type == Plane.Type.HORIZONTAL_UPWARD_FACING &&
                        trackable.subsumedBy == null &&
                        trackable.isPoseInPolygon(hit.hitPose)
                }.map { hit ->
                    mapOf(
                        "type" to 1,
                        "distance" to hit.distance.toDouble(),
                        "position" to mapOf(
                            "x" to hit.hitPose.tx().toDouble(),
                            "y" to hit.hitPose.ty().toDouble(),
                            "z" to hit.hitPose.tz().toDouble(),
                        ),
                    )
                }
            notifyPlaneOrPointTap(planeHits)
        } catch (e: Exception) {
            Log.w(TAG, "Tap hit test failed: ${e.message}")
        }
    }

    private fun notifyPlaneOrPointTap(hitResults: List<Map<String, Any>>) {
        mainScope.launch {
            try {
                val serializedResults = ArrayList<HashMap<String, Any>>()
                hitResults.forEach { serializedResults.add(serializeHitResult(it)) }
                sessionChannel.invokeMethod("onPlaneOrPointTap", serializedResults)
            } catch (e: Exception) {
                Log.e(TAG, "onPlaneOrPointTap failed", e)
            }
        }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Object channel
    // ═════════════════════════════════════════════════════════════════════════

    /** Where the model file is, in a form SceneView 4's loader understands. */
    private fun resolveModelLocation(nodeData: Map<String, Any>): String? {
        val uri = nodeData["uri"] as? String ?: return null
        val type = (nodeData["type"] as? Number)?.toInt() ?: return null
        return when (type) {
            // GLTF2 model from the Flutter asset folder
            0 -> FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(uri)
            // GLB from the web (http/https, incl. the app's local cache server on 127.0.0.1)
            1 -> uri
            // GLB / GLTF2 in the app's documents folder (path_provider's
            // getApplicationDocumentsDirectory = <dataDir>/app_flutter). SceneView 4 reads a
            // plain path as an APK asset, so local files are passed as file:// URIs.
            2, 3 -> {
                val file = if (uri.startsWith("/")) File(uri)
                else File(viewContext.applicationInfo.dataDir, "app_flutter/$uri")
                Uri.fromFile(file).toString()
            }
            else -> null
        }
    }

    private suspend fun buildModelNode(nodeData: Map<String, Any>): ModelNode? {
        val fileLocation = resolveModelLocation(nodeData) ?: return null
        @Suppress("UNCHECKED_CAST")
        val transformation = nodeData["transformation"] as? List<Double> ?: return null
        if (!awaitEngine()) return null
        val loader = modelLoader ?: return null

        return try {
            val modelInstance = loader.loadModelInstance(fileLocation) ?: return null
            if (disposed || modelLoader == null) return null // view closed while downloading
            object : ModelNode(
                modelInstance = modelInstance,
                scaleToUnits = transformation.first().toFloat(),
            ) {
                override fun onMoveBegin(detector: MoveGestureDetector, e: MotionEvent): Boolean {
                    if (!handlePans) return false
                    val defaultResult = super.onMoveBegin(detector, e)
                    objectChannel.invokeMethod("onPanStart", name)
                    return defaultResult
                }

                override fun onMove(detector: MoveGestureDetector, e: MotionEvent): Boolean {
                    if (!handlePans) return false
                    val defaultResult = super.onMove(detector, e)
                    objectChannel.invokeMethod("onPanChange", name)
                    return defaultResult
                }

                override fun onMoveEnd(detector: MoveGestureDetector, e: MotionEvent) {
                    if (!handlePans) return
                    super.onMoveEnd(detector, e)
                    objectChannel.invokeMethod(
                        "onPanEnd",
                        mapOf("name" to name, "transform" to transform.toFloatArray().toList()),
                    )
                }

                override fun onRotateBegin(detector: RotateGestureDetector, e: MotionEvent): Boolean {
                    if (!handleRotation) return false
                    val defaultResult = super.onRotateBegin(detector, e)
                    objectChannel.invokeMethod("onRotationStart", name)
                    return defaultResult
                }

                override fun onRotate(detector: RotateGestureDetector, e: MotionEvent): Boolean {
                    if (!handleRotation) return false
                    val defaultResult = super.onRotate(detector, e)
                    objectChannel.invokeMethod("onRotationChange", name)
                    return defaultResult
                }

                override fun onRotateEnd(detector: RotateGestureDetector, e: MotionEvent) {
                    if (!handleRotation) return
                    super.onRotateEnd(detector, e)
                    objectChannel.invokeMethod(
                        "onRotationEnd",
                        mapOf("name" to name, "transform" to transform.toFloatArray().toList()),
                    )
                }
            }.apply {
                // Same flags as before: isEditable stays false (as in the SceneView 2 version),
                // so on-model native gestures stay off and the app's own controls move the model.
                isPositionEditable = handlePans
                isRotationEditable = handleRotation
                name = nodeData["name"] as? String
            }
        } catch (e: Exception) {
            Log.e(TAG, "Model could not be loaded: $fileLocation", e)
            null
        }
    }

    private fun registerNode(node: ModelNode) {
        node.name?.let { nodeName ->
            // Re-using a name replaces the old node instead of leaking it.
            nodesMap.remove(nodeName)?.let { old -> if (old !== node) destroyModelNode(old) }
            nodesMap[nodeName] = node
        }
    }

    private fun handleAddNode(nodeData: Map<String, Any>, result: MethodChannel.Result) {
        mainScope.launch {
            try {
                val node = buildModelNode(nodeData)
                if (node != null) {
                    addTopNode(node)
                    registerNode(node)
                    result.success(true)
                } else {
                    result.success(false)
                }
            } catch (e: Exception) {
                Log.e(TAG, "addNode failed", e)
                result.success(false)
            }
        }
    }

    private fun handleAddNodeToPlaneAnchor(call: MethodCall, result: MethodChannel.Result) {
        @Suppress("UNCHECKED_CAST")
        val nodeData = call.arguments as? Map<String, Any>
        @Suppress("UNCHECKED_CAST")
        val dictNode = nodeData?.get("node") as? Map<String, Any>
        @Suppress("UNCHECKED_CAST")
        val dictAnchor = nodeData?.get("anchor") as? Map<String, Any>
        if (dictNode == null || dictAnchor == null) {
            result.success(false)
            return
        }
        val anchorName = dictAnchor["name"] as? String
        mainScope.launch {
            try {
                val anchorNode = anchorNodesMap[anchorName]
                if (anchorNode == null) {
                    result.success(false)
                    return@launch
                }
                val node = buildModelNode(dictNode)
                if (node == null || anchorNodesMap[anchorName] !== anchorNode) {
                    node?.let { destroyModelNode(it) }
                    result.success(false)
                    return@launch
                }
                anchorNode.addChildNode(node)
                addTopNode(anchorNode)
                registerNode(node)
                result.success(true)
            } catch (e: Exception) {
                Log.e(TAG, "addNodeToPlaneAnchor failed", e)
                result.success(false)
            }
        }
    }

    private fun handleAddNodeToScreenPosition(call: MethodCall, result: MethodChannel.Result) {
        @Suppress("UNCHECKED_CAST")
        val nodeData = call.arguments as? Map<String, Any>
        val screenPosition = call.argument<Map<String, Double>>("screenPosition")
        if (nodeData == null || screenPosition == null) {
            result.error("INVALID_ARGUMENT", "Node data or screen position is null", null)
            return
        }
        mainScope.launch {
            try {
                val node = buildModelNode(nodeData)
                val engine = engine
                if (node == null || engine == null) {
                    result.error("ADD_NODE_TO_SCREEN_ERROR", "The model could not be loaded", null)
                    return@launch
                }
                val hitResultNode = HitResultNode(
                    engine = engine,
                    xPx = screenPosition["x"]?.toFloat() ?: 0f,
                    yPx = screenPosition["y"]?.toFloat() ?: 0f,
                ).apply { addChildNode(node) }
                addTopNode(hitResultNode)
                registerNode(node)
                result.success(null)
            } catch (e: Exception) {
                result.error("ADD_NODE_TO_SCREEN_ERROR", e.message, null)
            }
        }
    }

    /**
     * Takes a model node out of the scene. Its Filament asset is freed by the ModelLoader when
     * the AR view closes (freeing it here could race the node's own teardown).
     */
    private fun destroyModelNode(node: ModelNode) {
        if (!removeTopNode(node)) {
            node.parent?.removeChildNode(node)
            node.destroy()
        }
    }

    private fun handleRemoveNode(call: MethodCall, result: MethodChannel.Result) {
        try {
            @Suppress("UNCHECKED_CAST")
            val nodeData = call.arguments as? Map<String, Any>
            val nodeName = nodeData?.get("name") as? String
            if (nodeName == null) {
                result.error("INVALID_ARGUMENT", "Node name is required", null)
                return
            }
            val node = nodesMap.remove(nodeName)
            if (node != null) {
                destroyModelNode(node)
                result.success(nodeName)
            } else {
                result.error("NODE_NOT_FOUND", "Node with name $nodeName not found", null)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error removing node", e)
            result.error("REMOVE_NODE_ERROR", e.message, null)
        }
    }

    private fun handleTransformNode(call: MethodCall, result: MethodChannel.Result) {
        try {
            if (!(handlePans || handleRotation)) {
                result.success(null)
                return
            }
            val name = call.argument<String>("name")
            val transform = call.argument<List<Double>>("transformation")
            if (name == null) {
                result.error("INVALID_ARGUMENT", "Node name is required", null)
                return
            }
            if (transform == null) {
                result.error("INVALID_TRANSFORMATION", "Transformation is required", null)
                return
            }
            if (transform.size != 16) {
                result.error("INVALID_TRANSFORMATION", "Transformation must be a 4x4 matrix (16 values)", null)
                return
            }
            val node = nodesMap[name]
            if (node == null) {
                // The model may still be loading (or was just removed): nothing to move yet.
                result.error("NODE_NOT_FOUND", "Node with name $name not found", null)
                return
            }

            val sx = kotlin.math.sqrt((transform[0] * transform[0] + transform[1] * transform[1] + transform[2] * transform[2]).toFloat())
            val sy = kotlin.math.sqrt((transform[4] * transform[4] + transform[5] * transform[5] + transform[6] * transform[6]).toFloat())
            val sz = kotlin.math.sqrt((transform[8] * transform[8] + transform[9] * transform[9] + transform[10] * transform[10]).toFloat())

            // Extract Y-first Euler angles and convert radians -> degrees for SceneView
            // (MITRA fix, unchanged: SceneView 2 and 4 both build the quaternion with
            // kotlin-math's Quaternion.fromEuler from degrees).
            val rotX = Math.toDegrees(
                kotlin.math.atan2(-transform[9], kotlin.math.sqrt(transform[8] * transform[8] + transform[10] * transform[10]))
            ).toFloat()
            val rotY = Math.toDegrees(kotlin.math.atan2(transform[8], transform[10])).toFloat()
            val rotZ = Math.toDegrees(kotlin.math.atan2(transform[1], transform[5])).toFloat()

            node.transform(
                position = Position(
                    x = transform[12].toFloat(),
                    y = transform[13].toFloat(),
                    z = transform[14].toFloat(),
                ),
                rotation = Rotation(x = rotX, y = rotY, z = rotZ),
                scale = Scale(x = sx, y = sy, z = sz),
            )
            result.success(null)
        } catch (e: Exception) {
            result.error("TRANSFORM_NODE_ERROR", e.message, null)
        }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Anchor channel
    // ═════════════════════════════════════════════════════════════════════════

    private fun handleAddAnchor(call: MethodCall, result: MethodChannel.Result) {
        val anchorType = call.argument<Int>("type")
        val transform = call.argument<ArrayList<Double>>("transformation")
        val name = call.argument<String>("name")
        if (anchorType != 0 || name == null || transform == null) { // 0 = plane anchor
            result.success(false)
            return
        }
        mainScope.launch {
            try {
                val (position, rotation) = deserializeMatrix4(transform)
                val pose = Pose(
                    floatArrayOf(position.x, position.y, position.z),
                    floatArrayOf(rotation.x, rotation.y, rotation.z, 1f),
                )
                val session = awaitSession()
                val engine = engine
                if (session == null || engine == null) {
                    result.success(false)
                    return@launch
                }
                val anchor = session.createAnchor(pose)
                val anchorNode = AnchorNode(engine, anchor)
                // Re-using an anchor name replaces the old anchor.
                anchorNodesMap.remove(name)?.let { old -> removeAnchorNode(old) }
                addTopNode(anchorNode)
                anchorNodesMap[name] = anchorNode
                result.success(true)
            } catch (e: Exception) {
                Log.e(TAG, "Error in handleAddAnchor: ${e.message}", e)
                result.success(false)
            }
        }
    }

    private fun removeAnchorNode(anchorNode: AnchorNode) {
        // Forget any model nodes attached to this anchor; destroy() below frees them.
        val children = anchorNode.childNodes
        nodesMap.entries.removeAll { (_, n) -> n in children }
        runCatching { anchorNode.anchor.detach() }
        if (!removeTopNode(anchorNode)) anchorNode.destroy()
    }

    private fun handleRemoveAnchor(anchorName: String?, result: MethodChannel.Result) {
        try {
            if (anchorName == null) {
                result.error("INVALID_ARGUMENT", "Anchor name is required", null)
                return
            }
            val anchorNode = anchorNodesMap.remove(anchorName)
            if (anchorNode != null) {
                removeAnchorNode(anchorNode)
                if (anchorName == IMAGE_TARGET_ANCHOR) imageTargetAnchored = false
                result.success(null)
            } else {
                result.error("ANCHOR_NOT_FOUND", "Anchor with name $anchorName not found", null)
            }
        } catch (e: Exception) {
            result.error("REMOVE_ANCHOR_ERROR", e.message, null)
        }
    }

    /** Turns on ARCore cloud anchors on the live session and keeps it on. */
    private fun enableCloudAnchors(session: Session) {
        if (session.config.cloudAnchorMode != Config.CloudAnchorMode.ENABLED) {
            session.configure(session.config.apply {
                cloudAnchorMode = Config.CloudAnchorMode.ENABLED
            })
        }
        cloudAnchorMode = Config.CloudAnchorMode.ENABLED
    }

    private fun handleInitGoogleCloudAnchorMode(result: MethodChannel.Result) {
        mainScope.launch {
            try {
                cloudAnchorMode = Config.CloudAnchorMode.ENABLED
                awaitSession()?.let { enableCloudAnchors(it) }
                result.success(null)
            } catch (e: Exception) {
                Log.e(TAG, "Cloud anchor mode could not be enabled", e)
                notifyError("Error initializing cloud anchor mode: ${e.message}")
                result.error("CLOUD_ANCHOR_INIT_ERROR", e.message, null)
            }
        }
    }

    private fun handleUploadAnchor(call: MethodCall, result: MethodChannel.Result) {
        val anchorName = call.argument<String>("name")
        if (anchorName == null) {
            result.error("INVALID_ARGUMENT", "Anchor name is required", null)
            return
        }
        mainScope.launch {
            try {
                val session = awaitSession()
                val engine = engine
                val cameraNode = cameraNode
                if (session == null || engine == null || cameraNode == null) {
                    result.error("SESSION_ERROR", "AR Session is not available", null)
                    return@launch
                }
                enableCloudAnchors(session)
                if (!session.canHostCloudAnchor(cameraNode)) {
                    result.error("HOSTING_ERROR", "Insufficient visual data to host", null)
                    return@launch
                }
                val anchorNode = anchorNodesMap[anchorName]
                if (anchorNode == null) {
                    result.error("ANCHOR_NOT_FOUND", "Anchor not found: $anchorName", null)
                    return@launch
                }
                val cloudAnchorNode = CloudAnchorNode(engine, anchorNode.anchor)
                cloudAnchorNode.host(session) { cloudAnchorId, state ->
                    mainScope.launch {
                        if (state == CloudAnchorState.SUCCESS && cloudAnchorId != null) {
                            anchorChannel.invokeMethod(
                                "onCloudAnchorUploaded",
                                mapOf("name" to anchorName, "cloudanchorid" to cloudAnchorId),
                            )
                            result.success(true)
                        } else {
                            notifyError("Failed to host cloud anchor: $state")
                            result.error("HOSTING_ERROR", "Failed to host cloud anchor: $state", null)
                        }
                    }
                }
                addTopNode(cloudAnchorNode)
            } catch (e: Exception) {
                Log.e(TAG, "uploadAnchor failed", e)
                result.error("UPLOAD_ANCHOR_ERROR", e.message, null)
            }
        }
    }

    private fun handleDownloadAnchor(call: MethodCall, result: MethodChannel.Result) {
        val cloudAnchorId = call.argument<String>("cloudanchorid")
        if (cloudAnchorId == null) {
            notifyError("Cloud Anchor ID is required")
            result.error("INVALID_ARGUMENT", "Cloud Anchor ID is required", null)
            return
        }
        mainScope.launch {
            try {
                val session = awaitSession()
                val engine = engine
                if (session == null || engine == null) {
                    notifyError("AR Session is not available")
                    result.error("SESSION_ERROR", "AR Session is not available", null)
                    return@launch
                }
                enableCloudAnchors(session)
                CloudAnchorNode.resolve(engine, session, cloudAnchorId) { state, node ->
                    mainScope.launch {
                        if (!state.isError && node != null) {
                            addTopNode(node)
                            anchorChannel.invokeMethod(
                                "onAnchorDownloadSuccess",
                                mapOf("type" to 0, "cloudanchorid" to cloudAnchorId),
                                object : MethodChannel.Result {
                                    override fun success(result: Any?) {
                                        anchorNodesMap[result.toString()] = node
                                    }

                                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                        notifyError("Error registering downloaded anchor: $errorMessage")
                                    }

                                    override fun notImplemented() {
                                        notifyError("Error registering downloaded anchor: not implemented")
                                    }
                                },
                            )
                            result.success(true)
                        } else {
                            notifyError("Failed to resolve cloud anchor: $state")
                            result.error("RESOLVE_ERROR", "Failed to resolve cloud anchor: $state", null)
                        }
                    }
                }
            } catch (e: Exception) {
                notifyError("Error downloading anchor: ${e.message}")
                result.error("DOWNLOAD_ANCHOR_ERROR", e.message, null)
            }
        }
    }

    // Host / resolve by id (kept from the original plugin for completeness).
    private fun handleHostCloudAnchor(call: MethodCall, result: MethodChannel.Result) {
        val anchorId = call.argument<String>("anchorId")
        if (anchorId == null) {
            result.error("INVALID_ARGUMENT", "Anchor ID is required", null)
            return
        }
        mainScope.launch {
            try {
                val session = awaitSession()
                val engine = engine
                val cameraNode = cameraNode
                if (session == null || engine == null || cameraNode == null) {
                    result.error("SESSION_ERROR", "AR Session is not available", null)
                    return@launch
                }
                enableCloudAnchors(session)
                if (!session.canHostCloudAnchor(cameraNode)) {
                    result.error("HOSTING_ERROR", "Insufficient visual data to host", null)
                    return@launch
                }
                val anchor = session.allAnchors.find { it.cloudAnchorId == anchorId }
                    ?: anchorNodesMap[anchorId]?.anchor
                if (anchor == null) {
                    result.error("ANCHOR_NOT_FOUND", "Anchor with ID $anchorId not found", null)
                    return@launch
                }
                val cloudAnchorNode = CloudAnchorNode(engine, anchor)
                cloudAnchorNode.host(session) { cloudAnchorId, state ->
                    mainScope.launch {
                        if (state == CloudAnchorState.SUCCESS && cloudAnchorId != null) {
                            result.success(cloudAnchorId)
                        } else {
                            result.error("HOSTING_ERROR", "Failed to host cloud anchor: $state", null)
                        }
                    }
                }
                addTopNode(cloudAnchorNode)
            } catch (e: Exception) {
                result.error("HOST_CLOUD_ANCHOR_ERROR", e.message, null)
            }
        }
    }

    private fun handleResolveCloudAnchor(call: MethodCall, result: MethodChannel.Result) {
        val cloudAnchorId = call.argument<String>("cloudAnchorId")
        if (cloudAnchorId == null) {
            result.error("INVALID_ARGUMENT", "Cloud Anchor ID is required", null)
            return
        }
        mainScope.launch {
            try {
                val session = awaitSession()
                val engine = engine
                if (session == null || engine == null) {
                    result.error("SESSION_ERROR", "AR Session is not available", null)
                    return@launch
                }
                enableCloudAnchors(session)
                CloudAnchorNode.resolve(engine, session, cloudAnchorId) { state, node ->
                    mainScope.launch {
                        if (!state.isError && node != null) {
                            addTopNode(node)
                            result.success(null)
                        } else {
                            result.error("RESOLVE_ERROR", "Failed to resolve cloud anchor: $state", null)
                        }
                    }
                }
            } catch (e: Exception) {
                result.error("RESOLVE_CLOUD_ANCHOR_ERROR", e.message, null)
            }
        }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Feature points and world origin
    // ═════════════════════════════════════════════════════════════════════════

    private fun updateFeaturePoints(frame: Frame) {
        // At most ~10 updates a second (as before).
        if (frame.fps(lastPointCloudFrame) >= 10) return
        val cloud = runCatching { frame.acquirePointCloud() }.getOrNull() ?: return
        try {
            if (cloud.timestamp == lastPointCloudTimestamp) return
            lastPointCloudFrame = frame
            lastPointCloudTimestamp = cloud.timestamp
            clearFeaturePoints(keepRoot = true)
            val root = pointCloudRoot ?: engine?.let { Node(engine = it) }?.also {
                pointCloudRoot = it
                addTopNode(it)
            } ?: return
            val points = cloud.points
            val count = (cloud.ids?.limit() ?: 0).coerceAtMost(MAX_POINTS)
            for (index in 0 until count) {
                val i = index * 4
                val instance = nextPointCloudInstance() ?: break
                val pointNode = PointCloudNode(instance, index, points[i + 3]).apply {
                    position = Position(points[i], points[i + 1], points[i + 2])
                }
                pointCloudNodes += pointNode
                root.addChildNode(pointNode)
            }
        } finally {
            cloud.release()
        }
    }

    private fun nextPointCloudInstance(): ModelInstance? {
        if (pointCloudModelInstances.isEmpty()) {
            val loader = modelLoader ?: return null
            pointCloudModelInstances = runCatching {
                loader.createInstancedModel(assetFileLocation = "models/point_cloud.glb", count = MAX_POINTS)
                    .toMutableList()
            }.getOrElse {
                Log.e(TAG, "Feature point model could not be loaded", it)
                return null
            }
        }
        return pointCloudModelInstances.removeLastOrNull()
    }

    private fun clearFeaturePoints(keepRoot: Boolean = false) {
        val root = pointCloudRoot
        pointCloudNodes.forEach { node ->
            root?.removeChildNode(node)
            node.destroy() // as before: a point's instance is used once, then a fresh one is taken
        }
        pointCloudNodes.clear()
        if (!keepRoot && root != null) {
            pointCloudRoot = null
            removeTopNode(root)
        }
    }

    private fun makeWorldOriginNode(engine: Engine, materialLoader: MaterialLoader): Node {
        val axisSize = 0.1f
        val axisRadius = 0.005f
        val rootNode = Node(engine = engine)
        fun axis(r: Float, g: Float, b: Float) = CylinderNode(
            engine = engine,
            radius = axisRadius,
            height = axisSize,
            materialInstance = materialLoader.createColorInstance(
                color = colorOf(r, g, b, 1f),
                metallic = 0.0f,
                roughness = 0.4f,
            ),
        )
        val xNode = axis(1f, 0f, 0f).apply {
            position = Position(axisSize / 2, 0f, 0f)
            rotation = Rotation(0f, 0f, 90f)
        }
        val yNode = axis(0f, 1f, 0f).apply { position = Position(0f, axisSize / 2, 0f) }
        val zNode = axis(0f, 0f, 1f).apply {
            position = Position(0f, 0f, axisSize / 2)
            rotation = Rotation(90f, 0f, 0f)
        }
        rootNode.addChildNode(xNode)
        rootNode.addChildNode(yNode)
        rootNode.addChildNode(zNode)
        return rootNode
    }

    private fun handleShowWorldOrigin(show: Boolean) {
        if (show) {
            if (worldOriginNode != null) return
            mainScope.launch {
                if (!awaitEngine()) return@launch
                val engine = engine ?: return@launch
                val materialLoader = materialLoader ?: return@launch
                if (worldOriginNode == null) {
                    worldOriginNode = makeWorldOriginNode(engine, materialLoader).also { addTopNode(it) }
                }
            }
        } else {
            worldOriginNode?.let { removeTopNode(it) }
            worldOriginNode = null
        }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // MITRA: floor confirmation and the placement spotlight
    // ═════════════════════════════════════════════════════════════════════════

    private fun isFloorCandidate(p: Plane) =
        p.type == Plane.Type.HORIZONTAL_UPWARD_FACING &&
            p.trackingState == TrackingState.TRACKING &&
            p.subsumedBy == null

    /** Area of the plane's detected outline, m². */
    private fun polygonArea(p: Plane): Float {
        val poly = p.polygon
        val n = poly.limit() / 2
        if (n < 3) return 0f
        var a = 0f
        for (i in 0 until n) {
            val j = (i + 1) % n
            a += poly.get(2 * i) * poly.get(2 * j + 1) - poly.get(2 * j) * poly.get(2 * i + 1)
        }
        return abs(a) * 0.5f
    }

    private fun checkFloorConfirmed(s: Session, now: Long) {
        if (floorConfirmed || !showPlanes) return
        val floors = s.getAllTrackables(Plane::class.java).filter { isFloorCandidate(it) }
        floors.forEach { planeFirstSeen.getOrPut(it) { now } }
        val confirmed = floors.any {
            polygonArea(it) >= CONFIRM_MIN_AREA &&
                now - (planeFirstSeen[it] ?: now) >= CONFIRM_MIN_TRACKED_MS
        }
        if (!confirmed) return
        floorConfirmed = true
        floorConfirmedAt = now
        planeFirstSeen.clear()
        val count = floors.size
        mainScope.launch { sessionChannel.invokeMethod("onPlaneDetected", count) }
    }

    private fun ensurePointerNode() {
        if (pointerNode != null || pointerTried) return
        val engine = engine ?: return
        val loader = materialLoader ?: return
        pointerTried = true // one try: never rebuild every frame after a failure
        try {
            val material = loader.createMaterial(POINTER_MATERIAL)
            val instance = loader.createInstance(material).apply { setParameter("appear", 0f) }
            val node = PlaneNode(
                engine = engine,
                size = Size(POINTER_SIZE, 0f, POINTER_SIZE), // flat on the floor (XZ)
                materialInstance = instance,
            ).apply {
                isVisible = false
                isTouchable = false // a tap on it is a tap on the floor
                isHittable = false
            }
            pointerMaterial = instance
            pointerNode = node
            addTopNode(node)
        } catch (e: Exception) {
            Log.e(TAG, "Placement spotlight could not be created: ${e.message}", e)
        }
    }

    private fun hidePointer() {
        pointerNode?.isVisible = false
        pointerShowing = false
        pointerAppear = 0f
        pointerTarget = null
        pointerPos = null
    }

    private fun updatePointer(s: Session, frame: Frame, now: Long) {
        val wanted = floorConfirmed && showPlanes &&
            frame.camera.trackingState == TrackingState.TRACKING &&
            now - floorConfirmedAt >= POINTER_DELAY_MS
        if (!wanted) {
            if (pointerShowing || pointerPos != null) hidePointer()
            return
        }
        ensurePointerNode()
        val node = pointerNode ?: return
        val dt = if (lastPointerFrame == 0L) 0.016f
            else ((now - lastPointerFrame).coerceIn(1L, 100L)) / 1000f
        lastPointerFrame = now

        // Look for the best spot a few times a second; stay put unless a spot
        // is clearly better (no jitter between near-equal spots).
        if (pointerTarget == null || now - lastPointerSearch >= POINTER_SEARCH_MS) {
            lastPointerSearch = now
            val floors = s.getAllTrackables(Plane::class.java).filter { isFloorCandidate(it) }
            val ctx = SpotContext.of(frame, composeView.width, composeView.height, floors)
            val best = bestFloorSpot(ctx)
            val current = pointerTarget
            if (best != null) {
                val keep = current != null &&
                    (scoreSpot(current, ctx) ?: -1e9f) >= best.second - POINTER_SWITCH_MARGIN
                if (!keep) pointerTarget = best.first
            } else if (current != null && scoreSpot(current, ctx) == null) {
                pointerTarget = null
            }
        }
        val target = pointerTarget
        if (target == null) {
            node.isVisible = false
            pointerShowing = false
            return
        }
        // Glide to the target (snap the first time).
        val pos = pointerPos ?: target.copyOf()
        val k = min(1f, dt * 8f)
        for (i in 0..2) pos[i] += (target[i] - pos[i]) * k
        pointerPos = pos
        node.worldPosition = Position(pos[0], pos[1] + 0.004f, pos[2]) // just above the floor
        pointerAppear = min(1f, pointerAppear + dt / 0.35f)
        pointerMaterial?.setParameter("appear", pointerAppear)
        node.isVisible = true
        if (!pointerShowing) {
            pointerShowing = true
            mainScope.launch { sessionChannel.invokeMethod("onPlacementPointer", true) }
        }
    }

    /** One floor plane, read once per search (ARCore copies the outline on each read). */
    private class FloorShape(plane: Plane) {
        val pose: Pose = plane.centerPose
        val inverse: Pose = pose.inverse()
        val outline: FloatArray = plane.polygon.let { b ->
            FloatArray(b.limit()).also { arr -> for (i in arr.indices) arr[i] = b.get(i) }
        }
    }

    /** What the spot scoring needs from this frame. */
    private class SpotContext(
        val floors: List<FloorShape>,
        val viewProj: FloatArray,
        val cam: FloatArray,
        val look: FloatArray?, // where the screen centre meets the floor
    ) {
        companion object {
            fun of(frame: Frame, w: Int, h: Int, planes: List<Plane>): SpotContext {
                val view = FloatArray(16)
                val proj = FloatArray(16)
                val vp = FloatArray(16)
                frame.camera.getViewMatrix(view, 0)
                frame.camera.getProjectionMatrix(proj, 0, 0.05f, 100f)
                Matrix.multiplyMM(vp, 0, proj, 0, view, 0)
                val cp = frame.camera.pose
                var look: FloatArray? = null
                if (w > 0 && h > 0) {
                    try {
                        look = frame.hitTest(w / 2f, h / 2f).firstOrNull { hit ->
                            val t = hit.trackable
                            t is Plane && planes.contains(t) && t.isPoseInPolygon(hit.hitPose)
                        }?.hitPose?.let { floatArrayOf(it.tx(), it.ty(), it.tz()) }
                    } catch (e: Exception) {
                        look = null
                    }
                }
                return SpotContext(planes.map { FloorShape(it) }, vp,
                    floatArrayOf(cp.tx(), cp.ty(), cp.tz()), look)
            }
        }
    }

    /**
     * Score of a spot on the floor (higher = better), or null when it is not on
     * the floor or not usable (off screen, too near, too far).
     */
    private fun scoreSpot(p: FloatArray, ctx: SpotContext): Float? {
        var clearance = -1f
        for (f in ctx.floors) {
            val local = f.inverse.transformPoint(p)
            if (abs(local[1]) > 0.05f) continue
            val c = edgeClearance(f.outline, local[0], local[2])
            if (c > clearance) clearance = c
        }
        if (clearance < POINTER_MIN_CLEARANCE) return null
        // On screen (with a margin), in front of the camera.
        val clip = FloatArray(4)
        Matrix.multiplyMV(clip, 0, ctx.viewProj, 0, floatArrayOf(p[0], p[1], p[2], 1f), 0)
        if (clip[3] <= 0f) return null
        val nx = clip[0] / clip[3]
        val ny = clip[1] / clip[3]
        if (abs(nx) > 0.8f || ny < -0.85f || ny > 0.6f) return null
        val dist = hypot(hypot(p[0] - ctx.cam[0], p[1] - ctx.cam[1]), p[2] - ctx.cam[2])
        if (dist < 0.5f || dist > 3.5f) return null
        // Room around the spot matters most (up to 0.6 m), then closeness to
        // where the phone points, then a comfortable distance (~1.2 m).
        val look = ctx.look
        val aim = if (look != null) hypot(p[0] - look[0], p[2] - look[2]) * 0.5f
            else hypot(nx, ny) * 0.3f
        return min(clearance, 0.6f) - aim - abs(dist - 1.2f) * 0.1f
    }

    /** Distance from (x, z) to an outline (x, z pairs), in metres; negative outside. */
    private fun edgeClearance(poly: FloatArray, x: Float, z: Float): Float {
        val n = poly.size / 2
        if (n < 3) return -1f
        var inside = false
        var d = Float.MAX_VALUE
        for (i in 0 until n) {
            val j = (i + 1) % n
            val ax = poly[2 * i]; val az = poly[2 * i + 1]
            val bx = poly[2 * j]; val bz = poly[2 * j + 1]
            val ex = bx - ax; val ez = bz - az
            val len2 = ex * ex + ez * ez
            val t = if (len2 > 0f) (((x - ax) * ex + (z - az) * ez) / len2).coerceIn(0f, 1f) else 0f
            d = min(d, hypot(x - (ax + ex * t), z - (az + ez * t)))
            if ((az > z) != (bz > z) && x < ax + (z - az) * ex / ez) inside = !inside
        }
        return if (inside) d else -d
    }

    /** The best spot on the floor and its score, or null. */
    private fun bestFloorSpot(ctx: SpotContext): Pair<FloatArray, Float>? {
        var best: FloatArray? = null
        var bestScore = -1e9f
        for (f in ctx.floors) {
            val poly = f.outline
            val n = poly.size / 2
            if (n < 3) continue
            var minX = Float.MAX_VALUE; var maxX = -Float.MAX_VALUE
            var minZ = Float.MAX_VALUE; var maxZ = -Float.MAX_VALUE
            for (i in 0 until n) {
                minX = min(minX, poly[2 * i]); maxX = max(maxX, poly[2 * i])
                minZ = min(minZ, poly[2 * i + 1]); maxZ = max(maxZ, poly[2 * i + 1])
            }
            // About 14 × 14 samples per plane, never finer than 8 cm.
            val step = max(0.08f, max(maxX - minX, maxZ - minZ) / 14f)
            var x = minX + step / 2
            while (x < maxX) {
                var z = minZ + step / 2
                while (z < maxZ) {
                    if (edgeClearance(poly, x, z) >= POINTER_MIN_CLEARANCE) {
                        val w = f.pose.transformPoint(floatArrayOf(x, 0f, z))
                        val sc = scoreSpot(w, ctx)
                        if (sc != null && sc > bestScore) { bestScore = sc; best = w }
                    }
                    z += step
                }
                x += step
            }
        }
        return best?.let { Pair(it, bestScore) }
    }

    // ═════════════════════════════════════════════════════════════════════════
    // Helpers and teardown
    // ═════════════════════════════════════════════════════════════════════════

    private fun notifyError(error: String) {
        mainScope.launch { sessionChannel.invokeMethod("onError", listOf(error)) }
    }

    override fun getView(): View = rootLayout

    override fun dispose() {
        if (disposed) return
        disposed = true
        Log.i(TAG, "dispose")
        cameraPermission.cancel(onPermission)
        sessionChannel.setMethodCallHandler(null)
        objectChannel.setMethodCallHandler(null)
        anchorChannel.setMethodCallHandler(null)
        mainScope.cancel()
        nodesMap.clear()
        anchorNodesMap.clear()
        pointCloudNodes.clear()
        pointCloudModelInstances.clear()
        // Disposing the composition destroys the scene nodes, the ARCore session and the
        // Filament engine in SceneView's own order; then the owners are released.
        composeView.disposeComposition()
        topNodes.clear()
        rootLayout.removeAllViews()
        owners.destroy()
    }

    private companion object {
        const val READY_TIMEOUT_MS = 20_000L
        const val MAX_POINTS = 1000
        const val PLANE_MATERIAL_NAME = "AR Core Plane Material"
        const val PLANE_TEXTURE_PARAM = "texture"

        // MITRA floor confirmation + placement spotlight
        const val CONFIRM_MIN_AREA = 0.25f        // m² of floor (about 50 × 50 cm)
        const val CONFIRM_MIN_TRACKED_MS = 600L   // seen steadily for this long
        const val POINTER_DELAY_MS = 450L         // spotlight follows the chime
        const val POINTER_SEARCH_MS = 150L        // look for a better spot ~7×/s
        const val POINTER_SWITCH_MARGIN = 0.08f   // only move for a clearly better spot
        const val POINTER_MIN_CLEARANCE = 0.12f   // m from the floor's edge
        const val POINTER_SIZE = 0.5f             // m: the spotlight's square
        const val POINTER_MATERIAL = "materials/mitra_spotlight.filamat"
    }
}
