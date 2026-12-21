// ═══════════════════════════════════════════════════════════════════════════
// Half-done quizzes
//
// A student may leave a quiz midway (back, back gesture or ✕, after a
// "Leave the quiz?" check). The answers given so far are saved on the phone
// after every answer (quiz_screen.dart). Opening the quiz again continues at
// the first unanswered question; answered ones stay as given (one try each).
// A save older than [maxAge] is dropped, so an abandoned quiz starts fresh.
// The Learn list reads the same save to show "Continue · 4/10".
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../constants/pref_keys.dart';

class QuizResume {
  QuizResume._();

  /// A half-done quiz is kept this long after its last saved answer.
  static const maxAge = Duration(days: 7);

  static String keyFor(String quizId) =>
      '${PrefKeys.quizInProgressPrefix}$quizId';

  /// True when a save is too old to resume. Saves made before this rule
  /// carry no time and are kept.
  static bool expired(Map<String, dynamic> saved) {
    final at = (saved['saved_at'] as num?)?.toInt();
    if (at == null) return false;
    return DateTime.now()
            .difference(DateTime.fromMillisecondsSinceEpoch(at)) >
        maxAge;
  }

  /// This student's half-done quiz: how many answered out of how many, or
  /// null (none, finished, another student, or too old). [quizIds] are the
  /// keys it may be saved under (the set key first, then older copy ids).
  static ({int answered, int total})? peek(
      SharedPreferences prefs, List<String> quizIds, String studentId) {
    for (final id in quizIds) {
      final raw = prefs.getString(keyFor(id));
      if (raw == null) continue;
      try {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        final answers = (m['answers'] as List?) ?? const [];
        final total = (m['n'] as num?)?.toInt() ?? answers.length;
        if (m['student'] != studentId || expired(m) || total <= 0) {
          return null;
        }
        var answered = 0;
        while (answered < answers.length && answers[answered] is int) {
          answered++;
        }
        if (answered == 0 || answered >= total) return null;
        return (answered: answered, total: total);
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}
