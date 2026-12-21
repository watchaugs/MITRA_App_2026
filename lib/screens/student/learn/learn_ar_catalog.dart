part of '../learn_screen.dart';

// AR catalogue (manifest, cache, demo fallback) and the quiz feed.
// Moved unchanged from learn_screen.dart (A3); same library, so it shares
// that file's imports and private names.

// ═══════════════════════════════════════════════════════════
// DATA: AR catalog — live + geofenced, with demo fallback
// ═══════════════════════════════════════════════════════════

/// One AR lesson tile's data. Structurally identical to the inline record
/// used by [_SubjectSection]/[_ArTile], so the two are interchangeable.
typedef ArLessonRec = ({
  String id,
  String title,
  String topic,
  String languageTag,
  String classTag,
  bool locked, // Rule 3: a "coming soon" scheduled teaser — greyed, not openable
});

/// The AR lessons to show (grouped by subject) plus a side map of each
/// topic id -> its real GLB model URL (empty in demo mode).
class ArCatalog {
  final Map<String, List<ArLessonRec>> bySubject;
  final Map<String, String> glbById;
  final Map<String, String> nativeGlbById;
  final Map<String, String> videoById;
  final Map<String, String> audioById;
  final Map<String, Map<String, String>> audiosByLangById; // id -> {lang: url}
  final Map<String, Map<String, String>>
      audiosAacByLangById; // id -> {lang: url} AAC fallback
  final Map<String, String> chromaById;
  // Compiled textbook-page target (.mind) per lesson → enables "Scan page".
  final Map<String, String> mindById;
  // The page image itself (JPG/PNG) → native ARCore image tracking.
  final Map<String, String> targetImageById;
  // Page video settings: box on the page (JSON {x,y,w,h}), whose sound plays
  // ('video' | 'narration') and which view opens first ('3d' | 'video').
  final Map<String, String> videoRegionById;
  final Map<String, String> videoSoundById;
  final Map<String, String> videoViewById;
  // Quizzes linked to this lesson's topic in the dashboard's Curriculum tree
  // (manifest v3). These decide which quiz the AR watch-gate controls.
  final Map<String, List<String>> quizIdsByArId;
  // Life-size walk-in lessons: id -> open space needed ("28 × 32 m", or ''
  // when the model doesn't say). Absent = an ordinary (tabletop) model.
  final Map<String, String> walkInById;
  final bool territorySupported; // false = outside MITRA's approved area
  const ArCatalog({
    required this.bySubject,
    required this.glbById,
    this.nativeGlbById = const {},
    this.videoById = const {},
    this.audioById = const {},
    this.audiosByLangById = const {},
    this.audiosAacByLangById = const {},
    this.chromaById = const {},
    this.mindById = const {},
    this.targetImageById = const {},
    this.videoRegionById = const {},
    this.videoSoundById = const {},
    this.videoViewById = const {},
    this.quizIdsByArId = const {},
    this.walkInById = const {},
    this.territorySupported = true,
  });
}

/// Live AR topics from the dashboard, scoped to the student's state (so the
/// dashboard's geofencing applies), with the hardcoded demo map as a safe
/// fallback — the list is never empty on stage. In presentation mode it
/// returns the demo map unchanged and no network call is made.
/// Flatten a /manifest/<state> payload into the same maps the Learn screen
/// already consumes. Returns null if the shape is unusable. A manifest only
/// exists for a supported state, so territorySupported is true here.
// Media URLs from the backend are RELATIVE (e.g. "/api/ar/file/xxx_lite.glb").
// The 3D viewer, AR plugin and audio player all need an ABSOLUTE https URL, so
// we prefix the API base URL. Values that are already absolute (http/https) or
// bundled assets ("assets/...") are returned unchanged.
String _absMedia(String url) {
  final u = url.trim();
  if (u.isEmpty) return u;
  if (u.startsWith('http://') || u.startsWith('https://')) return u;
  if (u.startsWith('assets/')) return u;
  final base = ApiService.instance.dio.options.baseUrl.replaceAll(
    RegExp(r'/+$'),
    '',
  );
  final path = u.startsWith('/') ? u : '/$u';
  return '$base$path';
}

// Page-video settings from a lesson / topic row into the three maps.
void _readVideoMeta(
  Map l,
  String id,
  Map<String, String> region,
  Map<String, String> sound,
  Map<String, String> view,
) {
  final r = l['video_region'];
  if (r is Map && r.isNotEmpty) region[id] = jsonEncode(r);
  final s = (l['video_sound'] ?? '').toString();
  if (s == 'video' || s == 'narration') sound[id] = s;
  final v = (l['video_default_view'] ?? '').toString();
  if (v == '3d' || v == 'video') view[id] = v;
}

