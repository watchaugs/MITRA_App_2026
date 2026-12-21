// ═══════════════════════════════════════════════════════════════════════════
// SCREEN: AR entry router — picks the experience by REAL AR capability.
//
//   ARCore available   → ArRoomScreen   (native ground-plane AR, walk around it)
//   ARCore absent       → ArViewerScreen (on-screen 3D + animation, every phone)
//
// Capability is checked via the native `mitra/device` channel's `checkArCore`
// (ArCoreApk.checkAvailability) — the definitive ARCore check, NOT RAM/tier.
// While checking, a brief loader shows. If ARCore needs installing, we ask the
// native side to trigger the install (ArCoreApk.requestInstall), then route to
// native AR.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../constants/colors.dart';
import 'ar_room_screen.dart';
import 'ar_viewer_screen.dart';
import 'ar_marker_screen.dart';
import 'ar_image_anchor_screen.dart';
import 'narration_source.dart'; // narration downloads while AR support is checked
import '../../providers/translation_provider.dart';
import 'package:lottie/lottie.dart';
import '../../packs/pack_lottie.dart'; // a pack can replace the globe
import '../../theme/theme_provider.dart';

import '../../providers/tr_ext.dart';

/// Learn passes this as `extra` when it opens a lesson. A mitra:// link from a
/// web page or another app has no `extra`, so its media links are never
/// loaded; the router sends it to Learn instead (SEC-021).
const kOpenedFromLearn = 'mitra-learn';

/// A lesson closes with this result when the student taps "Walk inside":
/// Learn then opens the same topic's life-size walk-in lesson.
const kWalkInJump = 'mitra-walk-in';

class ArEntryScreen extends ConsumerStatefulWidget {
  final String topicId;
  final String? modelUrl; // Draco _lite.glb (the 3D viewer decodes Draco)
  final String? nativeModelUrl; // non-Draco _native.glb (native Filament AR)
  final String? audioUrl;
  final Map<String, String>? audios; // multi-language narration {lang: url}
  final Map<String, String>? audiosAac; // AAC fallback {lang: url}
  final String? targetsUrl;
  final String? targetImageUrl; // page image → native ARCore Scan page
  final String? videoUrl; // page video (plays on the scanned page)
  final String? videoRegion; // JSON {x,y,w,h} on the page, 0–1 from top-left
  final String? videoSound; // 'video' | 'narration'
  final String? videoView; // first view: '3d' | 'video'
  final String? chromaColor;
  // Life-size walk-in model: open space it needs ('' = not given); null for
  // an ordinary (tabletop) model.
  final String? walkInSpace;
  // Title of the same topic's walk-in lesson → offers "Walk inside".
  final String? walkInTitle;

  const ArEntryScreen({
    super.key,
    required this.topicId,
    this.modelUrl,
    this.nativeModelUrl,
    this.audioUrl,
    this.audios,
    this.audiosAac,
    this.targetsUrl,
    this.targetImageUrl,
    this.videoUrl,
    this.videoRegion,
    this.videoSound,
    this.videoView,
    this.chromaColor,
    this.walkInSpace,
    this.walkInTitle,
  });

  @override
  ConsumerState<ArEntryScreen> createState() => _ArEntryScreenState();
}

enum _ViewMode { ar, viewer, marker }

