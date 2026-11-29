// ═══════════════════════════════════════════════════════════════════════════
// Published Privacy Policy / Terms of Service (dashboard: Legal & Compliance →
// Policies). Read straight from Firestore `legal_published` — public, no
// Cloud Run call, and Firestore's offline cache keeps the last copy on the
// phone. Nothing published yet → callers use the built-in text
// (config/legal_config.dart).
//
// Consent rules (DPDP Act 2023, s.5–6):
//  • A new published Privacy Policy version → the student accepts again
//    (also on the very first publish: earlier consent was given to the
//    built-in text, not to the published policy).
//  • A new Terms version → a one-time notice only.
// The accepted version is kept on this phone; the server also records the
// version in force with each consent (consent_records.policy_version).
// ═══════════════════════════════════════════════════════════════════════════
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../constants/pref_keys.dart'; // A5: shared key names

class PublishedPolicy {
  final String doc;
  final int version;
  final String lang; // language actually shown (falls back to 'en')
  final String text;
  final String externalUrl;
  final List<String> languages;
  final DateTime? publishedAt;
  const PublishedPolicy({
    required this.doc,
    required this.version,
    required this.lang,
    required this.text,
    required this.externalUrl,
    required this.languages,
    this.publishedAt,
  });
}

/// What the start-up / resume check found.
class PolicyCheck {
  final bool renewConsent; // a newer Privacy Policy must be accepted
  final int termsNoticeVersion; // > 0 → show the one-time Terms notice
  const PolicyCheck({this.renewConsent = false, this.termsNoticeVersion = 0});
}

abstract class LegalPolicyService {
  // SharedPreferences keys (per phone; consentOwner ties them to one student —
  // a different student on the phone gives their own consent anyway).
  static const acceptedPrivacyKey = PrefKeys.consentPolicyVersion;
  static const termsSeenKey = PrefKeys.termsSeenVersion;
  static const renewKey = PrefKeys.consentRenewal;

  static DocumentReference<Map<String, dynamic>> _ref(String doc) =>
      FirebaseFirestore.instance.collection('legal_published').doc(doc);

  /// Server first (short wait), then the phone's cached copy.
  static Future<DocumentSnapshot<Map<String, dynamic>>?> _get(
      DocumentReference<Map<String, dynamic>> ref) async {
    try {
      return await ref.get().timeout(const Duration(seconds: 6));
    } catch (_) {
      try {
        return await ref.get(const GetOptions(source: Source.cache));
      } catch (_) {
        return null; // never read on this phone and offline
      }
    }
  }

  /// Published version number; 0 = nothing published (or never readable).
  static Future<int> publishedVersion(String doc) async {
    final s = await _get(_ref(doc));
    if (s == null || !s.exists) return 0;
    return (s.data()?['version'] as num?)?.toInt() ?? 0;
  }

  /// The published text in [lang], or English when that language isn't
  /// published. null → nothing published: show the built-in text.
  static Future<PublishedPolicy?> load(String doc, String lang) async {
    final meta = await _get(_ref(doc));
    if (meta == null || !meta.exists) return null;
    final m = meta.data() ?? const {};
    final langs =
        ((m['languages'] as List?) ?? const ['en']).map((e) => '$e').toList();
    final use = langs.contains(lang) ? lang : 'en';
    final body = await _get(_ref(doc).collection('langs').doc(use));
    final text = (body?.data()?['text'] as String?) ?? '';
    if (text.trim().isEmpty) return null;
    final ts = m['published_at'];
    return PublishedPolicy(
      doc: doc,
      version: (m['version'] as num?)?.toInt() ?? 0,
      lang: use,
      text: text,
      externalUrl: (m['external_url'] as String?) ?? '',
      languages: langs,
      publishedAt: ts is Timestamp ? ts.toDate() : null,
    );
  }

  /// After sign-in and when the app comes back to the foreground (students
  /// who have already consented). A newer Privacy Policy clears the saved
  /// consent and marks it for renewal (the router then opens /consent).
  static Future<PolicyCheck> check(SharedPreferences prefs) async {
    if (!(prefs.getBool(PrefKeys.consentGiven) ?? false)) {
      return const PolicyCheck(); // consent screen comes anyway
    }
    final results = await Future.wait(
        [publishedVersion('privacy'), publishedVersion('terms')]);
    return apply(prefs, results[0], results[1]);
  }

  /// The rule itself, given the published versions (tested on its own).
  static Future<PolicyCheck> apply(
      SharedPreferences prefs, int privacy, int terms) async {
    if (!(prefs.getBool(PrefKeys.consentGiven) ?? false)) {
      return const PolicyCheck();
    }
    final accepted = prefs.getInt(acceptedPrivacyKey) ?? 0;
    var renew = false;
    if (privacy > accepted) {
      await prefs.setBool(renewKey, true);
      await prefs.remove(PrefKeys.consentGiven);
      renew = true;
    }
    final seen = prefs.getInt(termsSeenKey) ?? 0;
    return PolicyCheck(
      renewConsent: renew,
      termsNoticeVersion: (!renew && terms > seen) ? terms : 0,
    );
  }

  /// Called when the student accepts on the consent screen: remembers the
  /// versions they accepted (the consent covers the current Terms too).
  static Future<void> markAccepted(SharedPreferences prefs) async {
    final results = await Future.wait(
        [publishedVersion('privacy'), publishedVersion('terms')]);
    await prefs.setInt(acceptedPrivacyKey, results[0]);
    await prefs.setInt(termsSeenKey, results[1]);
    await prefs.remove(renewKey);
  }

  static Future<void> markTermsSeen(SharedPreferences prefs, int v) =>
      prefs.setInt(termsSeenKey, v);
}