// Life-size walk-in lesson: the dashboard reads the model's own marker on
// upload and sends walk_in: { space: [width, length] } (metres).
void _readWalkIn(Map l, String id, Map<String, String> out) {
  final w = l['walk_in'];
  if (w is! Map) return;
  final s = w['space'];
  out[id] = (s is List && s.length == 2 && s.every((v) => v is num && v > 0))
      ? '${(s[0] as num).round()} × ${(s[1] as num).round()} m'
      : '';
}

/// The life-size walk-in of [id]'s topic, when it sits right next to [id] in
/// the Learn list (the two then share one lock — see _SubjectSection).
ArLessonRec? _walkInSibling(
    List<ArLessonRec> lessons, String id, Map<String, String> walkIns) {
  final open = lessons.where((l) => !l.locked).toList();
  final at = open.indexWhere((l) => l.id == id);
  if (at < 0) return null;
  final topic = _topicKey(open[at].topic);
  if (topic.isEmpty) return null;
  for (final j in [at + 1, at - 1]) {
    if (j < 0 || j >= open.length) continue;
    final l = open[j];
    if (walkIns.containsKey(l.id) && _topicKey(l.topic) == topic) return l;
  }
  return null;
}

ArCatalog? _catalogFromManifest(dynamic data) {
  if (data is! Map) return null;
  final classes = data['classes'];
  if (classes is! List) return null;
  final bySubject = <String, List<ArLessonRec>>{};
  final glbById = <String, String>{};
  final nativeGlbById = <String, String>{};
  final videoById = <String, String>{};
  final audioById = <String, String>{};
  final audiosByLangById = <String, Map<String, String>>{};
  final audiosAacByLangById = <String, Map<String, String>>{};
  final chromaById = <String, String>{};
  final mindById = <String, String>{};
  final targetImageById = <String, String>{};
  final videoRegionById = <String, String>{};
  final videoSoundById = <String, String>{};
  final videoViewById = <String, String>{};
  final quizIdsByArId = <String, List<String>>{};
  final walkInById = <String, String>{};
  for (final c in classes) {
    if (c is! Map) continue;
    final className = (c['class_name'] ?? c['class'] ?? '').toString();
    final subjects = c['subjects'];
    if (subjects is! List) continue;
    for (final sj in subjects) {
      if (sj is! Map) continue;
      final subject = (sj['subject'] ?? 'Other').toString();
      final topics = sj['topics'];
      if (topics is! List) continue;
      for (final t in topics) {
        if (t is! Map) continue;
        final topic = (t['topic'] ?? subject).toString();
        final lessons = t['ar_lessons'];
        if (lessons is! List) continue;
        for (final l in lessons) {
          if (l is! Map) continue;
          final id = (l['id'] ?? '').toString();
          if (id.isEmpty) continue;
          bySubject.putIfAbsent(subject, () => []).add((
            id: id,
            title: (l['title'] ?? id).toString(),
            topic: topic,
            languageTag: normLangTag(l['language_tag'] ?? l['language']),
            classTag: (l['class_name'] ?? className).toString(),
            locked: false,
          ));
          // flutter_url = Draco _lite.glb (for the on-screen 3D viewer).
          // native_url  = non-Draco _native.glb (for floor AR / Filament).
          final glb = _absMedia((l['flutter_url'] ?? '').toString());
          if (glb.isNotEmpty) glbById[id] = glb;
          final nativeGlb = _absMedia((l['native_url'] ?? '').toString());
          if (nativeGlb.isNotEmpty) nativeGlbById[id] = nativeGlb;
          final vid = _absMedia((l['video_url'] ?? '').toString());
          if (vid.isNotEmpty) videoById[id] = vid;
          final aud = _absMedia((l['audio_url'] ?? '').toString());
          if (aud.isNotEmpty) audioById[id] = aud;
          // Multi-language narration: { lang: url }. Absolutise each URL.
          final rawAudios = l['audios'];
          if (rawAudios is Map && rawAudios.isNotEmpty) {
            final m = <String, String>{};
            rawAudios.forEach((k, v) {
              final u = _absMedia((v ?? '').toString());
              if (u.isNotEmpty) m[k.toString().toLowerCase()] = u;
            });
            if (m.isNotEmpty) audiosByLangById[id] = m;
          }
          // AAC fallback map { lang: url } for devices that can't decode Opus.
          final rawAudiosAac = l['audios_aac'];
          if (rawAudiosAac is Map && rawAudiosAac.isNotEmpty) {
            final m = <String, String>{};
            rawAudiosAac.forEach((k, v) {
              final u = _absMedia((v ?? '').toString());
              if (u.isNotEmpty) m[k.toString().toLowerCase()] = u;
            });
            if (m.isNotEmpty) audiosAacByLangById[id] = m;
          }
          if (l['chroma_enabled'] == true) {
            chromaById[id] = (l['chroma_color'] ?? '#00ff00').toString();
          }
          final mind = _absMedia((l['mind_url'] ?? '').toString());
          if (mind.isNotEmpty) mindById[id] = mind;
          final img = _absMedia((l['target_image_url'] ?? '').toString());
          if (img.isNotEmpty) targetImageById[id] = img;
          _readVideoMeta(l, id, videoRegionById, videoSoundById, videoViewById);
          _readWalkIn(l, id, walkInById);
          final qids = l['quiz_ids'];
          if (qids is List && qids.isNotEmpty) {
            quizIdsByArId[id] = qids.map((e) => e.toString()).toList();
          }
        }
      }
    }
  }
  if (bySubject.isEmpty) return null;
  return ArCatalog(
    bySubject: bySubject,
    glbById: glbById,
    nativeGlbById: nativeGlbById,
    videoById: videoById,
    audioById: audioById,
    audiosByLangById: audiosByLangById,
    audiosAacByLangById: audiosAacByLangById,
    chromaById: chromaById,
    mindById: mindById,
    targetImageById: targetImageById,
    videoRegionById: videoRegionById,
    videoSoundById: videoSoundById,
    videoViewById: videoViewById,
    quizIdsByArId: quizIdsByArId,
    walkInById: walkInById,
    territorySupported: true,
  );
}

