import 'dart:math' show sqrt;
import 'dart:typed_data';

import 'package:ar_flutter_plugin_2/datatypes/config_planedetection.dart';
import 'package:ar_flutter_plugin_2/models/ar_anchor.dart';
import 'package:ar_flutter_plugin_2/models/ar_hittest_result.dart';
import 'package:ar_flutter_plugin_2/utils/json_converters.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:vector_math/vector_math_64.dart';

// Type definitions to enforce a consistent use of the API
typedef ARHitResultHandler = void Function(List<ARHitTestResult> hits);
typedef ARPlaneResultHandler = void Function(int planeCount);
typedef ErrorHandler = void Function(String error);

/// Manages the session configuration, parameters and events of an [ARView]
class ARSessionManager {
  /// Platform channel used for communication from and to [ARSessionManager]
  late MethodChannel _channel;

  /// Debugging status flag. If true, all platform calls are printed. Defaults to false.
  final bool debug;

  /// Context of the [ARView] widget that this manager is attributed to
  final BuildContext buildContext;

  /// Determines the types of planes ARCore and ARKit should show
  final PlaneDetectionConfig planeDetectionConfig;

  /// Receives hit results from user taps with tracked planes or feature points
  late ARHitResultHandler onPlaneOrPointTap;

  /// Receives total number of Planes when a plane is detected and added to the view
  late ARPlaneResultHandler onPlaneDetected;

  /// Callback that is triggered once error is triggered
  ErrorHandler? onError;

  /// MITRA: called once ARCore has fully tracked the page image registered with
  /// [setImageTarget] and anchored at its centre. [anchorName] is the anchor to
  /// pass to ARObjectManager.addNode(planeAnchor: ...); [extentX]/[extentZ]
  /// are the page size ARCore measured, in metres.
  void Function(String anchorName, double extentX, double extentZ)?
      onImageTargetAnchored;

  /// MITRA: 'found' while the page is fully tracked, 'lost' when it isn't.
  void Function(String state)? onImageTracking;

  /// MITRA: the placement spotlight is on the floor (true). From then on a tap
  /// anywhere places the model on it. Sent by app builds from 1.0.7.
  void Function(bool showing)? onPlacementPointer;

  ARSessionManager(int id, this.buildContext, this.planeDetectionConfig,
      {this.debug = false}) {
    _channel = MethodChannel('arsession_$id');
    _channel.setMethodCallHandler(_platformCallHandler);
    if (debug) {
      print("ARSessionManager initialized");
    }
  }

  /// A pose from Android: the SceneView 4 port sends
  /// {position: {x,y,z}, rotation: {x,y,z,w}}; older builds sent 16 numbers.
  /// (MITRA fix: the map form used to fail the List cast, so these always
  /// returned null.)
  static Matrix4? _poseFrom(dynamic raw) {
    if (raw is List) return const MatrixConverter().fromJson(raw);
    if (raw is Map) {
      final p = raw['position'], r = raw['rotation'];
      if (p is! Map || r is! Map) return null;
      double d(Object? v) => (v as num).toDouble();
      return Matrix4.compose(
        Vector3(d(p['x']), d(p['y']), d(p['z'])),
        Quaternion(d(r['x']), d(r['y']), d(r['z']), d(r['w'])),
        Vector3.all(1.0),
      );
    }
    return null;
  }

  /// Returns the camera pose in Matrix4 format with respect to the world coordinate system of the [ARView]
  Future<Matrix4?> getCameraPose() async {
    try {
      return _poseFrom(
          await _channel.invokeMethod<dynamic>('getCameraPose', {}));
    } catch (e) {
      print('Error caught: ' + e.toString());
      return null;
    }
  }

  /// Returns the given anchor pose in Matrix4 format with respect to the world coordinate system of the [ARView]
  Future<Matrix4?> getPose(ARAnchor anchor) async {
    try {
      if (anchor.name.isEmpty) {
        throw Exception("Anchor can not be resolved. Anchor name is empty.");
      }
      return _poseFrom(await _channel.invokeMethod<dynamic>('getAnchorPose', {
        "anchorId": anchor.name,
      }));
    } catch (e) {
      print('Error caught: ' + e.toString());
      return null;
    }
  }

  /// Returns the distance in meters between @anchor1 and @anchor2.
  Future<double?> getDistanceBetweenAnchors(
      ARAnchor anchor1, ARAnchor anchor2) async {
    var anchor1Pose = await getPose(anchor1);
    var anchor2Pose = await getPose(anchor2);
    var anchor1Translation = anchor1Pose?.getTranslation();
    var anchor2Translation = anchor2Pose?.getTranslation();
    if (anchor1Translation != null && anchor2Translation != null) {
      return getDistanceBetweenVectors(anchor1Translation, anchor2Translation);
    } else {
      return null;
    }
  }

  /// Returns the distance in meters between @anchor and device's camera.
  Future<double?> getDistanceFromAnchor(ARAnchor anchor) async {
    Matrix4? cameraPose = await getCameraPose();
    Matrix4? anchorPose = await getPose(anchor);
    Vector3? cameraTranslation = cameraPose?.getTranslation();
    Vector3? anchorTranslation = anchorPose?.getTranslation();
    if (anchorTranslation != null && cameraTranslation != null) {
      return getDistanceBetweenVectors(anchorTranslation, cameraTranslation);
    } else {
      return null;
    }
  }

