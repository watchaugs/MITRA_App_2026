// ═══════════════════════════════════════════════════════════════════════════
// SharedPreferences key names used by more than one file (A5).
//
// A key written in one file and read in another must be spelled the same in
// both; naming it once here means a typo is a compile error, not a silent
// "not found". Keys used by a single file stay next to their code.
//
// Per-student keys (saved and restored per student on a shared phone by
// stores/device_owner.dart): consentGiven, consentDate, consentPendingGrant,
// consentWithdrawn, classLockedAt, appLang — plus every mp_* and fun_* key.
// ═══════════════════════════════════════════════════════════════════════════

abstract class PrefKeys {
  // Consent (DPDP)
  static const consentGiven = 'consentGiven';
  static const consentOwner =
      'consentOwner'; // which student the flag belongs to
  static const consentDate = 'consentDate';
  static const consentPendingGrant =
      'consentPendingGrant'; // not yet on the server
  static const consentWithdrawn = 'consentWithdrawn';

  // Published policies (services/legal_policy_service.dart)
  static const consentRenewal =
      'consentRenewal'; // a newer Privacy Policy to accept
  static const consentPolicyVersion =
      'consentPolicyVersion'; // version accepted
  static const termsSeenVersion = 'termsSeenVersion'; // Terms notice shown for

  // Sign-in flow and profile
  static const onboardingComplete = 'onboardingComplete';
  static const classLockedAt = 'classLockedAt';
  static const appLang = 'app_lang';
  // Quiz in progress: + quiz id → answers given so far (resume, no retries).
  static const quizInProgressPrefix = 'quizInProgress_';
}