// ── Saved copy of the lesson list (per state + language) ───────────────────
// Lets saved lessons open offline and during the home-state grace period.
Future<File> _catalogCopyFile(String state, String lang) async {
  final dir = await getApplicationDocumentsDirectory();
  final d = Directory('${dir.path}/catalog_copy');
  if (!d.existsSync()) d.createSync(recursive: true);
  final key =
      '${state}_$lang'.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
  return File('${d.path}/$key.json');
}

Future<void> _saveCatalogCopy(
    String state, String lang, String kind, dynamic data) async {
  try {
    final f = await _catalogCopyFile(state, lang);
    await f.writeAsString(jsonEncode({'k': kind, 'd': data}));
  } catch (_) {/* best-effort */}
}

Future<(String, dynamic)?> _readCatalogCopy(String state, String lang) async {
  try {
    final f = await _catalogCopyFile(state, lang);
    if (!f.existsSync()) return null;
    final m = jsonDecode(await f.readAsString());
    if (m is! Map) return null;
    return ('${m['k']}', m['d']);
  } catch (_) {
    return null;
  }
}

final arCatalogProvider = FutureProvider<ArCatalog>((ref) async {
  final cat = await _loadArCatalog(ref);
  _keepTopicsOnPhone(ref, cat);
  return cat;
});

/// Hands the student's lessons to TopicCache: per subject, the next 3
/// released unfinished topics + the last 3 finished ones are kept on the
/// phone (same lessons, class and language filter as the Learn list).
void _keepTopicsOnPhone(Ref ref, ArCatalog cat) {
  if (kPresentationMode) return;
  try {
    final state = ref.read(effectiveStateProvider);
    final lang = ref.read(translationProvider).langCode;
    final myClass = ref.read(currentUserProvider)?.classGrade ?? '';
    final progress = ref.read(moduleProgressStoreProvider);
    final threshold = ref.read(arWatchThresholdProvider).valueOrNull ?? 85;
    final langs = <String>{
      consentLangForState(state).toLowerCase(),
      lang.toLowerCase(),
      'en',
    };
    bool isDone(String id) {
      final watched =
          progress.arWatchedPct(id) >= threshold || progress.arWatched(id);
      if (!watched) return false;
      final quizzes = cat.quizIdsByArId[id] ?? const <String>[];
      return quizzes.isEmpty || quizzes.any(progress.isMastered);
    }

    unawaited(NarrationSource.opusOk().then((opus) {
      final plan = <String, List<CacheTopic>>{};
      for (final e in cat.bySubject.entries) {
        final list = <CacheTopic>[];
        for (final l in e.value) {
          if (l.locked || !_sameClass(l.classTag, myClass)) continue;
          if (l.languageTag != lang && l.languageTag != 'all') continue;
          if (list.any((t) => t.id == l.id)) continue;
          list.add(CacheTopic(l.id, _topicFiles(cat, l.id, langs, opus)));
        }
        if (list.isNotEmpty) plan[e.key] = list;
      }
      TopicCache.instance.plan(plan, isDone);
    }));
  } catch (e) {
    debugPrint('📦 Topic cache plan skipped: $e');
  }
}