  /// Returns the distance in meters between @vector1 and @vector2.
  double getDistanceBetweenVectors(Vector3 vector1, Vector3 vector2) {
    num dx = vector1.x - vector2.x;
    num dy = vector1.y - vector2.y;
    num dz = vector1.z - vector2.z;
    double distance = sqrt(dx * dx + dy * dy + dz * dz);
    return distance;
  }

  //Disable Camera
  void disableCamera() {
    _channel.invokeMethod<void>('disableCamera');
  }

  //Enable Camera
  void enableCamera() {
    _channel.invokeMethod<void>('enableCamera');
  }

  //Show or hide planes
  /// MITRA: register ONE page image (JPG/PNG bytes) for ARCore image tracking.
  /// [widthMeters] = printed width if known (faster lock-on); null = estimate.
  /// Throws PlatformException: NO_SESSION (retry shortly), IMAGE_QUALITY (page
  /// has too few features), BAD_IMAGE / NO_IMAGE / IMAGE_TARGET_ERROR.
  Future<bool> setImageTarget(Uint8List bytes, {double? widthMeters}) async {
    final ok = await _channel.invokeMethod<bool>('setImageTarget', {
      'bytes': bytes,
      'widthMeters': widthMeters,
    });
    return ok == true;
  }

  void showPlanes(bool showPlanes) {
    _channel.invokeMethod<void>('showPlanes', {
      "showPlanes": showPlanes,
    });
  }

  Future<void> _platformCallHandler(MethodCall call) {
    if (debug) {
      print('_platformCallHandler call ${call.method} ${call.arguments}');
    }
    try {
      switch (call.method) {
        case 'onError':
          if (onError != null) {
            onError!(call.arguments[0]);
            print(call.arguments);
          } else {
            ScaffoldMessenger.of(buildContext).showSnackBar(SnackBar(
                content: Text(call.arguments[0]),
                action: SnackBarAction(
                    label: 'HIDE',
                    onPressed: ScaffoldMessenger.of(buildContext)
                        .hideCurrentSnackBar)));
          }
          break;
        case 'onPlaneOrPointTap':
          if (onPlaneOrPointTap != null) {
            final rawHitTestResults = call.arguments as List<dynamic>;
            final serializedHitTestResults = rawHitTestResults
                .map(
                    (hitTestResult) => Map<String, dynamic>.from(hitTestResult))
                .toList();
            final hitTestResults = serializedHitTestResults.map((e) {
              return ARHitTestResult.fromJson(e);
            }).toList();
            onPlaneOrPointTap(hitTestResults);
          }
          break;
        case 'onPlaneDetected':
          if (onPlaneDetected != null) {
            final planeCountResult = call.arguments as int;
            onPlaneDetected(planeCountResult);
          }
          break;
        case 'onImageTargetAnchored':
          final a = Map<String, dynamic>.from(call.arguments as Map);
          onImageTargetAnchored?.call(
            (a['name'] ?? 'image_target').toString(),
            (a['extentX'] as num?)?.toDouble() ?? 0,
            (a['extentZ'] as num?)?.toDouble() ?? 0,
          );
          break;
        case 'onImageTracking':
          onImageTracking?.call(call.arguments.toString());
          break;
        case 'onPlacementPointer':
          onPlacementPointer?.call(call.arguments == true);
          break;
        case 'dispose':
          _channel.invokeMethod<void>("dispose");
          break;
        default:
          if (debug) {
            print('Unimplemented method ${call.method} ');
          }
      }
    } catch (e) {
      print('Error caught: ' + e.toString());
    }
    return Future.value();
  }

  /// Function to initialize the platform-specific AR view. Can be used to initially set or update session settings.
  /// [customPlaneTexturePath] refers to flutter assets from the app that is calling this function, NOT to assets within this plugin. Make sure
  /// the assets are correctly registered in the pubspec.yaml of the parent app (e.g. the ./example app in this plugin's repo)
  onInitialize({
    bool showAnimatedGuide = true,
    bool showFeaturePoints = false,
    bool showPlanes = true,
    String? customPlaneTexturePath,
    bool showWorldOrigin = false,
    bool handleTaps = true,
    bool handlePans = false, // nodes are not draggable by default
    bool handleRotation = false, // nodes can not be rotated by default
  }) {
    _channel.invokeMethod<void>('init', {
      'showAnimatedGuide': showAnimatedGuide,
      'showFeaturePoints': showFeaturePoints,
      'planeDetectionConfig': planeDetectionConfig.index,
      'showPlanes': showPlanes,
      'customPlaneTexturePath': customPlaneTexturePath,
      'showWorldOrigin': showWorldOrigin,
      'handleTaps': handleTaps,
      'handlePans': handlePans,
      'handleRotation': handleRotation,
    });
  }

  /// Dispose the AR view on the platforms to pause the scenes and disconnect the platform handlers.
  /// You should call this before removing the AR view to prevent out of memory erros
  dispose() async {
    try {
      await _channel.invokeMethod<void>("dispose");
    } catch (e) {
      print(e);
    }
  }

  /// Returns a future ImageProvider that contains a screenshot of the current AR Scene
  Future<ImageProvider> snapshot() async {
    final result = await _channel.invokeMethod<Uint8List>('snapshot');
    return MemoryImage(result!);
  }
}
