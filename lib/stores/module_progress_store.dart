// ═══════════════════════════════════════════════════════
// MITRA — Module Progress Store (device-local gating state)
// ═══════════════════════════════════════════════════════
//
// WHAT THIS IS
//   The Learn tab gates modules: the NEXT module unlocks only after the
//   CURRENT module's quiz hits 100% (best attempt kept). It also hides a
//   module's quiz until the student has launched + watched its AR lesson once,
//   and shows a score badge (100% once mastered, otherwise the best % so far).
//
//   This file holds that per-module state ON THE DEVICE (SharedPreferences —
//   fast, offline, zero backend cost). It is the single source of truth the
//   Learn screen reads for locks and badges.
//
// CLOUD SYNC (no new network calls here)
//   The raw quiz attempts already ride to the backend through
//   quiz_offline_service.dart, which batches them on an interval. The backend
//   remaps those into student analytics. So this store does NOT make its own
//   network calls — it mirrors what the batched attempts already carry. If the
//   app is reinstalled, the device-local gates reset, but the cloud still has
//   the attempt history (and can be used to rehydrate later if you choose).
//
// KEYS (per module/quiz id)
//   mp_best_<id>   : int   best percentage score 0..100
//   mp_arseen_<id> : bool  AR lesson for this module launched + watched once
//
//   mp_mastery_pct : int  quiz % that counts as mastered (dashboard setting
//                         quiz_mastery_pct, cached so it works offline; 100
//                         until the first fetch)
//
//   A module is "mastered" when mp_best_<id> >= mp_mastery_pct.
// ═══════════════════════════════════════════════════════

import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/theme_provider.dart'; // sharedPreferencesProvider
import '../fun/fun_cards.dart'; // this week's counts for the parent card
import '../services/topic_cache.dart'; // move the kept-topics window on

String _bestKey(String id) => 'mp_best_$id';
String _arSeenKey(String id) => 'mp_arseen_$id';
String _ansKey(String id) => 'mp_answers_$id'; // CSV of student answers
String _correctKey(String id) => 'mp_correct_$id'; // CSV of correct indices
String _qtextKey(String id) => 'mp_qtext_$id'; // \u0001-joined question texts
String _optsKey(String id) => 'mp_opts_$id'; // \u0001 rows, \u0002 options
String _explKey(String id) => 'mp_expl_$id'; // \u0001-joined explanations
String _arPctKey(String id) => 'mp_arpct_$id'; // highest AR audio % reached
String _metaKey(String id) => 'mp_qmeta_$id'; // JSON: round type + pictures
const _lastModuleKey = 'mp_last_module';
// Day (yyyymmdd) of the last lesson/quiz activity — the daily goal's
// "revise" mission counts as done when this is today.
const _lastActiveKey = 'mp_last_active_ymd';
const _masteryKey = 'mp_mastery_pct';

// ── One quiz, many languages ────────────────────────────────────────────────
// A quiz's language copies (its translation set) are ONE quiz: a result,
// unlock or saved attempt in one language counts in every language, and the
// quiz is sent to analytics under the set's key. The map (copy id → set key)
// is filled from the quiz list and kept on the phone, so screens that open
// before Learn (Home, heroes) see it too.
const _quizSetsKey = 'mp_quiz_sets'; // JSON {copyId: [setKey, language]}

class QuizSets {
  QuizSets._();
  static SharedPreferences? _prefs;
  static final Map<String, String> _setOf = {};
  static final Map<String, String> _langOf = {};
  static final Map<String, Set<String>> _copies = {};

  static void _load(SharedPreferences p) {
    if (_prefs != null) return;
    _prefs = p;
    try {
      final raw = p.getString(_quizSetsKey);
      if (raw == null || raw.isEmpty) return;
      (jsonDecode(raw) as Map).forEach((k, v) {
        if (v is List && v.isNotEmpty) {
          _put('$k', '${v[0]}', v.length > 1 ? '${v[1]}' : '');
        }
      });
    } catch (_) {/* unreadable → rebuilt from the next quiz list */}
  }

