// ═══════════════════════════════════════════════════════════════════════════
// Quiz exit check
//
// While a quiz runs, leaving it (back button, back gesture or ✕) first asks
// "Leave the quiz?". The answers so far are saved, and opening the quiz again
// continues where the student left off (services/quiz_resume.dart).
// The quiz screen turns this on and off; the app-wide back handler
// (back_button_dispatcher.dart) reads it, because it pops the root navigator
// directly and would otherwise skip the quiz screen's PopScope.
// ═══════════════════════════════════════════════════════════════════════════

class QuizExitLock {
  QuizExitLock._();

  /// True while a quiz is in progress.
  static bool active = false;

  /// Asks "Leave the quiz?" (set by the open quiz screen; null when off).
  static void Function()? onBlocked;
}