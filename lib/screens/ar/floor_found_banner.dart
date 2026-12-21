// ═══════════════════════════════════════════════════════════════════════════
// "Floor found! Tap to place" — the loud cue in AR-in-room.
//
// As soon as the floor is confirmed, the AR room shows this big pulsing
// banner with a tapping hand, the phone vibrates and the "magic sparkle"
// chime plays. A tap that misses the floor turns the banner red for a moment.
// The chime is made in memory (a tiny WAV), so no sound file is shipped; it is
// the same sound as MITRA_Chime_5_Magic_Sparkle.wav.
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../../constants/colors.dart';

class FloorFoundBanner extends StatefulWidget {
  final String title; // "Floor found!"
  final String body; // "Tap the floor to place the model"
  final bool warn; // a tap just missed the floor
  const FloorFoundBanner({
    super.key,
    required this.title,
    required this.body,
    this.warn = false,
  });

  @override
  State<FloorFoundBanner> createState() => _FloorFoundBannerState();
}

class _FloorFoundBannerState extends State<FloorFoundBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg = widget.warn ? const Color(0xFFD84315) : MitraColors.saffron;
    // Pops in once, then breathes.
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.6, end: 1.0),
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOutBack,
      builder: (context, pop, child) => Transform.scale(scale: pop, child: child),
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, _) {
          final t = Curves.easeInOut.transform(_pulse.value);
          return Transform.scale(
            scale: 1.0 + 0.05 * t,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 14, 20, 14),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: [
                  BoxShadow(
                    color: bg.withValues(alpha: 0.35 + 0.35 * t),
                    blurRadius: 18 + 16 * t,
                    spreadRadius: 2 + 4 * t,
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _TapHand(t: t),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          style: const TextStyle(
                              fontFamily: 'Baloo2',
                              fontWeight: FontWeight.w800,
                              fontSize: 22,
                              height: 1.1,
                              color: Colors.white),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.body,
                          style: const TextStyle(
                              fontFamily: 'Mukta',
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              height: 1.2,
                              color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

// A finger tapping, with a ripple ring on each tap.
class _TapHand extends StatelessWidget {
  final double t; // 0..1 pulse
  const _TapHand({required this.t});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 56,
      height: 56,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 26 + 30 * t,
            height: 26 + 30 * t,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                  color: Colors.white.withValues(alpha: 1.0 - t), width: 3),
            ),
          ),
          Transform.translate(
            offset: Offset(4, 6 - 6 * t),
            child: const Icon(Icons.touch_app, size: 40, color: Colors.white),
          ),
        ],
      ),
    );
  }
}

/// Vibration + the "magic sparkle" chime: "the floor is ready".
class FloorFoundSignal {
  FloorFoundSignal._();

  static Uint8List? _wav;
  static AudioPlayer? _player;

  static Future<void> play() async {
    HapticFeedback.heavyImpact();
    Future.delayed(
        const Duration(milliseconds: 140), HapticFeedback.heavyImpact);
    try {
      final player = _player ??= AudioPlayer();
      await player.stop();
      await player.play(BytesSource(_wav ??= _chime()), volume: 0.9);
    } catch (_) {/* no sound: the banner and vibration still show it */}
  }

  /// A tap that missed the floor.
  static void miss() => HapticFeedback.mediumImpact();

  static Future<void> dispose() async {
    final p = _player;
    _player = null;
    try {
      await p?.dispose();
    } catch (_) {}
  }

  // "Magic sparkle": six quick rising notes (G6 A6 C7 D7 E7 G7), 50 ms apart,
  // each a soft sine with a little octave, fast decay. 0.8 s, 44.1 kHz,
  // 16-bit mono WAV, peak at 85%, 8 ms fade-out at the end.
  static Uint8List _chime() {
    const rate = 44100;
    const notes = [1568.0, 1760.0, 2093.0, 2349.3, 2637.0, 3136.0];
    final n = (rate * 0.8).toInt();
    final y = Float64List(n);
    for (var i = 0; i < n; i++) {
      final t = i / rate;
      var v = 0.0;
      for (var k = 0; k < notes.length; k++) {
        final u = t - 0.05 * k;
        if (u < 0) continue;
        final env = math.min(1.0, u / 0.006) * math.exp(-u * 9.0);
        final hz = notes[k];
        v += (0.75 + 0.05 * k) *
            env *
            (math.sin(2 * math.pi * hz * u) +
                0.25 * math.sin(2 * math.pi * hz * 2 * u));
      }
      y[i] = v;
    }
    var peak = 0.0;
    for (final v in y) {
      peak = math.max(peak, v.abs());
    }
    final fade = (0.008 * rate).toInt();
    final pcm = Int16List(n);
    for (var i = 0; i < n; i++) {
      var v = y[i] / peak * 0.85;
      if (i >= n - fade) v *= (n - 1 - i) / (fade - 1);
      pcm[i] = (v * 32767).truncate();
    }
    final data = pcm.buffer.asUint8List();
    final b = ByteData(44);
    void str(int o, String t) {
      for (var k = 0; k < 4; k++) {
        b.setUint8(o + k, t.codeUnitAt(k));
      }
    }

    str(0, 'RIFF');
    b.setUint32(4, 36 + data.length, Endian.little);
    str(8, 'WAVE');
    str(12, 'fmt ');
    b.setUint32(16, 16, Endian.little);
    b.setUint16(20, 1, Endian.little); // PCM
    b.setUint16(22, 1, Endian.little); // mono
    b.setUint32(24, rate, Endian.little);
    b.setUint32(28, rate * 2, Endian.little);
    b.setUint16(32, 2, Endian.little);
    b.setUint16(34, 16, Endian.little);
    str(36, 'data');
    b.setUint32(40, data.length, Endian.little);
    return Uint8List.fromList([...b.buffer.asUint8List(), ...data]);
  }
}