  static void _put(String copy, String set, String lang) {
    _setOf[copy] = set;
    if (lang.isNotEmpty) _langOf[copy] = lang;
    (_copies[set] ??= <String>{}).add(copy);
  }

  /// Called with every quiz in the list: (copy id, set key, language).
  static void register(Iterable<(String, String, String)> quizzes) {
    var changed = false;
    for (final (copy, set, lang) in quizzes) {
      if (copy.isEmpty || set.isEmpty) continue;
      if (_setOf[copy] != set || (lang.isNotEmpty && _langOf[copy] != lang)) {
        _put(copy, set, lang);
        changed = true;
      }
    }
    final p = _prefs;
    if (changed && p != null) {
      final m = <String, List<String>>{
        for (final e in _setOf.entries) e.key: [e.value, _langOf[e.key] ?? ''],
      };
      p.setString(_quizSetsKey, jsonEncode(m));
    }
  }

  /// The set key for a quiz copy (the id itself when it has no translations).
  static String keyOf(String id) => _setOf[id] ?? id;

  /// The language of a quiz copy, if known.
  static String? languageOf(String id) => _langOf[id];

  /// The set key first, then every known copy (older results were saved
  /// under the copy's own id).
  static List<String> idsOf(String id) {
    final key = keyOf(id);
    return <String>{key, id, ...?_copies[key]}.toList();
  }

  /// The copy of [id]'s quiz in [lang] (else the English copy), or null when
  /// no such copy is known. Lets a finished attempt be shown in the CURRENT
  /// app language, whichever language it was taken in.
  static String? copyIn(String id, String lang) {
    final copies = _copies[keyOf(id)];
    if (copies == null || copies.isEmpty) return null;
    String? find(String l) {
      for (final c in copies) {
        if ((_langOf[c] ?? '').toLowerCase() == l) return c;
      }
      return null;
    }

    final want = lang.trim().toLowerCase();
    return (want.isEmpty ? null : find(want)) ?? find('en');
  }
}

/// Immutable snapshot of one module's progress.
class ModuleProgress {
  final String id;
  final int bestPct; // 0..100
  final bool arWatched;
  final int masteryPct; // dashboard quiz mastery %, 1..100

  const ModuleProgress({
    required this.id,
    this.bestPct = 0,
    this.arWatched = false,
    this.masteryPct = 100,
  });

  bool get mastered => bestPct >= masteryPct;
  bool get attempted => bestPct > 0;
}

class ModuleProgressStore {
  final SharedPreferences _prefs;
  ModuleProgressStore(this._prefs) {
    QuizSets._load(_prefs);
  }

  // ── Reads ──────────────────────────────────────────────
  int bestPct(String id) {
    if (id.isEmpty) return 0;
    // Shared by all languages of the quiz (set key + any copy's old record).
    var v = 0;
    for (final k in QuizSets.idsOf(id)) {
      final x = _prefs.getInt(_bestKey(k)) ?? 0;
      if (x > v) v = x;
    }
    return v.clamp(0, 100);
  }

  /// Quiz score (%) that counts as mastered — set on the dashboard
  /// (Curriculum → "Quiz % to master a module"), cached on the device.
  int get masteryPct => (_prefs.getInt(_masteryKey) ?? 100).clamp(1, 100);

  /// Returns true when the stored value changed.
  Future<bool> setMasteryPct(int pct) async {
    final p = pct.clamp(1, 100);
    if (p == masteryPct && _prefs.containsKey(_masteryKey)) return false;
    await _prefs.setInt(_masteryKey, p);
    return true;
  }

  bool isMastered(String id) => bestPct(id) >= masteryPct;

  bool arWatched(String id) {
    if (id.isEmpty) return false;
    return _prefs.getBool(_arSeenKey(id)) ?? false;
  }

  ModuleProgress read(String id) => ModuleProgress(
        id: id,
        bestPct: bestPct(id),
        arWatched: arWatched(id),
        masteryPct: masteryPct,
      );

