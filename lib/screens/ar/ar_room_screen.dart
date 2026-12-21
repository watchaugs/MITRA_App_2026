// ═══════════════════════════════════════════════════════════════════════════
// SCREEN: In-app ground-plane AR (embedded ARCore via ar_flutter_plugin_2).
//
// ARLoopa-style experience: ARCore runs INSIDE the app. Camera opens, planes are
// detected, tapping a plane places the animated 3D model anchored to the real
// floor — walk around it. Narration audio (a SEPARATE file — glTF can't carry
// audio) starts in sync when the model is placed. Tapping the model replays.
//
// Plugin: ar_flutter_plugin_2 (maintained fork, sceneview_android backend).
// Audio:  audioplayers.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:io';
import 'dart:math' as math;
import 'narration_pauser.dart';
import 'narration_source.dart'; // narration saved on the phone → starts at once
import '../../providers/tr_ext.dart';
import '../../providers/translation_provider.dart'; // app language → narration
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:vector_math/vector_math_64.dart' as vm;

import 'package:ar_flutter_plugin_2/ar_flutter_plugin.dart';
import 'package:ar_flutter_plugin_2/managers/ar_session_manager.dart';
import 'package:ar_flutter_plugin_2/managers/ar_object_manager.dart';
import 'package:ar_flutter_plugin_2/managers/ar_anchor_manager.dart';
import 'package:ar_flutter_plugin_2/managers/ar_location_manager.dart';
import 'package:ar_flutter_plugin_2/models/ar_node.dart';
import 'package:ar_flutter_plugin_2/models/ar_anchor.dart';
import 'package:ar_flutter_plugin_2/models/ar_hittest_result.dart';
import 'package:ar_flutter_plugin_2/datatypes/node_types.dart';
import 'package:ar_flutter_plugin_2/datatypes/config_planedetection.dart';
import 'package:ar_flutter_plugin_2/datatypes/hittest_result_types.dart';

import '../../constants/colors.dart';
import '../../services/achievement_engine.dart';
import '../../services/ar_model_cache.dart';
import '../../services/walk_in_spec.dart'; // life-size walk-in models
import 'floor_found_banner.dart'; // loud "Floor found! Tap to place"
import '../../providers/telemetry_provider.dart';
import '../../services/telemetry_service.dart';
import '../../stores/module_progress_store.dart';
import '../../theme/theme_provider.dart'; // getActiveHighlight + sharedPreferencesProvider
import '../../services/language_options_service.dart';
import '../../services/geo_state_service.dart'; // effectiveStateProvider
import '../../services/telemetry_batch_buffer.dart';
import '../auth/state_language_map.dart'; // consentLangForState
import '../../stores/auth_store.dart'; // currentUserProvider
import '../../fun/fun_cards.dart'; // markEngaged (meets the subject hero)

class ArRoomScreen extends ConsumerStatefulWidget {
  final String topicId;
  final String? modelUrl; // https GLB from the catalog/backend (preferred)
  final String? audioUrl; // https narration audio (synced on placement)
  final Map<String, String>? audios; // multi-language narration {lang: url}
  final Map<String, String>? audiosAac; // AAC fallback {lang: url}
  final VoidCallback? onNativeLoadFailed;
  // Set when the topic has a life-size walk-in lesson → "Walk inside".
  final VoidCallback? onWalkIn;

  const ArRoomScreen({
    super.key,
    required this.topicId,
    this.modelUrl,
    this.audioUrl,
    this.audios,
    this.audiosAac,
    this.onNativeLoadFailed,
    this.onWalkIn,
  });

  static const String _bundledAsset = 'assets/ar/models/mitra_demo_spin.glb';

  @override
  ConsumerState<ArRoomScreen> createState() => _ArRoomScreenState();
}

class _ArRoomScreenState extends ConsumerState<ArRoomScreen> {
  late ARSessionManager _sessionManager;
  late ARObjectManager _objectManager;
  late ARAnchorManager _anchorManager;

  final AudioPlayer _audio = AudioPlayer();
  // Pauses narration while the app is in the background.
  late final NarrationPauser _pauser;
  // Set when the screen is closing: a narration still buffering must not
  // start after the student has left (same guard as the 3D viewer).
  bool _closing = false;
  Future<void>? _narration;
  // Newest narration start wins (a language switch while one is loading).
  int _narrGen = 0;
  bool _langToastShown = false;
  final List<ARNode> _nodes = [];
  ARNode? _placedNode; // the current model, for resize buttons
  double _modelScale = 0.3; // current uniform scale (matches placement)
  double _modelY = 0.0; // vertical offset above the floor (metres)
  double _modelZ = 0.0; // depth offset: + = farther, − = nearer (metres)
  double _rotY = 0.0; // rotation about the vertical (Y) axis, in radians
  Timer? _spinTimer; // drives smooth hold-to-spin
  vm.Vector3 _basePosition = vm.Vector3.zero(); // upright world placement point
  // Set when the model says it is life-size (walk-in): placed at 100% with the
  // student at its start point, facing into it. Null for ordinary models.
  WalkInSpec? _walkIn;