/// Every file a lesson plays from: both 3D models, page video, page target +
/// image, and the narration in [langs] (Opus or AAC).
List<String> _topicFiles(
    ArCatalog cat, String id, Set<String> langs, bool opus) {
  final out = <String>[];
  void add(String? u) {
    final v = u?.trim();
    if (v != null && v.startsWith('http') && !out.contains(v)) out.add(v);
  }

  final mind = cat.mindById[id] ?? '';
  // Both models, on every phone: _native.glb for floor AR / native page scan,
  // _lite.glb for the 3D viewer and the web page scan.
  add(cat.nativeGlbById[id]);
  add(cat.glbById[id]);
  add(cat.videoById[id]);
  add(mind);
  add(cat.targetImageById[id]);
  final o = cat.audiosByLangById[id] ?? const <String, String>{};
  final a = cat.audiosAacByLangById[id] ?? const <String, String>{};
  for (final l in langs) {
    add(opus ? (o[l] ?? a[l]) : (a[l] ?? o[l]));
  }
  add(cat.audioById[id]);
  return out;
}

Future<ArCatalog> _loadArCatalog(Ref ref) async {
  if (kPresentationMode) {
    return const ArCatalog(
      bySubject: LearnScreen._arLessonsBySubject,
      glbById: {},
    );
  }

  final state = ref.watch(effectiveStateProvider); // GPS-primary licensed state
  final lang = ref.watch(translationProvider).langCode;

  // ── Cost-shield: try the hard-cached state manifest first. ──────────────
  // One document read, served with a long Cache-Control, instead of a
  // per-launch Firestore collection scan. If it yields lessons we build the
  // catalog from it and never touch /ar-topics. If it's empty/unreachable we
  // fall through to the live /ar-topics call below (unchanged behaviour).
  if (state.isNotEmpty) {
    try {
      final mres = await CurriculumAPI.manifest(state, stateName: state);
      final mcat = _catalogFromManifest(mres.data);
      if (mcat != null && mcat.bySubject.isNotEmpty) {
        await _saveCatalogCopy(state, lang, 'manifest', mres.data);
        return mcat;
      }
    } catch (_) {
      // ignore and fall back to /ar-topics
    }
  }

  dynamic topicsData;
  try {
    final res = await CurriculumAPI.arTopics({
      if (state.isNotEmpty) 'state': state,
      if (lang.isNotEmpty) 'lang': lang,
    });
    topicsData = res.data;
    await _saveCatalogCopy(state, lang, 'topics', topicsData);
  } catch (_) {
    // Offline, or held by the home-state rule (grace): use the copy saved
    // the last time the lesson list loaded in the home state.
    final copy = await _readCatalogCopy(state, lang);
    if (copy == null) rethrow;
    if (copy.$1 == 'manifest') {
      final mcat = _catalogFromManifest(copy.$2);
      if (mcat != null) return mcat;
      rethrow;
    }
    topicsData = copy.$2;
  }

  final raw = topicsData is Map ? topicsData['data'] : null;
  final territorySupported =
      topicsData is Map ? (topicsData['territory_supported'] != false) : true;
  final bySubject = <String, List<ArLessonRec>>{};
  final glbById = <String, String>{};
  final nativeGlbById = <String, String>{};
  final audioById = <String, String>{};
  final videoById = <String, String>{};
  final chromaById = <String, String>{};
  final mindById = <String, String>{};
  final targetImageById = <String, String>{};
  final videoRegionById = <String, String>{};
  final videoSoundById = <String, String>{};
  final videoViewById = <String, String>{};
  final audiosByLangById = <String, Map<String, String>>{};
  final audiosAacByLangById = <String, Map<String, String>>{};
  final walkInById = <String, String>{};

  if (raw is List) {
    for (final item in raw) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final id = (m['id'] ?? m['topic_id'] ?? '').toString();
      if (id.isEmpty) continue;
      final subject = (m['subject'] ?? 'Other').toString();
      bySubject.putIfAbsent(subject, () => []).add((
        id: id,
        title: (m['title'] ?? id).toString(),
        topic: (m['topic'] ?? subject).toString(),
        languageTag: normLangTag(m['language_tag'] ?? m['language']),
        classTag: (m['class_name'] ?? m['class'] ?? '').toString(),
        locked: m['locked'] == true || m['status'] == 'scheduled',
      ));
      final glb = _absMedia(
        (m['flutter_url'] ?? m['glb_url'] ?? m['model_url'] ?? '').toString(),
      );
      if (glb.isNotEmpty) glbById[id] = glb;
      final nativeGlb = _absMedia((m['native_url'] ?? '').toString());
      if (nativeGlb.isNotEmpty) nativeGlbById[id] = nativeGlb;
      final vid = _absMedia((m['video_url'] ?? '').toString());
      if (vid.isNotEmpty) videoById[id] = vid;
      final aud = _absMedia((m['audio_url'] ?? '').toString());
      if (aud.isNotEmpty) audioById[id] = aud;
      if (m['chroma_enabled'] == true) {
        chromaById[id] = (m['chroma_color'] ?? '#00ff00').toString();
      }
      final mind = _absMedia((m['mind_url'] ?? '').toString());
      if (mind.isNotEmpty) mindById[id] = mind;
      final img = _absMedia((m['target_image_url'] ?? '').toString());
      if (img.isNotEmpty) targetImageById[id] = img;
      _readVideoMeta(m, id, videoRegionById, videoSoundById, videoViewById);
      _readWalkIn(m, id, walkInById);
      // Multi-language narration (now sent by /ar-topics too).
      for (final entry in [
        ('audios', audiosByLangById),
        ('audios_aac', audiosAacByLangById),
      ]) {
        final raw = m[entry.$1];
        if (raw is Map && raw.isNotEmpty) {
          final out = <String, String>{};
          raw.forEach((k, v) {
            final u = _absMedia((v ?? '').toString());
            if (u.isNotEmpty) out[k.toString().toLowerCase()] = u;
          });
          if (out.isNotEmpty) entry.$2[id] = out;
        }
      }
    }
  }

  // Nothing for this student → an empty list: "coming soon", or "not in your
  // area" when the state isn't open. The built-in demo lessons used to show
  // here — so students in locked states, or in states with no lessons for
  // their class yet, still saw lessons.
  if (bySubject.isEmpty) {
    return ArCatalog(
      bySubject: const {},
      glbById: const {},
      territorySupported: territorySupported,
    );
  }
  return ArCatalog(
    bySubject: bySubject,
    glbById: glbById,
    nativeGlbById: nativeGlbById,
    videoById: videoById,
    audioById: audioById,
    audiosByLangById: audiosByLangById,
    audiosAacByLangById: audiosAacByLangById,
    chromaById: chromaById,
    mindById: mindById,
    targetImageById: targetImageById,
    videoRegionById: videoRegionById,
    videoSoundById: videoSoundById,
    videoViewById: videoViewById,
    walkInById: walkInById,
    territorySupported: territorySupported,
  );
}

/// Async quiz feed notifier — exposes typed errors through
/// [LearnFailure] and supports explicit refresh that keeps
/// existing data visible during pull-to-refresh.
final quizFeedProvider = AsyncNotifierProvider.family<QuizFeedNotifier,
    List<QuizSummary>, QuizFilterParams>(QuizFeedNotifier.new);

class QuizFeedNotifier
    extends FamilyAsyncNotifier<List<QuizSummary>, QuizFilterParams> {
  @override
  Future<List<QuizSummary>> build(QuizFilterParams arg) {
    final repo = ref.watch(quizRepositoryProvider);
    return repo.fetchLiveQuizzes(arg);
  }

  /// Refreshes the quiz feed.
  ///
  /// - If data already exists (pull-to-refresh), the current
  ///   list stays visible while the fetch is in flight — no
  ///   loading spinner flash.
  /// - If there's no data yet (first load or error), a
  ///   loading state is emitted so the spinner appears.
  Future<void> refresh() async {
    final previousData = state.valueOrNull;
    if (previousData == null) {
      state = const AsyncLoading();
    }
    final repo = ref.read(quizRepositoryProvider);
    state = await AsyncValue.guard(() => repo.fetchLiveQuizzes(arg));
  }
}