  // ── Writes ─────────────────────────────────────────────
  /// Record a quiz result. Keeps the BEST attempt — a lower later attempt
  /// never downgrades a module that was already mastered.
  Future<void> recordQuiz(String id, int score, int total) async {
    if (id.isEmpty || total <= 0) return;
    // Checked before any await: the quiz screen saves the attempt right after.
    final firstTry = bestPct(id) == 0 && !hasSavedAttempt(id);
    await _touchActiveDay();
    if (firstTry) await WeekCounts(_prefs).addQuiz();
    final pct = ((score / total) * 100).round().clamp(0, 100);
    final prev = bestPct(id);
    if (pct > prev) {
      await _prefs.setInt(_bestKey(QuizSets.keyOf(id)), pct);
      TopicCache.instance.poke(); // a passed quiz may finish a topic
    }
  }

  /// Mark that the student has launched + watched this module's AR lesson once.
  /// This is what makes the quiz appear as its own list item.
  // Highest AR-narration % reached (0..100). Once ≥80, the module counts as
  // "watched" and its quiz unlocks. Monotonic — never decreases.
  int arWatchedPct(String id) {
    if (id.isEmpty) return 0;
    return (_prefs.getInt(_arPctKey(id)) ?? 0).clamp(0, 100);
  }

  Future<void> _touchActiveDay() async {
    final n = DateTime.now();
    final ymd = n.year * 10000 + n.month * 100 + n.day;
    // Called on every narration tick — write only when the day changes.
    if (_prefs.getInt(_lastActiveKey) == ymd) return;
    await _prefs.setInt(_lastActiveKey, ymd);
  }

  Future<void> recordArProgress(String id, int pct) async {
    if (id.isEmpty) return;
    await _touchActiveDay();
    final p = pct.clamp(0, 100);
    if (p > arWatchedPct(id)) await _prefs.setInt(_arPctKey(id), p);
    if (p >= 80) await markArWatched(id);
  }

  // Persist a finished quiz attempt so a passed quiz can be re-opened in
  // read-only review without re-answering (survives relogin).
  Future<void> saveQuizAttempt({
    required String id,
    required List<int?> answers,
    required List<int> correct,
    required List<String> questionTexts,
    required List<List<String>> options,
    required List<String?> explanations,
    List<Map<String, dynamic>>? meta, // per question: picture / sequence info
  }) async {
    if (id.isEmpty) return;
    final k = QuizSets.keyOf(id); // one record for all languages of the quiz
    if (meta != null) {
      await _prefs.setString(_metaKey(k), jsonEncode(meta));
    } else {
      await _prefs.remove(_metaKey(k));
    }
    await _prefs.setString(
        _ansKey(k), answers.map((e) => e == null ? '' : '$e').join(','));
    await _prefs.setString(_correctKey(k), correct.join(','));
    await _prefs.setString(_qtextKey(k), questionTexts.join('\u0001'));
    await _prefs.setString(
        _optsKey(k), options.map((o) => o.join('\u0002')).join('\u0001'));
    await _prefs.setString(
        _explKey(k), explanations.map((e) => e ?? '').join('\u0001'));
  }

  bool hasSavedAttempt(String id) => id.isNotEmpty && _attemptKey(id) != null;

  // Where this quiz's saved attempt is kept: the set key, or (older) a copy.
  String? _attemptKey(String id) {
    for (final k in QuizSets.idsOf(id)) {
      if ((_prefs.getString(_ansKey(k)) ?? '').isNotEmpty) return k;
    }
    return null;
  }

