// ═══════════════════════════════════════════════════════════════════════════
// Quiz exit lock
//
// Once a quiz starts, the student can't leave it (back button, back gesture
// or ✕) until every question is answered. This stops opening a quiz, seeing
// the first question, leaving and trying again until the answer is right.
// The quiz screen turns the lock on and off; the app-wide back handler
// (back_button_dispatcher.dart) reads it, because it pops the root navigator
// directly and would otherwise skip the quiz screen's PopScope.
// ═══════════════════════════════════════════════════════════════════════════

class QuizExitLock {
  QuizExitLock._();

  /// True while a quiz is in progress.
  static bool active = false;

  /// Shows the rule (set by the open quiz screen; null when unlocked).
  static void Function()? onBlocked;
}