  // Rotation tuning.
  static const double _pi = 3.141592653589793;
  static const double _twoPi = 6.283185307179586;
  static const double _tapStep = 0.5235987755982988; // 30° per single tap
  // Hold: a full 360° in ~3.5s. Tick every 50ms → 20 ticks/sec → 70 ticks for
  // 2π → step = 2π / 70.
  static const double _holdStep = _twoPi / 70;

  final List<ARAnchor> _anchors = [];
  bool _placed = false;
  bool _arReady = false; // set once ARView hands us the managers
  String _hint = 'Move your phone slowly to find the floor…';
  // The floor has been found: the loud "Tap to place" banner replaces the hint.
  bool _floorFound = false;
  // A tap just missed the floor: the banner turns red for a moment.
  bool _tapMissed = false;
  // The glowing spotlight shows where the model will go (app builds from
  // 1.0.7): a tap anywhere places it there.
  bool _spotlight = false;
  Timer? _missTimer;

  // Multi-language narration.
  Map<String, String> _audios = const {}; // lang -> url
  Map<String, String> _audiosAac = const {}; // lang -> url AAC fallback
  List<String> _availableLangs = const []; // allowed ∩ uploaded
  String? _activeLang;

  // One-time coach marks: shown on first placement ever, then remembered.
  static const String _coachSeenKey = 'ar_room_coach_seen_v1';
  bool _showCoach = false;

  DateTime? _arStart; // AR view duration telemetry
  TelemetryService? _telemetry; // captured in initState; safe to use in dispose

  @override
  void initState() {
    super.initState();
    _pauser = NarrationPauser(_audio); // watch app background/foreground
    markEngaged(ref, widget.topicId);
    _arStart = DateTime.now();
    _telemetry = ref.read(telemetryServiceProvider);
    _telemetry?.logArStart(
      arId: widget.topicId,
      topicId: widget.topicId,
      moduleTitle: widget.topicId,
      preModuleScore: 0,
    );
    // Track narration progress → unlock the quiz once ≥80% is heard.
    _audio.onPositionChanged.listen((pos) {
      final dur = _audioDuration;
      if (dur == null || dur.inMilliseconds <= 0 || !mounted) return;
      final pct = ((pos.inMilliseconds / dur.inMilliseconds) * 100).round();
      ref
          .read(moduleProgressStoreProvider)
          .recordArProgress(widget.topicId, pct);
    });
    _audio.onDurationChanged.listen((d) => _audioDuration = d);
    // Position updates stop just short of the end (~98-99%), so a full
    // listen never reached 100%. Finishing the track counts as 100%.
    _audio.onPlayerComplete.listen((_) {
      if (!mounted) return;
      ref
          .read(moduleProgressStoreProvider)
          .recordArProgress(widget.topicId, 100);
    });
    _audios = widget.audios ?? const {};
    _audiosAac = widget.audiosAac ?? const {};
    // The app's language at once; its narration is fetched first, the other
    // languages after it, while the student finds a surface.
    _pickStartLanguage();
    NarrationSource.prefetch(_audios, _audiosAac,
        single: widget.audioUrl, first: _activeLang);
    unawaited(_resolveLanguages()); // refines the language menu only
    unawaited(
        _checkWalkIn()); // life-size model? (reads the file's header only)
  }

  // Reads only the start of the model file. Done early so the student is told
  // to find open ground BEFORE placing; re-checked at placement (cached copy).
  Future<void> _checkWalkIn() async {
    final spec = await WalkInSpec.fromGlbUrl(widget.modelUrl);
    if (!mounted || spec == null) return;
    setState(() {
      _walkIn = spec;
      if (!_placed) _hint = _walkInFindHint();
    });
  }

  String _walkInFindHint() {
    final space = _walkIn?.spaceLabel ?? '';
    return ref
        .trNow('ar_walkin_find',
            'Life-size! Stand at one end of open, flat ground ({space}), then tap the ground just ahead of you.')
        .replaceAll(' ({space})', space.isEmpty ? '' : ' ($space)')
        .replaceAll('{space}', space);
  }

  // Turn a walk-in model so its start view points away from the phone: the
  // student stands at the entrance looking in. 0 when the pose is unknown.
  Future<double> _walkInYaw(vm.Vector3 at) async {
    try {
      final cam = await _sessionManager.getCameraPose();
      if (cam == null) return 0.0;
      final c = cam.getTranslation();
      final dx = at.x - c.x, dz = at.z - c.z;
      if (dx * dx + dz * dz < 1e-4) return 0.0;
      // rotateY(a) turns the model's -Z (its start view) to (-sin a, 0, -cos a).
      var a = math.atan2(-dx, -dz) - (_walkIn?.startHeading ?? 0) * _pi / 180;
      a %= _twoPi;
      if (a < 0) a += _twoPi;
      return a;
    } catch (_) {
      return 0.0;
    }
  }

  // Compute which languages this student may choose for THIS model, then start
  // the preferred one. allowed = (region ∪ {hi,en}); available = allowed ∩ uploaded.
  String _studentState() {
    // The state the student's lessons come from: the confirmed location, else
    // the registered state.
    final eff = ref.read(effectiveStateProvider);
    return eff.isNotEmpty
        ? eff
        : (ref.read(currentUserProvider)?.assignedState ?? '');
  }