  // Returns the saved attempt for the result screen, or null if none.
  Map<String, dynamic>? readQuizAttempt(String quizId) {
    final id = _attemptKey(quizId);
    if (id == null) return null;
    final ans = (_prefs.getString(_ansKey(id)) ?? '')
        .split(',')
        .map((s) => s.isEmpty ? null : int.tryParse(s))
        .toList();
    final correct = (_prefs.getString(_correctKey(id)) ?? '')
        .split(',')
        .map((s) => int.tryParse(s) ?? 0)
        .toList();
    final qtexts = (_prefs.getString(_qtextKey(id)) ?? '').split('\u0001');
    final opts = (_prefs.getString(_optsKey(id)) ?? '')
        .split('\u0001')
        .map((row) => row.split('\u0002'))
        .toList();
    final expl = (_prefs.getString(_explKey(id)) ?? '').split('\u0001');
    List<dynamic>? meta;
    try {
      final raw = _prefs.getString(_metaKey(id));
      if (raw != null && raw.isNotEmpty) meta = jsonDecode(raw) as List;
    } catch (_) {/* unreadable → plain questions */}
    return {
      'answers': ans,
      'correct': correct,
      'questionTexts': qtexts,
      'options': opts,
      'explanations': expl,
      if (meta != null) 'meta': meta,
    };
  }

  Future<void> markArWatched(String id) async {
    if (id.isEmpty) return;
    if (_prefs.getBool(_arSeenKey(id)) == true) return;
    await _prefs.setBool(_arSeenKey(id), true);
    await WeekCounts(_prefs).addLesson(); // first full watch, this week
    TopicCache.instance.poke(); // a watched lesson may finish a topic
  }

  // ── Cloud-sync export / merge ──────────────────────────────────────────────
  // Serialize ALL per-module progress into a plain map for the cloud snapshot.
  // Enumerates the mp_* keys so no module catalog is needed. Quiz ATTEMPT review
  // data (answers/options/etc.) is per-module and bundled so review survives a
  // reinstall too.
  Map<String, dynamic> exportProgress() {
    final out = <String, dynamic>{};
    for (final key in _prefs.getKeys()) {
      // Extract topicId from each known prefix.
      String? id;
      if (key.startsWith('mp_best_')) {
        id = key.substring('mp_best_'.length);
      } else if (key.startsWith('mp_arpct_')) {
        id = key.substring('mp_arpct_'.length);
      } else if (key.startsWith('mp_arseen_')) {
        id = key.substring('mp_arseen_'.length);
      }
      if (id == null || id.isEmpty) continue;
      out.putIfAbsent(id, () {
        final m = <String, dynamic>{
          'best': bestPct(id!),
          'arPct': arWatchedPct(id),
          'arSeen': arWatched(id),
        };
        // Bundle the saved quiz attempt if one exists (for review-after-restore).
        final attempt = readQuizAttempt(id);
        if (attempt != null) m['attempt'] = attempt;
        return m;
      });
    }
    return out;
  }

  // Merge a cloud snapshot into local, MAX-WINS: higher quiz %, higher AR %,
  // OR'd arSeen, and keep a quiz attempt from whichever side has one (local
  // preferred — it's the review data the student already saw).
  Future<void> mergeProgress(Map<String, dynamic> cloud) async {
    for (final entry in cloud.entries) {
      final id = entry.key;
      final m = entry.value;
      if (id.isEmpty || m is! Map) continue;

      final cBest = (m['best'] as num?)?.toInt() ?? 0;
      if (cBest > bestPct(id)) await _prefs.setInt(_bestKey(id), cBest);

      final cArPct = (m['arPct'] as num?)?.toInt() ?? 0;
      if (cArPct > arWatchedPct(id)) {
        await _prefs.setInt(_arPctKey(id), cArPct.clamp(0, 100));
      }

      if (m['arSeen'] == true) await markArWatched(id);

      // Restore a quiz attempt only if local has none (don't clobber local).
      if (!hasSavedAttempt(id) && m['attempt'] is Map) {
        final a = (m['attempt'] as Map).cast<String, dynamic>();
        try {
          final answers = (a['answers'] as List)
              .map((e) => e == null ? null : (e as num).toInt())
              .toList()
              .cast<int?>();
          final correct =
              (a['correct'] as List).map((e) => (e as num).toInt()).toList();
          final qtexts = (a['questionTexts'] as List).cast<String>();
          final opts = (a['options'] as List)
              .map((o) => (o as List).cast<String>())
              .toList();
          final expl = (a['explanations'] as List)
              .map((e) => e == null ? '' : e.toString())
              .toList();
          await saveQuizAttempt(
            id: id,
            answers: answers,
            correct: correct,
            questionTexts: qtexts,
            options: opts,
            explanations: expl.map((e) => e.isEmpty ? null : e).toList(),
            meta: a['meta'] is List
                ? (a['meta'] as List)
                    .whereType<Map>()
                    .map((e) => Map<String, dynamic>.from(e))
                    .toList()
                : null,
          );
        } catch (_) {/* malformed cloud attempt — skip, never crash login */}
      }
    }
  }