class _ArEntryScreenState extends ConsumerState<ArEntryScreen> {
  static const _ch = MethodChannel('mitra/device');
  bool _arCapable = false;
  _ViewMode? _chosen; // null until the student picks AR or 3D
  bool _forceWebMarker = false; // native page scan failed → MindAR web scanner
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _prefetchNarration();
    _decide();
  }

  // Start the narration download now, while ARCore is checked and the student
  // picks AR or 3D, so it is on the phone before the model appears.
  void _prefetchNarration() {
    final audios = widget.audios ?? const <String, String>{};
    final aac = widget.audiosAac ?? const <String, String>{};
    final single = widget.audioUrl?.trim();
    if (audios.isEmpty && aac.isEmpty && (single == null || single.isEmpty)) {
      return;
    }
    String? first;
    try {
      first = NarrationSource.startLanguage({...audios.keys, ...aac.keys},
          appLang: ref.read(translationProvider).langCode, stateLang: '');
    } catch (_) {}
    unawaited(
        NarrationSource.prefetch(audios, aac, single: single, first: first));
  }

  Future<void> _decide() async {
    bool capable = false;
    try {
      // Returns one of: 'supported_installed', 'supported_apk_too_old',
      // 'supported_not_installed', 'unsupported', 'unknown', 'error'.
      String status =
          await _ch.invokeMethod('checkArCore') as String? ?? 'unknown';
      // Right after app start Google Play Services for AR often answers
      // "still checking" (reported as 'unknown'); Google's guidance is to ask
      // again shortly. Without this the first AR open fell back to the 3D
      // viewer while later opens worked. Up to ~2 s, then fall back as before.
      for (var i = 0; i < 10 && status == 'unknown' && mounted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        status = await _ch.invokeMethod('checkArCore') as String? ?? 'unknown';
      }
      if (status == 'supported_installed') {
        capable = true;
      } else if (status == 'supported_not_installed' ||
          status == 'supported_apk_too_old') {
        // Ask the native side to install/update Google Play Services for AR.
        // If the user completes it, the next AR open will be fully capable.
        try {
          final bool installed =
              await _ch.invokeMethod('requestArCoreInstall') as bool? ?? false;
          capable = installed;
        } catch (_) {
          capable = false;
        }
      }
    } on PlatformException {
      capable = false;
    } on MissingPluginException {
      capable = false; // channel not wired → safe 3D fallback
    }
    if (mounted) {
      setState(() {
        _arCapable = capable;
        _ready = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(
        backgroundColor: MitraColors.bgDeep,
        body: Center(
          child: CircularProgressIndicator(color: MitraColors.saffron),
        ),
      );
    }

    // Native page scan: ARCore phone + the page image + a model ARCore can load.
    final nativeModel =
        (widget.nativeModelUrl != null && widget.nativeModelUrl!.isNotEmpty)
            ? widget.nativeModelUrl!
            : (widget.modelUrl ?? '');
    final hasModel = (widget.modelUrl ?? '').isNotEmpty;
    // Page video: plays on the scanned page (web scanner only — the native
    // ARCore path has no video yet), so it needs the compiled page target.
    final hasVideo = (widget.videoUrl ?? '').isNotEmpty &&
        (widget.targetsUrl ?? '').isNotEmpty;
    final hasWebMarker =
        (widget.targetsUrl ?? '').isNotEmpty && (hasModel || hasVideo);
    final hasNativeMarker = _arCapable &&
        !hasVideo &&
        (widget.targetImageUrl ?? '').isNotEmpty &&
        nativeModel.isNotEmpty;
    // A textbook-page marker is available for this lesson?
    final hasMarker = hasWebMarker || hasNativeMarker;
    // Video-only lesson: scanning the page is the only way to view it.
    final chosen = (!hasModel && hasVideo) ? _ViewMode.marker : _chosen;
    // The same topic's life-size walk-in (only when Learn can open it).
    final walkInTo =
        (widget.walkInTitle ?? '').trim().isNotEmpty && context.canPop()
            ? widget.walkInTitle!.trim()
            : null;

    // Marker AR chosen → native ARCore image tracking when possible, else the
    // MindAR WebView player (works on any camera phone).
    if (chosen == _ViewMode.marker && hasNativeMarker && !_forceWebMarker) {
      return ArImageAnchorScreen(
        topicId: widget.topicId,
        imageUrl: widget.targetImageUrl!,
        modelUrl: nativeModel,
        audioUrl: widget.audioUrl,
        audios: widget.audios,
        audiosAac: widget.audiosAac,
        onFallback: hasWebMarker
            ? () {
                if (mounted) setState(() => _forceWebMarker = true);
              }
            : null,
      );
    }
    if (chosen == _ViewMode.marker) {
      return ArMarkerScreen(
        topicId: widget.topicId,
        targetsUrl: widget.targetsUrl,
        modelUrl: widget.modelUrl,
        audioUrl: widget.audioUrl,
        audios: widget.audios,
        audiosAac: widget.audiosAac,
        videoUrl: hasVideo ? widget.videoUrl : null,
        videoRegion: widget.videoRegion,
        videoSound: widget.videoSound,
        videoView: widget.videoView,
        chromaColor: widget.chromaColor,
      );
    }

    // Show the chooser when the phone can do room-AR OR the lesson has a marker
    // (so even non-ARCore phones get the chooser if "Scan page" is possible),
    // or when the topic also has a life-size walk-in to offer.
    if ((_arCapable || hasMarker || walkInTo != null) && _chosen == null) {
      return _ViewChooser(
        topicId: widget.topicId,
        arCapable: _arCapable,
        hasMarker: hasMarker,
        hasVideo: hasVideo,
        walkInSpace: widget.walkInSpace,
        walkInTitle: walkInTo,
        onPickAr: () => setState(() => _chosen = _ViewMode.ar),
        onPick3d: () => setState(() => _chosen = _ViewMode.viewer),
        onPickMarker: () => setState(() => _chosen = _ViewMode.marker),
        onPickWalkIn: _walkInside,
      );
    }

    if (_arCapable && _chosen == _ViewMode.ar) {
      return ArRoomScreen(
        topicId: widget.topicId,
        modelUrl:
            (widget.nativeModelUrl != null && widget.nativeModelUrl!.isNotEmpty)
                ? widget.nativeModelUrl
                : widget.modelUrl,
        audioUrl: widget.audioUrl,
        audios: widget.audios,
        audiosAac: widget.audiosAac,
        onWalkIn: walkInTo == null ? null : _walkInside,
        // If native AR can't load the model, drop to the on-screen 3D viewer.
        onNativeLoadFailed: () {
          if (mounted) setState(() => _chosen = _ViewMode.viewer);
        },
      );
    }

    // Non-ARCore phone → on-screen 3D viewer (model_viewer).
    return ArViewerScreen(
      topicId: widget.topicId,
      modelUrl: widget.modelUrl,
      nativeModelUrl: widget.nativeModelUrl, // non-Draco → no black screen
      targetsUrl: widget.targetsUrl,
      audioUrl: widget.audioUrl,
      audios: widget.audios,
      audiosAac: widget.audiosAac,
      videoUrl: widget.videoUrl,
      chromaColor: widget.chromaColor,
      onWalkIn: walkInTo == null ? null : _walkInside,
    );
  }

  // "Walk inside": close this lesson; Learn opens the walk-in (kWalkInJump),
  // so only one AR session / 3D view is ever open.
  void _walkInside() {
    if (mounted && context.canPop()) context.pop(kWalkInJump);
  }
}

// Chooser shown to AR-capable phones — fully theme-linked (bg, accent, cards).
class _ViewChooser extends ConsumerWidget {
  final String topicId;
  final bool arCapable;
  final bool hasMarker;
  final bool hasVideo; // the page scan also plays a video
  // This lesson is life-size: space it needs ('' = not given), else null.
  final String? walkInSpace;
  // Title of the same topic's walk-in lesson, else null.
  final String? walkInTitle;
  final VoidCallback onPickAr;
  final VoidCallback onPick3d;
  final VoidCallback onPickMarker;
  final VoidCallback onPickWalkIn;
  const _ViewChooser({
    required this.topicId,
    required this.arCapable,
    required this.hasMarker,
    this.hasVideo = false,
    this.walkInSpace,
    this.walkInTitle,
    required this.onPickAr,
    required this.onPick3d,
    required this.onPickMarker,
    required this.onPickWalkIn,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(themeProvider);
    final accent = ThemeHelper.getActiveHighlight(theme);
    final textPrimary = ThemeHelper.textPrimary(theme);
    final textSecondary = ThemeHelper.textSecondary(theme);
    final walkIn = walkInSpace != null;

    return Scaffold(
      backgroundColor: MitraColors.bgDeep,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: textPrimary),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 160,
                    child: packLottie(
                      'assets/lotties/Earth globe rotating with Seamless loop animation.lottie',
                      fit: BoxFit.contain,
                      repeat: true,
                      decoder: LottieComposition.decodeZip,
                      errorBuilder: (_, __, ___) => Center(
                          child: CircularProgressIndicator(color: accent)),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    context.tr(ref, 'ar_how_would_you_like_to_view',
                        'How would you like to view this?'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 28),
                  // Room AR only on ARCore-capable phones.
                  if (arCapable) ...[
                    _choiceCard(
                      icon: walkIn ? Icons.directions_walk : Icons.view_in_ar,
                      title: walkIn
                          ? context.tr(ref, 'ar_walk_inside_life_size',
                              'Walk inside (life-size)')
                          : context.tr(ref, 'ar_view_in_your_room_ar',
                              'View in your room (AR)'),
                      // The space it needs, before the camera opens.
                      subtitle: !walkIn
                          ? context.tr(ref, 'ar_place_the_model_on_the_floor',
                              'Place the model on the floor and walk around it.')
                          : walkInSpace!.isEmpty
                              ? context.tr(ref, 'ar_walk_inside_open_space',
                                  'Needs a large open space, like a playground. Then walk through it with your phone.')
                              : context.trp(
                                  ref,
                                  'ar_walk_inside_space',
                                  'Needs open ground about {space}, like a playground. Then walk through it with your phone.',
                                  {'space': walkInSpace!}),
                      onTap: onPickAr,
                      accent: accent,
                      textPrimary: textPrimary,
                      textSecondary: textSecondary,
                    ),
                    const SizedBox(height: 14),
                  ],
                  _choiceCard(
                    icon: Icons.threed_rotation,
                    title: context.tr(
                        ref, 'ar_view_on_screen_3d', 'View on screen (3D)'),
                    subtitle: walkIn
                        ? context.tr(ref, 'ar_walk_on_screen',
                            'Walk through it on your screen with the arrow pad.')
                        : context.tr(ref, 'ar_spin_and_zoom_the_model_right',
                            'Spin and zoom the model right on your screen.'),
                    onTap: onPick3d,
                    accent: accent,
                    textPrimary: textPrimary,
                    textSecondary: textSecondary,
                  ),
                  // Marker AR only when this lesson has a compiled page target.
                  if (hasMarker) ...[
                    const SizedBox(height: 14),
                    _choiceCard(
                      icon: Icons.menu_book,
                      title: context.tr(
                          ref, 'ar_scan_textbook_page', 'Scan textbook page'),
                      subtitle: hasVideo
                          ? context.tr(ref, 'ar_point_camera_page_video',
                              'Point your camera at the page to see the model or a video on it.')
                          : context.tr(ref, 'ar_point_your_camera_at_the_page',
                              'Point your camera at the page to see the model on it.'),
                      onTap: onPickMarker,
                      accent: accent,
                      textPrimary: textPrimary,
                      textSecondary: textSecondary,
                    ),
                  ],
                  // The same topic's life-size walk-in lesson.
                  if (walkInTitle != null) ...[
                    const SizedBox(height: 14),
                    _choiceCard(
                      icon: Icons.directions_walk,
                      title: context.tr(ref, 'ar_walk_inside_life_size',
                          'Walk inside (life-size)'),
                      subtitle: walkInTitle!,
                      onTap: onPickWalkIn,
                      accent: accent,
                      textPrimary: textPrimary,
                      textSecondary: textSecondary,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _choiceCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    required Color accent,
    required Color textPrimary,
    required Color textSecondary,
  }) =>
      GestureDetector(
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(icon, color: accent, size: 34),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                            color: textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(subtitle,
                        style: TextStyle(color: textSecondary, fontSize: 12)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: accent.withValues(alpha: 0.6)),
            ],
          ),
        ),
      );
}
