// ═══════════════════════════════════════════════════════════════════════════
// Narration that starts at once.
//
// Playing the narration straight from its web address made the phone's media
// player read the file in many small requests through the MITRA server before
// the first word — 20-25 s on many phones, and again after every language
// change. Now each narration file (a 30 s narration is ~120 KB) is downloaded
// in ONE request, kept in the app's cache, and played from the phone:
//   • prefetch() fetches every language of the lesson in the background as
//     soon as the AR / 3D screen opens, so the first play and a language
//     switch are instant;
//   • play() uses the saved copy (waiting at most a few seconds for it), and
//     only if that fails streams the file as before;
//   • phones older than Android 10 can't play Opus, so they get the AAC copy
//     first instead of failing on Opus and only then trying AAC.
//   • a copy already on the phone plays at once, in either format;
//   • a file the server refuses (4xx) is never streamed — streaming it fails
//     too, slowly — the other format is used instead, and prefetch() fetches
//     that other format when the first one can't be had;
//   • the other languages download two at a time, after the one that plays.
// Downloads follow the home-state rule (TerritoryGate.syncAllowed).
// (Until 14-Dec-2026 the server refused every .opus file with 400, so each
// narration first failed on Opus, then waited for the AAC — 15-20 s.)
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../services/territory_service.dart';
import '../../services/topic_cache.dart'; // narration kept with its topic
import '../../services/http_clients.dart';

class NarrationSource {
  NarrationSource._();

  static final Dio _dio = HttpClients.download; // shared (A4)
  static final Map<String, Future<String?>> _inflight = {};
  // Files the server refused (HTTP 4xx) this session: never streamed.
  static final Set<String> _refused = {};
  static Directory? _dir;
  static bool? _opus;

  /// How long play() waits for a download in progress before streaming
  /// instead. A narration is one small file, so this is only reached when the
  /// network has stalled; streaming the same file is never quicker.
  static const Duration _wait = Duration(seconds: 15);

  /// Ogg-Opus plays on Android 10 (API 29) and newer.
  static Future<bool> opusOk() async {
    final known = _opus;
    if (known != null) return known;
    var ok = true;
    try {
      if (Platform.isAndroid) {
        final info = await DeviceInfoPlugin().androidInfo;
        ok = info.version.sdkInt >= 29;
      }
    } catch (_) {}
    _opus = ok;
    return ok;
  }

  static Future<Directory> _cacheDir() async {
    final d = _dir;
    if (d != null) return d;
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/narration');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    _dir = dir;
    return dir;
  }

  static String _fileName(String url) {
    final path = Uri.tryParse(url)?.path ?? url;
    final dot = path.lastIndexOf('.');
    final ext = dot >= 0 && path.length - dot <= 6 ? path.substring(dot) : '';
    return '${md5.convert(utf8.encode(url))}$ext';
  }

  /// The copy of [url] already on the phone, or null — no download.
  static Future<String?> saved(String url) async {
    if (!url.startsWith('http')) return null;
    try {
      final kept = await TopicCache.instance.pathFor(url);
      if (kept != null) return kept;
      final d = await _cacheDir();
      final f = File('${d.path}/${_fileName(url)}');
      if (f.existsSync() && f.lengthSync() > 0) return f.path;
    } catch (_) {}
    return null;
  }

  /// The saved copy of [url] (downloaded once), or null if it can't be had.
  static Future<String?> local(String url) {
    if (!url.startsWith('http')) return Future.value(null);
    final running = _inflight[url];
    if (running != null) return running;
    final f = _fetch(url);
    _inflight[url] = f;
    unawaited(f.then((p) {
      if (p == null) _inflight.remove(url); // try again next time
    }));
    return f;
  }

  static Future<String?> _fetch(String url) async {
    try {
      final have = await saved(url);
      if (have != null) return have;
      if (_refused.contains(url)) return null;
      if (!TerritoryGate.syncAllowed) return null;
      final d = await _cacheDir();
      final f = File('${d.path}/${_fileName(url)}');
      final part = File('${f.path}.part');
      await _dio.download(url, part.path);
      if (!part.existsSync() || part.lengthSync() == 0) return null;
      await part.rename(f.path);
      return f.path;
    } on DioException catch (e) {
      final code = e.response?.statusCode ?? 0;
      if (code >= 400 && code < 500) _refused.add(url); // e.g. 400 / 404
      debugPrint('🔊 Narration download failed ($code): $url');
      return null;
    } catch (e) {
      debugPrint('🔊 Narration download failed: $e');
      return null;
    }
  }