  // Home's "Continue Learning" lesson and the day of the last activity (daily
  // goal), kept in the cloud copy next to the per-lesson map.
  Map<String, dynamic> exportMisc() {
    final last = _prefs.getString(_lastModuleKey);
    final day = _prefs.getInt(_lastActiveKey);
    return {
      if (last != null && last.isNotEmpty) 'lastModule': last,
      if (day != null) 'lastActiveYmd': day,
    };
  }

  // The phone's own "Continue Learning" lesson is kept; the cloud's is used
  // only when the phone has none. The later activity day wins.
  Future<void> mergeMisc(Map<String, dynamic> cloud) async {
    final last = cloud['lastModule'];
    final mine = _prefs.getString(_lastModuleKey);
    if (last is String && last.isNotEmpty && (mine == null || mine.isEmpty)) {
      await _prefs.setString(_lastModuleKey, last);
    }
    final day = (cloud['lastActiveYmd'] as num?)?.toInt();
    if (day != null && day > (_prefs.getInt(_lastActiveKey) ?? 0)) {
      await _prefs.setInt(_lastActiveKey, day);
    }
  }

  /// Remember the last AR lesson the student opened, so Home's "Continue
  /// Learning" card can show it with real progress. Called when a lesson opens.
  Future<void> recordOpenedModule({
    required String id,
    required String title,
    required String subject,
    required String topic,
  }) async {
    if (id.isEmpty) return;
    try {
      await _prefs.setString(
          _lastModuleKey,
          jsonEncode({
            'id': id,
            'title': title,
            'subject': subject,
            'topic': topic,
          }));
    } catch (_) {/* best-effort */}
  }

  /// The last opened module (with its live best-% merged in), or null if none.
  LastModule? readLastModule() {
    try {
      final raw = _prefs.getString(_lastModuleKey);
      if (raw == null || raw.isEmpty) return null;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final id = (m['id'] ?? '').toString();
      if (id.isEmpty) return null;
      return LastModule(
        id: id,
        title: (m['title'] ?? '').toString(),
        subject: (m['subject'] ?? '').toString(),
        topic: (m['topic'] ?? '').toString(),
        bestPct: bestPct(id),
      );
    } catch (_) {
      return null;
    }
  }
}

/// The most recently opened AR lesson — powers the "Continue Learning" card on
/// Home with REAL data instead of a hardcoded placeholder.
class LastModule {
  final String id;
  final String title;
  final String subject;
  final String topic;
  final int bestPct;
  const LastModule({
    required this.id,
    required this.title,
    required this.subject,
    required this.topic,
    this.bestPct = 0,
  });
}

/// Provider for the store itself (reads SharedPreferences synchronously).
final moduleProgressStoreProvider = Provider<ModuleProgressStore>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  return ModuleProgressStore(prefs);
});

/// A tiny tick that bumps whenever progress changes, so widgets watching it
/// rebuild (locks/badges refresh) without us wiring a full StateNotifier map.
final moduleProgressTickProvider = StateProvider<int>((ref) => 0);

/// The last-opened module for Home's Continue Learning card. Rebuilds when the
/// progress tick bumps (e.g. after a quiz) so the % stays fresh.
final lastModuleProvider = Provider<LastModule?>((ref) {
  ref.watch(moduleProgressTickProvider);
  return ref.watch(moduleProgressStoreProvider).readLastModule();
});