  // The launch language is picked AT ONCE from the app's language (no network
  // wait); the menu list is refined when the language rules load.
  void _pickStartLanguage() {
    if (_audios.isEmpty) return;
    _activeLang = NarrationSource.startLanguage(_audios.keys,
        appLang: ref.read(translationProvider).langCode,
        stateLang: consentLangForState(_studentState()));
    _availableLangs = _audios.keys.toList();
  }

  // Which languages this student may choose for THIS model:
  // allowed = (region ∪ {hi,en}); available = allowed ∩ uploaded.
  Future<void> _resolveLanguages() async {
    if (_audios.isEmpty) return;
    final svc = ref.read(languageOptionsServiceProvider);
    await svc.ensureLoaded();
    final allowed = svc.allowedFor(_studentState());
    final avail = _audios.keys.where(allowed.contains).toList();
    final list = avail.isNotEmpty ? avail : _audios.keys.toList();
    // The language already chosen stays in the menu.
    final active = _activeLang;
    if (active != null && !list.contains(active)) list.insert(0, active);
    if (!mounted) return;
    setState(() => _availableLangs = list);
  }

  String _langLabel(String code) {
    const m = {
      'hi': 'हिंदी',
      'en': 'English',
      'gu': 'ગુજરાતી',
      'mr': 'मराठी',
      'ta': 'தமிழ்',
      'te': 'తెలుగు',
      'kn': 'ಕನ್ನಡ',
      'ml': 'മലയാളം',
      'bn': 'বাংলা',
      'pa': 'ਪੰਜਾਬੀ',
      'or': 'ଓଡ଼ିଆ',
      'as': 'অসমীয়া',
      'ur': 'اردو',
      'sa': 'संस्कृत',
      'ne': 'नेपाली',
      'kok': 'कोंकणी',
      'mni': 'ꯃꯤꯇꯩ',
      'brx': 'बड़ो',
      'sat': 'ᱥᱟᱱᱛᱟᱲᱤ',
      'doi': 'डोगरी',
      'ks': 'کٲشُر',
      'mai': 'मैथिली',
      'sd': 'سنڌي',
    };
    return m[code] ?? code.toUpperCase();
  }

  void _onPickLanguage(String lang) {
    if (lang == _activeLang) return;
    setState(() => _activeLang = lang);
    _logLanguageChoice(lang, switched: true);
    // Silence the old language now; the new one starts as soon as it's ready.
    _audio.stop().catchError((_) {});
    if (_placed) _startNarration(); // before placement: used when placed
  }

