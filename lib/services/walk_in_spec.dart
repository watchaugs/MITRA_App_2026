// ═══════════════════════════════════════════════════════════════════════════
// WalkInSpec — "this model is life-size, walk inside it".
//
// A walk-in model says so INSIDE its own .glb: the glTF scene's extras carry
//   { "mitra": { "walkIn": true, "eyeHeight": 1.4, "startHeading": 0,
//                "space": [28, 32], "walkable": [[minX, minZ, maxX, maxZ], …] } }
// (glTF metres; origin = where the student starts, at ground level, looking
// down -Z). The dashboard's upload pipeline keeps scene extras in both the 3D
// and the floor-AR versions. The dashboard also sends walk_in on the lesson
// (for the Learn card badge); the details are read here from the model.
//
// Only the start of the file is read (12-byte header + JSON chunk, usually
// a few kB); the download is cancelled as soon as the JSON is in hand.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class WalkInSpec {
  /// Camera height for the 3D viewer's walk mode (metres).
  final double eyeHeight;

  /// Degrees; 0 = looking down -Z from the start point.
  final double startHeading;

  /// Open ground needed for floor AR (width, length in metres), if given.
  final List<double> space;

  /// Safe walking areas [minX, minZ, maxX, maxZ] (glTF metres), if given.
  final List<List<double>> walkable;

  const WalkInSpec({
    this.eyeHeight = 1.4,
    this.startHeading = 0,
    this.space = const [],
    this.walkable = const [],
  });

  /// For the viewer's JavaScript (window.MITRA_WALK).
  Map<String, Object> toJson() => {
        'eyeHeight': eyeHeight,
        'startHeading': startHeading,
        'walkable': walkable,
      };

  /// "28 × 32 m", or '' when the model doesn't say.
  String get spaceLabel =>
      space.length == 2 ? '${space[0].round()} × ${space[1].round()} m' : '';

  static const int _maxJson = 4 * 1024 * 1024;

  // Same model URL → same answer for the life of the app.
  static final Map<String, WalkInSpec?> _memo = {};

  /// Reads [url] (http/https, a loopback copy, or an absolute file path).
  /// Null when the model is not walk-in, or on any error (never throws).
  static Future<WalkInSpec?> fromGlbUrl(String? url) async {
    final u = url?.trim() ?? '';
    if (u.isEmpty) return null;
    if (_memo.containsKey(u)) return _memo[u];
    WalkInSpec? spec;
    try {
      final head = u.startsWith('/')
          ? await _readFileHead(u)
          : (u.startsWith('http://') || u.startsWith('https://'))
              ? await _readHttpHead(u)
              : null; // bundled assets are never walk-in
      spec = head == null ? null : fromGlbHead(head);
    } catch (_) {
      spec = null;
    }
    _memo[u] = spec;
    return spec;
  }

  /// Parses the GLB header + JSON chunk at the start of [bytes].
  static WalkInSpec? fromGlbHead(Uint8List bytes) {
    final len = _jsonLength(bytes);
    if (len == null || bytes.length < 20 + len) return null;
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes.sublist(20, 20 + len)));
    } catch (_) {
      return null;
    }
    if (json is! Map) return null;
    final scenes = json['scenes'];
    if (scenes is! List || scenes.isEmpty) return null;
    final si = json['scene'] is int ? json['scene'] as int : 0;
    final scene = (si >= 0 && si < scenes.length) ? scenes[si] : scenes.first;
    if (scene is! Map) return null;
    final extras = scene['extras'];
    final m = extras is Map ? extras['mitra'] : null;
    if (m is! Map || m['walkIn'] != true) return null;
    double num0(Object? v, double d) => v is num ? v.toDouble() : d;
    final rects = <List<double>>[];
    final w = m['walkable'];
    if (w is List) {
      for (final r in w) {
        if (r is List && r.length == 4 && r.every((e) => e is num)) {
          rects.add([for (final e in r) (e as num).toDouble()]);
        }
      }
    }
    final sp = m['space'];
    return WalkInSpec(
      eyeHeight: num0(m['eyeHeight'], 1.4).clamp(0.8, 2.0).toDouble(),
      startHeading: num0(m['startHeading'], 0),
      space: (sp is List && sp.length == 2 && sp.every((e) => e is num))
          ? [for (final e in sp) (e as num).toDouble()]
          : const [],
      walkable: rects,
    );
  }

  // Length of the JSON chunk, or null when this isn't a GLB.
  static int? _jsonLength(Uint8List b) {
    if (b.length < 20) return null;
    final d = ByteData.sublistView(b);
    if (d.getUint32(0, Endian.little) != 0x46546C67) return null; // 'glTF'
    if (d.getUint32(16, Endian.little) != 0x4E4F534A) return null; // 'JSON'
    final len = d.getUint32(12, Endian.little);
    return (len <= 0 || len > _maxJson) ? null : len;
  }

  static Future<Uint8List?> _readFileHead(String path) async {
    final f = File(path);
    if (!await f.exists()) return null;
    final raf = await f.open();
    try {
      final head = await raf.read(20);
      final len = _jsonLength(head);
      if (len == null) return null;
      return Uint8List.fromList(head + await raf.read(len));
    } finally {
      await raf.close();
    }
  }

  static Future<Uint8List?> _readHttpHead(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200 && res.statusCode != 206) return null;
      final buf = BytesBuilder(copy: false);
      final done = Completer<Uint8List?>();
      int? need;
      late final StreamSubscription<List<int>> sub;
      sub = res.listen(
        (chunk) {
          buf.add(chunk);
          if (need == null && buf.length >= 20) {
            final len = _jsonLength(buf.toBytes());
            if (len == null) {
              sub.cancel();
              if (!done.isCompleted) done.complete(null);
              return;
            }
            need = 20 + len;
          }
          if (need != null && buf.length >= need!) {
            sub.cancel();
            if (!done.isCompleted) done.complete(buf.toBytes());
          }
        },
        onError: (_) {
          if (!done.isCompleted) done.complete(null);
        },
        onDone: () {
          if (!done.isCompleted) {
            final b = buf.toBytes();
            done.complete(need != null && b.length >= need! ? b : null);
          }
        },
        cancelOnError: true,
      );
      return await done.future.timeout(const Duration(seconds: 15),
          onTimeout: () {
        sub.cancel();
        return null;
      });
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
