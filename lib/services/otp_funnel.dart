// ═══════════════════════════════════════════════════════════════════════════
// Anonymous sign-in (OTP) step counts for the dashboard's sign-in funnel.
//
// Sends only the step name (and a short reason for a failure), e.g.
// "code_sent" or "verify_failed / wrong_code". No phone number, no device or
// user id: the server adds 1 to that day's counter. Part of sign-in, so it
// runs before consent and outside the home-state rule, like sign-in itself.
// Fire-and-forget: a failed send never slows or blocks signing in.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:async';

import 'http_clients.dart';

abstract class OtpFunnel {
  static void step(String step, {String? reason}) {
    try {
      unawaited(HttpClients.plainApi()
          .post('/api/public/otp-step', data: {
            'step': step,
            if (reason != null && reason.isNotEmpty) 'reason': reason,
          })
          .timeout(const Duration(seconds: 5))
          .then((_) {}, onError: (_) {}));
    } catch (_) {/* never in the way of sign-in */}
  }

  /// Firebase error code → a short failure reason.
  static String reasonOf(Object e) {
    final code = (e is Exception) ? e.toString() : '';
    if (code.contains('invalid-verification-code')) return 'wrong_code';
    if (code.contains('session-expired') || code.contains('code-expired')) return 'expired';
    if (code.contains('too-many-requests')) return 'too_many';
    if (code.contains('network-request-failed')) return 'network';
    if (code.contains('quota-exceeded')) return 'quota';
    if (code.contains('invalid-phone-number')) return 'bad_number';
    return 'other';
  }
}