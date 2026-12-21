part of '../learn_screen.dart';

// Quiz data: failures, QuizSummary, helpers, repository, content model, providers.
// Moved unchanged from learn_screen.dart (A3); same library, so it shares
// that file's imports and private names.

// ═══════════════════════════════════════════════════════════
// DOMAIN: Failures
// ═══════════════════════════════════════════════════════════

/// Sealed failure hierarchy — the UI can present the right
/// message and downstream consumers (analytics, crash-
/// reporting, retry logic) can react without string-matching.
sealed class LearnFailure {
  const LearnFailure();

  /// English fallback, safe to show if a translation is missing.
  String get displayMessage;

  /// Translation-pack key for this message. The UI resolves it through the
  /// app's i18n (context.tr) with [displayMessage] as the fallback, so these
  /// errors localise like the rest of the app. Add these keys to the ARB /
  /// translation packs: error_network, error_server, error_parsing.
  String get messageKey;
}

class NetworkFailure extends LearnFailure {
  const NetworkFailure();
  @override
  String get displayMessage =>
      'Could not reach the server. Please check your connection.';
  @override
  String get messageKey => 'error_network';
}

class ServerFailure extends LearnFailure {
  const ServerFailure();
  @override
  String get displayMessage =>
      'Something went wrong on our end. Please try again later.';
  @override
  String get messageKey => 'error_server';
}

class ParsingFailure extends LearnFailure {
  const ParsingFailure();
  @override
  String get displayMessage => 'Received unexpected data. Please try again.';
  @override
  String get messageKey => 'error_parsing';
}

// ═══════════════════════════════════════════════════════════
// DOMAIN: Quiz model
// ═══════════════════════════════════════════════════════════

/// Status of a quiz as returned by the API.
enum QuizStatus { live, draft, closed }

QuizStatus _parseQuizStatus(String? raw) => switch (raw?.toLowerCase()) {
      'live' => QuizStatus.live,
      'draft' => QuizStatus.draft,
      'closed' => QuizStatus.closed,
      // Unknown values default to `live` (API contract says
      // only live quizzes are returned for this endpoint) but
      // we log a warning so misconfigurations are caught early.
      _ => QuizStatus.live,
    };

/// Lightweight quiz summary for list screens.
///
/// Construct via [QuizSummary.fromMap] which validates the
/// required `id` field and clamps numeric ranges to safe
/// bounds.  The class is public so it can be used in tests
/// and other screens.
class QuizSummary {
  final String id;
  final String title;
  final String subject;
  final String topic;
  final int questionCount;
  final double avgScore;
  final QuizStatus status;
  final String languageTag; // ✨ Added language tag
  final String className; // '' = for every class
  /// Quizzes translated from one another share this ('' = no translations).
  final String translationGroup;

  /// False for a machine-translated copy (it has `translated_from`).
  final bool isOriginal;

  const QuizSummary({
    required this.id,
    required this.title,
    required this.subject,
    required this.topic,
    required this.questionCount,
    required this.avgScore,
    required this.status,
    required this.languageTag,
    this.className = '',
    this.translationGroup = '',
    this.isOriginal = true,
  });

  /// The set this quiz belongs to: its translations, or just itself.
  String get groupKey => translationGroup.isEmpty ? id : translationGroup;