  // "Narration in N languages" — once, when the model is first placed.
  void _showLanguageToast() {
    if (_langToastShown || _availableLangs.length < 2 || !mounted) return;
    _langToastShown = true;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 3),
      backgroundColor: Colors.black.withValues(alpha: 0.82),
      margin: const EdgeInsets.fromLTRB(40, 0, 40, 96),
      content: Row(children: [
        const Icon(Icons.language, color: Colors.white, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            ref.trpNow(
                'ar_narration_languages_toast',
                'Narration in {n} languages — tap 🌐 to switch',
                {'n': '${_availableLangs.length}'}),
            style: const TextStyle(
                color: Colors.white, fontFamily: 'Mukta', fontSize: 13),
          ),
        ),
      ]),
    ));
  }

  void _logLanguageChoice(String lang, {required bool switched}) {
    // Analytics run only after consent (TelemetryService exists only then).
    if (TelemetryService.current == null) return;
    try {
      final uid = ref.read(currentUserProvider)?.id ?? 'anon';
      TelemetryBatchBuffer.instance.buffer(
        collection: 'ar_language',
        studentId: uid,
        data: {
          'topicId': widget.topicId,
          'language': lang,
          'switched': switched,
          'surface': 'room',
          'ts': DateTime.now().toIso8601String(),
        },
      );
    } catch (_) {}
  }

  Widget _languageChip() {
    final accent = ThemeHelper.getActiveHighlight(ref.watch(themeProvider));
    return PopupMenuButton<String>(
      onSelected: _onPickLanguage,
      color: MitraColors.bgCard,
      itemBuilder: (_) => _availableLangs
          .map((l) => PopupMenuItem<String>(
                value: l,
                child: Row(children: [
                  Icon(l == _activeLang ? Icons.check : Icons.circle_outlined,
                      size: 16, color: accent),
                  const SizedBox(width: 8),
                  Text(_langLabel(l),
                      style: const TextStyle(color: Colors.white)),
                ]),
              ))
          .toList(),
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: accent.withValues(alpha: 0.5)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.language, color: accent, size: 18),
          const SizedBox(width: 6),
          Text(_langLabel(_activeLang ?? ''),
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontFamily: 'Baloo2',
                  fontWeight: FontWeight.w700)),
          const Icon(Icons.arrow_drop_down, color: Colors.white70, size: 18),
        ]),
      ),
    );
  }

  Duration? _audioDuration;

  @override
  void dispose() {
    _missTimer?.cancel();
    unawaited(FloorFoundSignal.dispose());
    final secs =
        _arStart == null ? 0 : DateTime.now().difference(_arStart!).inSeconds;
    _telemetry?.logArEnd(
      arId: widget.topicId,
      topicId: widget.topicId,
      moduleTitle: widget.topicId,
      durationSeconds: secs,
      completed: _placed, // reached placement = meaningfully engaged
      isReplay: false,
      preModuleScore: 0,
      postModuleScore: 0,
      renderMode: 'markerless',
    );
    _spinTimer?.cancel();
    if (_arReady) _sessionManager.dispose();
    _pauser.dispose();
    // Stop first, then release only after any buffering play() settles —
    // covers the close button and the phone's back gesture.
    _closing = true;
    final player = _audio;
    player.stop().catchError((_) {});
    (_narration ?? Future<void>.value())
        .catchError((_) {})
        .whenComplete(() => player.stop().catchError((_) {}))
        .whenComplete(() => player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: ARView(
              onARViewCreated: _onARViewCreated,
              // Floors and tables only: models stand on the ground, and ARCore
              // doesn't spend effort on walls (a wall tap can't place a model).
              planeDetectionConfig: PlaneDetectionConfig.horizontal,
            ),
          ),
          // Drag-absorber: swallows one/two-finger DRAG & PINCH so fingers can
          // never tumble or move the model (buttons do that). It does NOT eat
          // taps — tap-to-place (before placement) and tap-to-replay (after)
          // still reach the plugin. Only active once the model is placed.
          if (_placed)
            Positioned.fill(
              // Absorb drag/pinch so fingers can't tumble the model (buttons do
              // that). onScale* is a SUPERSET of onPan* in Flutter — it covers
              // single-finger drag AND two-finger pinch — so we use ONLY scale
              // (having both pan and scale throws "redundant recognizer"). Single
              // taps are not claimed → tap-to-replay still reaches the model.
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onScaleStart: (_) {},
                onScaleUpdate: (_) {},
                onScaleEnd: (_) {},
              ),
            ),
          // ── Top bar: close (left) · language + help + refresh (right) ────
          // Pinned to the TOP of the screen (Positioned at top:0). Without this
          // it sat inside StackFit.expand with no alignment and got centred
          // vertically — the buttons floated in the middle of the edges.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    _roundBtn(Icons.close, () {
                      _closing = true;
                      _audio.stop().catchError((_) {});
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go('/student/learn');
                      }
                    }),
                    // "Walk inside": closes this AR session; Learn opens the
                    // same topic's life-size walk-in lesson.
                    if (widget.onWalkIn != null) ...[
                      const SizedBox(width: 10),
                      Semantics(
                        button: true,
                        label: context.tr(
                            ref, 'ar_walk_inside_btn', 'Walk inside'),
                        child: _roundBtn(Icons.directions_walk, () {
                          _closing = true;
                          _audio.stop().catchError((_) {});
                          widget.onWalkIn?.call();
                        }),
                      ),
                    ],
                    const Spacer(),
                    // Language chip (shows only if ≥2 languages are available).
                    if (_availableLangs.length >= 2) ...[
                      _languageChip(),
                      const SizedBox(width: 10),
                    ],
                    if (_placed) ...[
                      // "?" re-shows the control hints anytime.
                      _roundBtn(Icons.help_outline,
                          () => setState(() => _showCoach = true)),
                      const SizedBox(width: 10),
                      _roundBtn(Icons.refresh, _reset),
                    ],
                  ],
                ),
              ),
            ),
          ),

          // ── Floor found: big pulsing "Tap to place" banner ───────────────
          if (!_placed && _floorFound)
            Positioned(
              left: 20,
              right: 20,
              bottom: 96,
              child: IgnorePointer(
                child: Center(
                  child: FloorFoundBanner(
                    warn: _tapMissed,
                    title: _tapMissed
                        ? context.tr(ref, 'ar_tap_missed_title', 'Not there!')
                        : context.tr(ref, 'ar_floor_found', 'Floor found!'),
                    body: _tapMissed
                        ? context.tr(ref, 'ar_tap_missed_body',
                            'Tap right on the highlighted floor.')
                        : _spotlight
                            ? context.tr(ref, 'ar_tap_to_place_spot',
                                'Tap anywhere to place the model on the glowing spot.')
                            : _walkIn != null
                                ? _walkInFindHint()
                                : context.tr(ref, 'ar_tap_to_place_loud',
                                    'Tap the floor to place the model.'),
                  ),
                ),
              ),
            ),

          // ── Hint pill (only BEFORE placement and before the floor is
          //    found; after placement the toolbar owns the bottom zone) ──────
          if (!_placed && !_floorFound)
            Positioned(
              left: 0,
              right: 0,
              bottom: 28,
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(MitraRadius.pill),
                    ),
                    child: Text(
                      context.trText(ref, _hint),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontFamily: 'Mukta',
                          color: Colors.white,
                          fontSize: 13),
                    ),
                  ),
                ),
              ),
            ),

          // ── Grouped bottom toolbar (after placement) ─────────────────────
          // Three labeled clusters in the thumb zone. Big 48px targets with
          // generous spacing → no accidental taps. Dividers separate groups.
          if (_placed)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(
                          color: Colors.white.withValues(alpha: 0.08)),
                    ),
                    // Two rows of two groups (Rotate · Move / Size · Depth).
                    // Four groups in one row overflowed a 360dp phone and cut
                    // Depth off; two rows fit every phone with full-size
                    // buttons and line the groups up in equal columns.
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            // ROTATE — tap = 30°, hold = smooth spin.
                            Expanded(
                              child: _toolGroup(
                                  context.tr(ref, 'ar_rotate', 'Rotate'), [
                                _spinBig(Icons.rotate_left, -1),
                                _spinBig(Icons.rotate_right, 1),
                              ]),
                            ),
                            _divider(),
                            // MOVE — up / down off the floor.
                            Expanded(
                              child: _toolGroup(
                                  context.tr(ref, 'ar_move', 'Move'), [
                                _bigBtn(Icons.keyboard_arrow_up,
                                    () => _moveY(0.05)),
                                _bigBtn(Icons.keyboard_arrow_down,
                                    () => _moveY(-0.05)),
                              ]),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            // SIZE — live % read-out between the buttons.
                            Expanded(
                              child: _toolGroup(
                                  context.tr(ref, 'ar_size', 'Size'),
                                  [
                                    _bigBtn(
                                        Icons.remove, () => _resizeBy(1 / 1.2)),
                                    _bigBtn(Icons.add, () => _resizeBy(1.2)),
                                  ],
                                  caption: '${(_modelScale * 100).round()}%'),
                            ),
                            _divider(),
                            // DEPTH — nearer / farther.
                            Expanded(
                              child: _toolGroup(
                                  context.tr(ref, 'ar_depth', 'Depth'), [
                                _bigBtn(Icons.remove_circle_outline,
                                    () => _moveZ(-0.1)), // nearer
                                _bigBtn(Icons.add_circle_outline,
                                    () => _moveZ(0.1)), // farther
                              ]),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // ── One-time coach marks ─────────────────────────────────────────
          if (_placed && _showCoach) _coachOverlay(context),
        ],
      ),
    );
  }

  void _onARViewCreated(
    ARSessionManager sessionManager,
    ARObjectManager objectManager,
    ARAnchorManager anchorManager,
    ARLocationManager locationManager,
  ) {
    _sessionManager = sessionManager;
    _objectManager = objectManager;
    _anchorManager = anchorManager;
    _arReady = true;

    _sessionManager.onInitialize(
      // ONE guide only: the blue plane grid. Feature points (the white/yellow
      // dots) are turned OFF so the student doesn't see two confusing kinds of
      // markers. The plane grid alone is the clear "tap here" cue.
      showFeaturePoints: false,
      showAnimatedGuide: true,
      showPlanes: true,
      showWorldOrigin: false,
      handleTaps: true,
      // Both handlePans AND handleRotation MUST be true: ar_flutter_plugin_2's
      // native transformationChanged handler gates POSITION behind handlePans and
      // ROTATION behind handleRotation. With handleRotation:false the rotate
      // buttons were silently dropped. Finger twists/drags are blocked by the
      // GestureDetector overlay, so turning this on doesn't let fingers tumble it.
      handlePans: true,
      handleRotation: true,
    );
    _objectManager.onInitialize();

    _sessionManager.onPlaneOrPointTap = _onPlaneTap;
    // The plugin calls this for every plane it finds; leaving it unset threw
    // "LateInitializationError: Field 'onPlaneDetected'" on each detection.
    // Use it to tell the student the floor is ready.
    _sessionManager.onPlaneDetected = (_) {
      if (!mounted || _placed) return;
      // First floor found: vibrate + chime, once per AR session.
      if (!_floorFound) unawaited(FloorFoundSignal.play());
      setState(() {
        _floorFound = true;
        _hint = _walkIn != null
            ? _walkInFindHint()
            : ref.trNow('ar_tap_floor', 'Tap the floor to place the model.');
      });
    };
    // The spotlight is on the floor: tap anywhere to place the model on it.
    _sessionManager.onPlacementPointer = (showing) {
      if (mounted && !_placed) setState(() => _spotlight = showing);
    };
    // Tapping the placed model replays its animation + narration.
    _objectManager.onNodeTap = (nodes) => _replay();
  }

  Future<void> _onPlaneTap(List<ARHitTestResult> hits) async {
    if (_placed) return;
    if (hits.isEmpty) {
      // Missed the floor: say so instead of doing nothing.
      if (_floorFound && mounted) {
        FloorFoundSignal.miss();
        _missTimer?.cancel();
        setState(() => _tapMissed = true);
        _missTimer = Timer(const Duration(milliseconds: 1600), () {
          if (mounted) setState(() => _tapMissed = false);
        });
      }
      return;
    }
    final hit = hits.firstWhere(
      (h) => h.type == ARHitTestResultType.plane,
      orElse: () => hits.first,
    );

    final anchor = ARPlaneAnchor(transformation: hit.worldTransform);
    final okAnchor = await _anchorManager.addAnchor(anchor);
    if (!mounted) return; // student closed AR mid-placement
    if (okAnchor != true) {
      setState(() => _hint = ref.trNow(
          'ar_could_not_anchor', 'Could not anchor here — try another spot.'));
      return;
    }
    _anchors.add(anchor);

    final isRemote =
        widget.modelUrl != null && widget.modelUrl!.startsWith('http');
    // Remote models: try the on-device cache first. ArModelCache downloads the
    // model ONCE, keeps the newest 5 on disk (FIFO), and serves them from a tiny
    // loopback server — so the plugin still STREAMS a URL (its only reliable
    // load path via webGLB), but a repeat view pays NO network egress. If the
    // cache can't produce a local URL, we fall back to the plain remote URL so
    // AR never breaks because of caching.
    String nodeUri;
    NodeType nodeType;
    if (isRemote) {
      final localUrl =
          await ArModelCache.instance.localUrlFor(widget.modelUrl!);
      nodeUri = (localUrl != null && localUrl.isNotEmpty)
          ? localUrl
          : widget.modelUrl!;
      nodeType = NodeType.webGLB;
    } else {
      nodeUri = await _ensureLocalModel();
      nodeType = NodeType.fileSystemAppFolderGLB;
    }
    // Life-size model? (from the copy on the phone when the early check had no
    // network).
    if (isRemote) _walkIn ??= await WalkInSpec.fromGlbUrl(nodeUri);
    if (!mounted) return;
    // Extract ONLY the world translation from the hit pose so the model stands
    // strictly upright along world Y (gravity). Building on hit.worldTransform
    // would bake in a tilted plane normal → rotateY would tumble it like a wheel
    // on a wall instead of spinning upright like a top.
    _basePosition = hit.worldTransform.getTranslation();
    // Walk-in models are built in real metres: 100%, turned to face away from
    // the student. Everything else starts at 30%.
    _modelScale = _walkIn != null ? 1.0 : 0.3;
    _modelY = 0.0;
    _modelZ = 0.0;
    _rotY = _walkIn != null ? await _walkInYaw(_basePosition) : 0.0;
    if (!mounted) return;

    final node = ARNode(
      type: nodeType,
      uri: nodeUri,
      transformation: vm.Matrix4.identity(),
    );

    final okNode = await _objectManager.addNode(node);
    if (!mounted) return; // student closed AR while the model was loading
    if (okNode == true) {
      _placedNode = node;
      // Push the composed matrix (with 0.3 scale and world position) after
      // addNode so ValueNotifier fires transformationChanged to Android.
      _applyTransform();
      // Model is down — hide ALL placement guides. Keep pans AND rotation ON so
      // button-driven transform updates propagate to the native node.
      _sessionManager.onInitialize(
        showFeaturePoints: false,
        showAnimatedGuide: false,
        showPlanes: false,
        showWorldOrigin: false,
        handleTaps: true,
        handlePans: true,
        handleRotation: true,
      );
      // Award AR-view XP through the single growth engine (also advances the
      // daily streak). Fire-and-forget; topicId identifies the module.
      ref.read(achievementEngineProvider).recordArView(widget.topicId);
      _nodes.add(node);
      _startNarration(); // auto-start audio on placement
      _showLanguageToast();
      setState(() {
        _placed = true;
        _hint = _walkIn != null
            ? ref.trNow('ar_walkin_placed',
                'Life-size! Walk in slowly. Keep looking up from the screen and watch where you step.')
            : ref.trNow('ar_placed_walk_around_it_tap_it',
                'Placed! Walk around it. Tap it to replay · use the buttons to move & rotate.');
      });
      _maybeShowCoach(); // first-ever placement → show control hints once
    } else {
      // Native Filament couldn't load this model (too heavy for the device, or a
      // mis-tiered/Draco GLB slipped through). Rather than a dead end, offer the
      // on-screen 3D viewer, which uses a full WebGL renderer (model_viewer_plus)
      // that handles larger/compressed models far more gracefully than Filament.
      if (mounted) {
        setState(() => _hint = ref.trNow('ar_switching_3d',
            'This model is heavy for live AR — switching to 3D view…'));
        await _anchorManager.removeAnchor(anchor);
        _anchors.remove(anchor);
        if (!mounted) return;
        if (widget.onNativeLoadFailed != null) {
          widget.onNativeLoadFailed!();
        } else {
          setState(() => _hint = ref.trNow('ar_could_not_load_the_model_in',
              'Could not load the model in AR. Try the 3D view from the lesson, or re-upload a lighter model.'));
        }
      }
    }
  }

  // Narration: a SEPARATE audio file (glTF cannot carry audio). Starts when the
  // model is placed, and again when the model is tapped.
  Future<void> _startNarration() => _narration = _startNarrationImpl();

  Future<void> _startNarrationImpl() async {
    final gen = ++_narrGen;
    // Prefer the chosen-language audio; fall back to the single audioUrl.
    final url =
        (_activeLang != null ? _audios[_activeLang] : null) ?? widget.audioUrl;
    if (url == null || url.isEmpty || _closing) return;
    final fallback = _activeLang != null ? _audiosAac[_activeLang] : null;
    // Log the initial language choice once narration actually starts.
    if (_activeLang != null) _logLanguageChoice(_activeLang!, switched: false);
    // Saved copy (instant) → else streamed; AAC first on phones without Opus;
    // a bundled file ('ar/audio/xxx.mp3') plays from the app.
    await NarrationSource.play(_audio,
        url: url,
        fallback: fallback,
        closing: () => _closing || gen != _narrGen);
    // The student left while the audio was still loading.
    if (_closing) {
      try {
        await _audio.stop();
      } catch (_) {}
    }
  }

  void _replay() {
    // Re-trigger narration. (The model's own animation loops via the GLB.)
    _startNarration();
  }

  // ── Upright world-space transform engine ──────────────────────────────────
  // Clean TRS in WORLD coordinates: translate to (_basePosition + user offsets),
  // rotate around the upright world Y axis, scale uniformly. Rebuilding from
  // identity (not the tilted hit pose) makes Y-rotation always spin upright.
  vm.Matrix4 _composeMatrix() {
    var safeRotY = _rotY % _twoPi;
    if (safeRotY < 0) safeRotY += _twoPi;
    // Guard the π (180°) singularity: ar_flutter_plugin_2's native
    // deserializeMatrix4 computes qw = sqrt(1 + r00 + r11 + r22)/2 = 0 at π and
    // divides by 4*qw → NaN (model freezes/vanishes at 180°). Nudge past it.
    if ((safeRotY - _pi).abs() < 0.001) {
      safeRotY += 0.002;
    }
    return vm.Matrix4.identity()
      ..setTranslation(vm.Vector3(
        _basePosition.x,
        _basePosition.y + _modelY,
        _basePosition.z + _modelZ,
      ))
      ..rotateY(safeRotY)
      ..scaleByDouble(_modelScale, _modelScale, _modelScale, 1.0);
  }

  void _applyTransform() {
    final node = _placedNode;
    if (node == null) return;
    node.transform = _composeMatrix();
    if (mounted) setState(() {}); // refresh the % label
  }

  // Resize — clamped so it can't vanish or fill the room.
  void _resizeBy(double factor) {
    if (_placedNode == null) return;
    _modelScale = (_modelScale * factor).clamp(0.05, 2.0);
    _applyTransform();
  }

  // Lift up / down off the floor (Y).
  void _moveY(double deltaMetres) {
    if (_placedNode == null) return;
    _modelY = (_modelY + deltaMetres).clamp(-0.5, 2.0);
    _applyTransform();
  }

  // Move nearer / farther (Z depth).
  void _moveZ(double deltaMetres) {
    if (_placedNode == null) return;
    _modelZ = (_modelZ + deltaMetres).clamp(-1.5, 1.5);
    _applyTransform();
  }

  // Rotate about the vertical (Y) axis by a fixed step (single tap = 30°).
  void _rotateStep(int dir) {
    if (_placedNode == null) return;
    _rotY = (_rotY + dir * _tapStep) % _twoPi;
    if (_rotY < 0) _rotY += _twoPi;
    _applyTransform();
  }

  // Hold-to-spin: nudge _rotY every 50ms → smooth 360° in ~3.5s.
  void _startSpin(int dir) {
    if (_placedNode == null) return;
    _spinTimer?.cancel();
    _spinTimer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      _rotY = (_rotY + dir * _holdStep) % _twoPi;
      if (_rotY < 0) _rotY += _twoPi;
      _applyTransform();
    });
  }

  void _stopSpin() {
    _spinTimer?.cancel();
    _spinTimer = null;
  }

  Future<String> _ensureLocalModel() async {
    const fileName = 'mitra_demo_spin.glb';
    final dir = await getApplicationDocumentsDirectory();
    final out = File('${dir.path}/$fileName');
    // Always rewrite from the bundled asset so a stale/old copy from a previous
    // run can never shadow an updated model (that caused "could not load").
    final bytes = await rootBundle.load(ArRoomScreen._bundledAsset);
    await out.writeAsBytes(bytes.buffer.asUint8List());
    return fileName;
  }

  Future<void> _reset() async {
    _stopSpin();
    await _audio.stop();
    for (final n in _nodes) {
      await _objectManager.removeNode(n);
    }
    for (final a in _anchors) {
      await _anchorManager.removeAnchor(a);
    }
    _nodes.clear();
    _anchors.clear();
    if (!mounted) return;
    _placedNode = null;
    _modelScale = 0.3;
    _modelY = 0.0;
    _modelZ = 0.0;
    _rotY = 0.0;

    // Re-enable plane guides so the student can pick a new floor spot.
    _sessionManager.onInitialize(
      showFeaturePoints: false,
      showAnimatedGuide: true,
      showPlanes: true,
      showWorldOrigin: false,
      handleTaps: true,
      handlePans: true,
      handleRotation: true,
    );

    setState(() {
      _placed = false;
      _hint = _walkIn != null
          ? _walkInFindHint()
          : ref.trNow('ar_tap_floor', 'Tap the floor to place the model.');
    });
  }

  Widget _roundBtn(IconData icon, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.5),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      );

  // ── Bottom-toolbar building blocks ─────────────────────────────────────────
  // A labeled cluster: a small caption on top, then its 48px buttons in a row.
  // An optional middle caption (used by SIZE to show the live %).
  Widget _toolGroup(String label, List<Widget> buttons, {String? caption}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontFamily: 'Mukta',
            color: Colors.white70,
            fontSize: 10,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            buttons[0],
            if (caption != null) ...[
              const SizedBox(width: 4),
              SizedBox(
                width: 34,
                child: Text(
                  caption,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontFamily: 'Mukta', color: Colors.white, fontSize: 11),
                ),
              ),
              const SizedBox(width: 4),
            ] else
              const SizedBox(width: 6),
            buttons[1],
          ],
        ),
      ],
    );
  }

  // A big 48px tappable control for the toolbar (clear target, no overlap).
  Widget _bigBtn(IconData icon, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: 46,
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: Colors.white, size: 24),
        ),
      );

  // Rotate button for the toolbar: tap = 30° step, hold = smooth spin.
  Widget _spinBig(IconData icon, int dir) => GestureDetector(
        onTap: () => _rotateStep(dir),
        onLongPressStart: (_) => _startSpin(dir),
        onLongPressEnd: (_) => _stopSpin(),
        onLongPressCancel: _stopSpin,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: 46,
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: Colors.white, size: 24),
        ),
      );

  Widget _divider() => Container(
        width: 1,
        height: 40,
        color: Colors.white.withValues(alpha: 0.12),
      );

  // Show the coach marks only the first time a model is ever placed.
  Future<void> _maybeShowCoach() async {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      if (prefs.getBool(_coachSeenKey) == true) return;
      if (mounted) setState(() => _showCoach = true);
    } catch (_) {/* prefs unavailable — skip, never block AR */}
  }

  Future<void> _dismissCoach() async {
    try {
      ref.read(sharedPreferencesProvider).setBool(_coachSeenKey, true);
    } catch (_) {}
    if (mounted) setState(() => _showCoach = false);
  }

  // Full-screen dimmed overlay that explains each toolbar group, dismissed with
  // "Got it". Re-openable anytime via the "?" button in the top bar.
  Widget _coachOverlay(BuildContext context) {
    final accent = ThemeHelper.getActiveHighlight(ref.watch(themeProvider));
    Widget tip(IconData icon, String title, String body) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: accent, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: const TextStyle(
                            fontFamily: 'Baloo2',
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 14)),
                    const SizedBox(height: 2),
                    Text(body,
                        style: const TextStyle(
                            fontFamily: 'Mukta',
                            color: Colors.white70,
                            fontSize: 12)),
                  ],
                ),
              ),
            ],
          ),
        );

    return Positioned.fill(
      child: GestureDetector(
        onTap: _dismissCoach, // tap anywhere to dismiss
        child: Container(
          color: Colors.black.withValues(alpha: 0.78),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(24),
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
            decoration: BoxDecoration(
              color: MitraColors.bgCard,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: accent.withValues(alpha: 0.4)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                    context.tr(ref, 'ar_how_to_control_the_model',
                        'How to control the model'),
                    style: TextStyle(
                        fontFamily: 'Baloo2',
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 17)),
                const SizedBox(height: 4),
                Text(
                    context.tr(ref, 'ar_use_the_buttons_at_the_botto',
                        'Use the buttons at the bottom'),
                    style: TextStyle(
                        fontFamily: 'Mukta',
                        color: Colors.white54,
                        fontSize: 12)),
                const SizedBox(height: 10),
                tip(
                    Icons.rotate_right,
                    context.tr(ref, 'ar_rotate', 'Rotate'),
                    context.tr(ref, 'ar_tap_to_turn_30_press_hold',
                        'Tap to turn 30°. Press & hold to spin it around.')),
                tip(
                    Icons.swap_vert,
                    context.tr(ref, 'ar_move', 'Move'),
                    context.tr(ref, 'ar_lift_the_model_up_or_set',
                        'Lift the model up or set it down on the floor.')),
                tip(
                    Icons.photo_size_select_large,
                    context.tr(ref, 'ar_size', 'Size'),
                    context.tr(ref, 'ar_make_it_bigger_or_smaller_the',
                        'Make it bigger or smaller. The % shows current size.')),
                tip(
                    Icons.unfold_more,
                    context.tr(ref, 'ar_depth', 'Depth'),
                    context.tr(ref, 'ar_bring_it_nearer_to_you_or',
                        'Bring it nearer to you or push it farther away.')),
                const SizedBox(height: 8),
                Text(
                    context.tr(ref, 'ar_tip_tap_the_model_to_replay_',
                        'Tip: tap the model to replay the narration.'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontFamily: 'Mukta', color: accent, fontSize: 12)),
                const SizedBox(height: 16),
                GestureDetector(
                  onTap: _dismissCoach,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(context.tr(ref, 'ar_got_it', 'Got it'),
                        style: TextStyle(
                            fontFamily: 'Baloo2',
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 15)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
