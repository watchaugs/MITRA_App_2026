// Phase 4: the consent-renewal rule (LegalPolicyService.apply), without Firestore.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mitra_student/services/legal_policy_service.dart';

Future<PolicyCheck> decide(SharedPreferences p, int privacy, int terms) =>
    LegalPolicyService.apply(p, privacy, terms);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('nothing published → no renewal, no notice', () async {
    SharedPreferences.setMockInitialValues({'consentGiven': true});
    final p = await SharedPreferences.getInstance();
    final r = await decide(p, 0, 0);
    expect(r.renewConsent, false);
    expect(r.termsNoticeVersion, 0);
  });

  test('first Privacy Policy publish → students who consented before accept again', () async {
    SharedPreferences.setMockInitialValues({'consentGiven': true});
    final p = await SharedPreferences.getInstance();
    final r = await decide(p, 1, 0);
    expect(r.renewConsent, true);
    expect(p.getBool('consentGiven'), null);
    expect(p.getBool(LegalPolicyService.renewKey), true);
  });

  test('already accepted this version → nothing', () async {
    SharedPreferences.setMockInitialValues(
        {'consentGiven': true, LegalPolicyService.acceptedPrivacyKey: 2});
    final p = await SharedPreferences.getInstance();
    expect((await decide(p, 2, 0)).renewConsent, false);
  });

  test('new Terms only → one-time notice, consent kept', () async {
    SharedPreferences.setMockInitialValues({
      'consentGiven': true,
      LegalPolicyService.acceptedPrivacyKey: 1,
      LegalPolicyService.termsSeenKey: 1,
    });
    final p = await SharedPreferences.getInstance();
    final r = await decide(p, 1, 2);
    expect(r.renewConsent, false);
    expect(r.termsNoticeVersion, 2);
    expect(p.getBool('consentGiven'), true);
  });

  test('not consented yet → the consent screen comes anyway', () async {
    final p = await SharedPreferences.getInstance();
    expect((await decide(p, 3, 3)).renewConsent, false);
  });
}