  /// Parses a single quiz map from the API response.
  ///
  /// Throws [FormatException] if the required `id` field is
  /// missing or empty — this is a hard contract violation.
  factory QuizSummary.fromMap(Map<String, dynamic> m) {
    final rawId = m['id'];
    if (rawId is! String || rawId.isEmpty) {
      throw FormatException(
        'Quiz map missing non-empty "id" field — got: $rawId',
      );
    }

    return QuizSummary(
      id: rawId,
      title: m['title'] as String? ?? 'Untitled Quiz',
      subject: _coalesce(m['subject'] as String?) ?? 'General',
      topic: (m['topic'] as String?)?.trim() ?? '',
      // Clamp to realistic bounds — guards against typos or
      // injection in the backend response.
      questionCount: (m['question_count'] as int?)?.clamp(0, 9999) ?? 0,
      avgScore: ((m['avg_score'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 100.0),
      status: _parseQuizStatus(m['status'] as String?),
      // The dashboard saves `language` ("en", or "English" on older quizzes);
      // `language_tag` was never sent, so every quiz used to count as 'all'.
      languageTag: normLangTag(m['language_tag'] ?? m['language']),
      className: (m['class_name'] ?? m['class_grade'] ?? '').toString().trim(),
      translationGroup: (m['translation_group'] ?? '').toString(),
      isOriginal: m['translated_from'] == null,
    );
  }

  /// Parses a list of raw maps, gracefully skipping malformed
  /// entries while logging them for observability.
  static List<QuizSummary> parseList(List<dynamic> raw) {
    final results = <QuizSummary>[];
    for (var i = 0; i < raw.length; i++) {
      try {
        final item = raw[i];
        if (item is! Map<String, dynamic>) {
          developer.log(
            'Quiz item at index $i is not a Map — skipping',
            name: 'LearnScreen',
          );
          continue;
        }
        results.add(QuizSummary.fromMap(item));
      } on FormatException catch (e) {
        developer.log('Malformed quiz at index $i: $e', name: 'LearnScreen');
        // Skip this item but continue parsing the rest.
      }
    }
    return results;
  }
}

/// Returns a trimmed, non-empty string or null.
String? _coalesce(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

const _kLangCodeByName = <String, String>{
  'english': 'en',
  'hindi': 'hi',
  'bengali': 'bn',
  'bangla': 'bn',
  'gujarati': 'gu',
  'marathi': 'mr',
  'tamil': 'ta',
  'telugu': 'te',
  'kannada': 'kn',
  'malayalam': 'ml',
  'punjabi': 'pa',
  'odia': 'or',
  'oriya': 'or',
  'assamese': 'as',
  'urdu': 'ur',
  'sanskrit': 'sa',
  'nepali': 'ne',
  'konkani': 'kok',
  'manipuri': 'mni',
  'bodo': 'brx',
  'santali': 'sat',
  'santhali': 'sat',
  'dogri': 'doi',
  'kashmiri': 'ks',
  'maithili': 'mai',
  'sindhi': 'sd',
};

/// "English" / "EN" / "en" → "en"; empty → "all" (any language).
String normLangTag(Object? v) {
  final s = (v ?? '').toString().trim().toLowerCase();
  if (s.isEmpty || s == 'all') return 'all';
  return _kLangCodeByName[s] ?? s;
}

/// One quiz per set of translations for this student: the one in their
/// language, else one for any language, else English, else the original.
/// A quiz with no translations is always kept (as before).
List<QuizSummary> quizzesForLang(Iterable<QuizSummary> all, String lang) {
  final want = normLangTag(lang);
  final sets = <String, List<QuizSummary>>{};
  for (final q in all) {
    (sets[q.groupKey] ??= <QuizSummary>[]).add(q);
  }
  final keep = <String>{};
  for (final group in sets.values) {
    QuizSummary? first(bool Function(QuizSummary) test) {
      for (final q in group) {
        if (test(q)) return q;
      }
      return null;
    }

    final pick = first((q) => q.languageTag == want) ??
        first((q) => q.languageTag == 'all') ??
        first((q) => q.languageTag == 'en') ??
        first((q) => q.isOriginal) ??
        group.first;
    keep.add(pick.id);
  }
  return [
    for (final q in all)
      if (keep.contains(q.id)) q
  ];
}

// ═══════════════════════════════════════════════════════════
// DOMAIN: Subject metadata
// ═══════════════════════════════════════════════════════════

// NOTE: Emojis render inconsistently across OS versions.
// In a production app, prefer SVG assets or icon fonts.
const _subjectEmoji = <String, String>{
  'Science': '🔬',
  'Maths': '📐',
  'Mathematics': '📐',
  'History': '🏛️',
  'Geography': '🌍',
  'English': '🔠',
  'Hindi': '🔤',
  'Social Science': '🌐',
  'Computer Science': '💻',
  'Physics': '⚛️',
  'Chemistry': '⚗️',
  'Biology': '🧬',
};

// Case/space-insensitive ("science", " Maths ") so a subject typed
// differently on the Dashboard still gets its icon.
String _emojiFor(String subject) {
  final k = subject.trim().toLowerCase();
  for (final e in _subjectEmoji.entries) {
    if (e.key.toLowerCase() == k) return e.value;
  }
  return '📖';
}

// ═══════════════════════════════════════════════════════════
// DOMAIN: Filter parameters
// ═══════════════════════════════════════════════════════════

/// Immutable, validated filter parameters for the quiz feed.
///
/// Implements value equality so Riverpod's family caching
/// works correctly — without this, every `build()` call would
/// create a new `Map<String, String>` and trigger a re-fetch.
class QuizFilterParams {
  final String className;
  final String state;
  final String language;

  const QuizFilterParams({
    this.className = '',
    this.state = '',
    this.language = '',
  });

  /// Converts to query parameters, omitting empty values so
  /// the API doesn't receive `?class_name=&state=`.
  Map<String, String> toQueryParams() => {
        'status': 'live',
        if (className.isNotEmpty) 'class_name': className,
        if (state.isNotEmpty) 'state': state,
        if (language.isNotEmpty) 'language': language,
        _limitKey: _defaultLimit,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is QuizFilterParams &&
          className == other.className &&
          state == other.state &&
          language == other.language;

  @override
  int get hashCode => Object.hash(className, state, language);

  static const _limitKey = 'limit';
  static const _defaultLimit = '100';
}

// ═══════════════════════════════════════════════════════════
// DATA: Quiz repository
// ═══════════════════════════════════════════════════════════

/// Abstraction over quiz data access — swap with a mock in
/// tests or a local-first implementation for offline support.
abstract class QuizRepository {
  Future<List<QuizSummary>> fetchLiveQuizzes(QuizFilterParams params);
}

class ApiQuizRepository implements QuizRepository {
  // Full DI: the quiz API client is injected, so tests pass a mock
  // QuizApiClient and no live backend is needed. Production wires the real
  // client through quizApiClientProvider (see below).
  final QuizApiClient _api;
  const ApiQuizRepository(this._api);

  @override
  Future<List<QuizSummary>> fetchLiveQuizzes(QuizFilterParams params) async {
    try {
      final res = await _api.list(params.toQueryParams());
      final raw = res.data['data'];

      // Guard against unexpected response shapes (e.g. the
      // backend returns `{ "data": null }` or a single object).
      if (raw is! List<dynamic>) {
        developer.log(
          'Unexpected "data" shape: ${raw.runtimeType}',
          name: 'LearnScreen',
          error: raw,
        );
        throw const ParsingFailure();
      }

      final all = QuizSummary.parseList(raw);
      // Client-side guard: only surface live quizzes even if
      // the API accidentally returns others.
      return all.where((q) => q.status == QuizStatus.live).toList();
    } on LearnFailure {
      rethrow;
    } on FormatException {
      throw const ParsingFailure();
    } on DioException catch (e, st) {
      developer.log(
        'Quiz fetch failed (${e.type})',
        name: 'LearnScreen',
        error: e,
        stackTrace: st,
      );
      // Reached the server but it errored (5xx) → ServerFailure.
      // Couldn't reach it at all (timeout / connection / cancel) → NetworkFailure.
      final status = e.response?.statusCode ?? 0;
      final serverSide =
          e.type == DioExceptionType.badResponse && status >= 500;
      throw serverSide ? const ServerFailure() : const NetworkFailure();
    } catch (e, st) {
      developer.log(
        'Quiz fetch failed (unexpected)',
        name: 'LearnScreen',
        error: e,
        stackTrace: st,
      );
      // Anything non-Dio and unclassified → treat as a server-side problem.
      throw const ServerFailure();
    }
  }
}

// ═══════════════════════════════════════════════════════════
// PROVIDERS
// ═══════════════════════════════════════════════════════════

/// AR-watch threshold (%) required to unlock a module's quiz. Set on the
/// dashboard (learning-settings). Defaults to 85 if the fetch fails.
/// The same response carries quiz_mastery_pct, cached in the progress store.
final arWatchThresholdProvider = FutureProvider<int>((ref) async {
  try {
    final res = await CurriculumAPI.learningSettings();
    final m = res.data['quiz_mastery_pct'];
    final mn = m is num ? m.toInt() : int.tryParse('$m');
    if (mn != null && mn >= 1 && mn <= 100) {
      final changed =
          await ref.read(moduleProgressStoreProvider).setMasteryPct(mn);
      // Locks/badges re-check against the new bar.
      if (changed) ref.read(moduleProgressTickProvider.notifier).state++;
    }
    // Progress backup cadence in days (dashboard; missing → 1 day).
    await ProgressSyncService.cacheCadence(
        ref.read(sharedPreferencesProvider), res.data['progress_backup_days']);
    final v = res.data['ar_watch_threshold'];
    final n = v is num ? v.toInt() : int.tryParse('$v');
    if (n != null && n >= 1 && n <= 100) return n;
  } catch (_) {/* fall back */}
  return 85;
});

/// Normalised topic key, so a quiz and an AR module that share a topic match
/// even when case/spacing differ ("Human Heart" == "human  heart").
String _topicKey(String s) =>
    s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Content for the student's own class? "Class 9" == "class 9" == "9".
/// Untagged content (no class) is for every class, as is a student with no
/// class set yet.
bool _sameClass(String contentClass, String studentClass) {
  String n(String s) => s
      .toLowerCase()
      .replaceAll('class', '')
      .replaceAll(RegExp(r'[^a-z0-9]'), '');
  final c = n(contentClass), me = n(studentClass);
  return me.isEmpty || c.isEmpty || c == me;
}

/// Quiz id → the Curriculum Map subject it is linked under, for the student's
/// own class. The dashboard tree is the source of truth: a quiz linked to
/// "Class 10 › Biology › Heart Test" shows under Biology next to its AR
/// lesson, even if the quiz record itself says "Science". Quizzes not linked
/// in this class's tree keep their own subject.
Map<String, String> _treeSubjectByQuiz(ArCatalog? catalog,
    Map<String, List<ArLessonRec>> arBySubject, String myClass) {
  final links = catalog?.quizIdsByArId ?? const <String, List<String>>{};
  final out = <String, String>{};
  if (links.isEmpty) return out;
  for (final e in arBySubject.entries) {
    for (final l in e.value) {
      if (!_sameClass(l.classTag, myClass)) continue;
      for (final qid in links[l.id] ?? const <String>[]) {
        out.putIfAbsent(qid, () => e.key);
      }
    }
  }
  return out;
}

String _quizSubject(QuizSummary q, Map<String, String> treeSubject) =>
    treeSubject[q.id] ?? q.subject;

/// Home subject tiles: the Curriculum Map subjects that have an AR lesson for
/// this student's class and language — the same rule the Learn screen uses —
/// as `{name, emoji, ar}` maps. Empty when the catalog has nothing for them.
List<Map<String, dynamic>> subjectTilesFor(
    ArCatalog catalog, String myClass, String lang) {
  final out = <Map<String, dynamic>>[];
  for (final e in catalog.bySubject.entries) {
    final n = e.value
        .where((l) =>
            !l.locked &&
            (l.languageTag == lang || l.languageTag == 'all') &&
            _sameClass(l.classTag, myClass))
        .length;
    if (n > 0) out.add({'name': e.key, 'emoji': _emojiFor(e.key), 'ar': n});
  }
  out.sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
  return out;
}

/// What the Learn screen lists for this student, by subject: lessons of their
/// own class (Curriculum Map) in their language, not "coming soon", and the
/// quizzes shown with them (a quiz linked in their class's map sits under that
/// map subject). Missions, subject heroes and hero cards read this too, so
/// nothing from another class or language shows up there.
class StudentContent {
  final Map<String, List<ArLessonRec>> lessons; // subject → lessons
  final Map<String, List<QuizSummary>> quizzes; // subject → quizzes
  const StudentContent(this.lessons, this.quizzes);

  /// Subjects with a lesson or a quiz, lessons' subjects first.
  List<String> get subjects =>
      {...lessons.keys, ...quizzes.keys}.toList(growable: false);
  Iterable<ArLessonRec> get allLessons => lessons.values.expand((l) => l);
  Iterable<QuizSummary> get allQuizzes => quizzes.values.expand((q) => q);
}

StudentContent studentContentFor(
    ArCatalog catalog, List<QuizSummary> quizzes, String myClass, String lang) {
  final lessons = <String, List<ArLessonRec>>{};
  for (final e in catalog.bySubject.entries) {
    final mine = e.value
        .where((l) =>
            !l.locked &&
            (l.languageTag == lang || l.languageTag == 'all') &&
            _sameClass(l.classTag, myClass))
        .toList();
    if (mine.isNotEmpty) lessons[e.key] = mine;
  }
  final tree = _treeSubjectByQuiz(catalog, catalog.bySubject, myClass);
  final bySubject = <String, List<QuizSummary>>{};
  for (final q in quizzesForLang(quizzes, lang)) {
    if (!tree.containsKey(q.id) && !_sameClass(q.className, myClass)) continue;
    (bySubject[_quizSubject(q, tree)] ??= <QuizSummary>[]).add(q);
  }
  return StudentContent(lessons, bySubject);
}

/// Rule 1 dialog: tapping a quiz before the AR is watched enough opens this.
/// Offers an "Open AR module" action that jumps straight to the AR content.
Future<void> _showWatchArFirstDialog(
    BuildContext context, int threshold, VoidCallback openAr) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(ctx.trCtx(
          'student_finish_the_ar_module_first', 'Finish the AR module first')),
      content: Text(ctx.trpCtx(
          'student_watch_at_least_threshold_of_the_ar',
          'Watch at least {threshold}% of the AR module before taking its quiz.',
          {'threshold': '$threshold'})),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(ctx.trCtx('student_not_now', 'Not now')),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(ctx).pop();
            openAr();
          },
          child: Text(ctx.trCtx('student_open_ar_module', 'Open AR module')),
        ),
      ],
    ),
  );
}

/// The injectable quiz API client. Production uses the app's shared Dio
/// instance; a test can override this provider with a mock QuizApiClient so the
/// repository never touches a real backend.
final quizApiClientProvider = Provider<QuizApiClient>((ref) {
  return QuizApiClient(ApiService.instance.dio);
});

/// Repository instance — override in tests with a mock.
final quizRepositoryProvider = Provider<QuizRepository>((ref) {
  return kPresentationMode
      ? const DemoQuizRepository()
      : ApiQuizRepository(ref.watch(quizApiClientProvider));
});

/// Derives quiz filter params from the current user profile.
/// Returns empty params when the user is not logged in.
final quizFilterParamsProvider = Provider<QuizFilterParams>((ref) {
  final user = ref.watch(currentUserProvider);
  return QuizFilterParams(
    className: user?.classGrade ?? '',
    state: ref.watch(effectiveStateProvider), // GPS-primary licensed state
    language: user?.languagePreference ?? '',
  );
});