  /// Start fetching the lesson's narration in every language (background).
  /// [first] (a language code) is fetched on its own first, so the language
  /// that plays at launch isn't slowed by the other languages downloading.
  static Future<void> prefetch(
    Map<String, String> opus,
    Map<String, String> aac, {
    String? single,
    String? first,
  }) async {
    final useOpus = await opusOk();
    // The phone's format first, the other format as its fallback.
    List<String> pair(String lang) {
      final o = opus[lang], a = aac[lang];
      return [
        for (final u in useOpus ? [o, a] : [a, o])
          if (u != null && u.trim().isNotEmpty) u.trim(),
      ];
    }

    // One playable copy of a language: its fallback only if the first fails.
    Future<void> fetchLang(List<String> urls) async {
      for (final u in urls) {
        try {
          if (await local(u) != null) return;
        } catch (_) {}
      }
    }

    final langs = <String>{...opus.keys, ...aac.keys}.toList();
    if (first != null && langs.remove(first)) {
      await fetchLang(pair(first)); // the language that plays at launch
    }
    final jobs = <List<String>>[
      if (single != null && single.startsWith('http')) [single],
      for (final l in langs) pair(l),
    ];
    // The rest in the background, two at a time, so they never crowd out the
    // 3D model on a slow network. A language switched to before its turn is
    // fetched at once by play().
    var next = 0;
    Future<void> worker() async {
      while (next < jobs.length) {
        await fetchLang(jobs[next++]);
      }
    }

    unawaited(Future.wait([worker(), worker()]));
  }

  /// The language narration starts in: the app's language at this moment,
  /// else the state's language, else English, else Hindi, else the first.
  static String? startLanguage(Iterable<String> available,
      {required String appLang, required String stateLang}) {
    final keys = available.toList();
    if (keys.isEmpty) return null;
    for (final l in [appLang, stateLang, 'en', 'hi']) {
      final want = l.toLowerCase();
      for (final k in keys) {
        if (k.toLowerCase() == want) return k; // the lesson's own key
      }
    }
    return keys.first;
  }

  /// Plays [url] (the Opus file) or [fallback] (AAC) on [player]: a copy
  /// already on the phone at once (either format), else the download in
  /// progress, else streams as before — never a file the server refused.
  /// [closing] stops it when the student has left the screen.
  static Future<void> play(
    AudioPlayer player, {
    required String url,
    String? fallback,
    required bool Function() closing,
  }) async {
    final useOpus = await opusOk();
    final String? aac =
        (fallback != null && fallback.isNotEmpty && fallback != url)
            ? fallback
            : null;
    final order = <String>[
      if (!useOpus && aac != null) aac,
      url,
      if (useOpus && aac != null) aac,
    ];
    // A copy already on the phone plays at once, whichever format it is.
    final ready = <String, String>{};
    for (final u in order) {
      final p = await saved(u);
      if (p != null) ready[u] = p;
    }
    final tries = [
      ...order.where(ready.containsKey),
      ...order.where((u) => !ready.containsKey(u)),
    ];
    for (final u in tries) {
      if (closing()) return;
      if (_refused.contains(u)) continue; // the server refuses it: next format
      String? path = ready[u];
      if (path == null) {
        try {
          path = await local(u).timeout(_wait, onTimeout: () => null);
        } catch (_) {
          path = null;
        }
      }
      if (closing()) return;
      if (path == null && _refused.contains(u)) continue;
      try {
        await player.stop();
        if (closing()) return;
        if (path != null) {
          await player.play(DeviceFileSource(path));
        } else if (u.startsWith('http')) {
          await player.play(UrlSource(u));
        } else {
          await player.play(AssetSource(u)); // e.g. 'ar/audio/xxx.mp3'
        }
        return;
      } catch (e) {
        debugPrint('🔊 Narration could not play $u: $e');
        if (path != null) {
          // A bad saved copy: drop it so it is fetched again next time.
          try {
            File(path).deleteSync();
          } catch (_) {}
          _inflight.remove(u);
        }
      }
    }
  }
}
