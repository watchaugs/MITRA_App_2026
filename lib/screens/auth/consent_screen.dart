// ════════════════════════════════════════════════════════════
// SCREEN A-04: Parental Consent — DPDPA 2023
// Shown ONCE after first login, before home screen.
// Consent flag: SharedPreferences key 'consentGiven'
// Design: follows MITRA design system exactly
// ════════════════════════════════════════════════════════════

import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../constants/colors.dart';
import '../../stores/auth_store.dart';
import '../../widgets/mitra_scaffold.dart';
import '../../services/api_service.dart';
import '../../theme/theme_provider.dart';
import '../../providers/translation_provider.dart';
import '../../providers/consent_i18n.dart';
import '../../services/legal_policy_service.dart';
import 'state_language_map.dart';

import '../../providers/tr_ext.dart';
import '../../constants/pref_keys.dart'; // A5: shared key names
// ── Constants ────────────────────────────────────────────────

abstract class ConsentKeys {
  static const consentGiven = PrefKeys.consentGiven;
  static const consentDate = PrefKeys.consentDate;
  // A grant the server hasn't recorded yet (offline at consent time). Sent
  // later by AuthNotifier.onTerritoryResolved; kept per student by
  // DeviceOwner.
  static const pendingGrant = PrefKeys.consentPendingGrant;
}

abstract class ConsentRoutes {
  static const onboarding = '/onboarding';
}

// ── Data model ───────────────────────────────────────────────

class _DataItem {
  final IconData icon;
  final Color color;
  final String label;

  const _DataItem({
    required this.icon,
    required this.color,
    required this.label,
  });

  _DataItem copyLabel(String newLabel) =>
      _DataItem(icon: icon, color: color, label: newLabel);
}

// ── Static data (no rebuilds, no allocations) ───────────────

const _kCollectionItems = [
  _DataItem(
      icon: Icons.quiz_outlined,
      color: MitraColors.saffron,
      label: 'Quiz scores & attempts'),
  _DataItem(
      icon: Icons.view_in_ar_outlined,
      color: MitraColors.sky,
      label: 'AR session duration & topics viewed'),
  _DataItem(
      icon: Icons.access_time_outlined,
      color: MitraColors.emerald,
      label: 'Time spent learning per subject'),
  _DataItem(
      icon: Icons.phone_android_outlined,
      color: MitraColors.gold,
      label: 'Device type & connectivity (rural/urban)'),
  _DataItem(
      icon: Icons.location_on_outlined,
      color: MitraColors.crimson,
      label: 'State & district (not GPS location)'),
];

const _kReasonItems = [
  _DataItem(
      icon: Icons.trending_up_outlined,
      color: MitraColors.emerald,
      label: 'Track your learning progress'),
  _DataItem(
      icon: Icons.dashboard_outlined,
      color: MitraColors.indigoLight,
      label: 'Anonymised reports to Ministry of Education'),
  _DataItem(
      icon: Icons.security_outlined,
      color: MitraColors.sky,
      label: 'Improve app quality & safety'),
];

// _kRights removed — the rights list now comes from the translation packs
// (i18n.t('consent.right_1..5')). See _RightsSection in the build method.

// ── Consent persistence (isolated, testable) ────────────────

class _ConsentPersistence {
  const _ConsentPersistence();

  Future<bool> saveConsent({String? uid, String? mobileOwner}) async {
    try {
      // 1. Save locally first — no network dependency
      final prefs = await SharedPreferences.getInstance();
      await Future.wait([
        prefs.setBool(ConsentKeys.consentGiven, true),
        if (uid != null) prefs.setString(PrefKeys.consentOwner, uid),
        prefs.setString(
            ConsentKeys.consentDate, DateTime.now().toIso8601String()),
      ]);
      // The published Privacy Policy / Terms versions this consent covers.
      await LegalPolicyService.markAccepted(prefs);

      // 2. Register with backend dashboard (best-effort; retried if it fails)
      if (uid != null) {
        // Verifiable parental consent (DPDPA). Two signals must BOTH hold:
        //  (a) the registered phone was OTP-verified at login, and
        //  (b) that phone belongs to a parent/guardian — i.e. the student's
        //      declared mobile owner is Mother/Father/Other, not "Self".
        final u = FirebaseAuth.instance.currentUser;
        final phoneVerified = (u?.phoneNumber ?? '').isNotEmpty;
        final owner = (mobileOwner ?? '').trim().toLowerCase();
        final isGuardianPhone = owner.isNotEmpty && owner != 'self';
        final verifiedParental = phoneVerified && isGuardianPhone;
        const consents = [
          'data_collection', // mandatory
          'analytics', // optional
          'communications', // optional
        ];
        try {
          await ConsentAPI.grant(uid, consents,
              verifiedParental: verifiedParental);
          await prefs.remove(ConsentKeys.pendingGrant);
        } catch (e) {
          debugPrint('⚠️ ConsentAPI.grant failed: $e — saved, will retry');
          // The server must hold a record of every consent (DPDPA), so keep
          // it and send it the next time the app is online in the home state.
          await prefs.setString(
              ConsentKeys.pendingGrant,
              jsonEncode(
                  {'uid': uid, 'consents': consents, 'vp': verifiedParental}));
        }
      }

      return true;
    } on Exception {
      return false;
    }
  }

  Future<bool> clearConsent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(ConsentKeys.consentGiven);
      return true;
    } on Exception {
      return false;
    }
  }
}

// ── Screen ──────────────────────────────────────────────────

class ConsentScreen extends ConsumerStatefulWidget {
  final String nextRoute;

  const ConsentScreen({super.key, required this.nextRoute});

  @override
  ConsumerState<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends ConsumerState<ConsentScreen> {
  // State
  bool _parentConsent = false;
  bool _termsAccepted = false;
  bool _isSubmitting = false;
  bool _checking = true;
  bool _renewal = false; // a newer published Privacy Policy must be accepted
  String? _errorMessage;

  // Dependency
  final _persistence = const _ConsentPersistence();

  // Gesture recognizers — created once in initState, disposed properly
  // (original code created new instances every build → memory leak)
  late final TapGestureRecognizer _dpdpaTap;
  late final TapGestureRecognizer _termsTap;
  late final TapGestureRecognizer _privacyTap;

  bool get _canProceed => _parentConsent && _termsAccepted && !_isSubmitting;

  @override
  void initState() {
    super.initState();
    _dpdpaTap = TapGestureRecognizer()..onTap = _showDpdpaInfo;
    _termsTap = TapGestureRecognizer()..onTap = _showTerms;
    _privacyTap = TapGestureRecognizer()..onTap = _showPrivacy;
    _checkBackendConsent();
    // DPDPA Rule 3: the consent notice is available in multiple languages, but it
    // OPENS in English by default. The student can switch to Hindi or their
    // state's regional language via the bar.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(consentI18nProvider.notifier).load('en');
    });
  }

  Future<void> _checkBackendConsent() async {
    // A newer Privacy Policy was published: this student must accept it now,
    // whatever is on record for the old version.
    final p = await SharedPreferences.getInstance();
    if (p.getBool(LegalPolicyService.renewKey) ?? false) {
      if (mounted) {
        setState(() {
          _renewal = true;
          _checking = false;
        });
      }
      return;
    }
    try {
      final res = await ConsentAPI.status()
          .timeout(const Duration(seconds: 4)); // never hang
      final consentRequired = res.data['consent_required'] as bool? ?? true;
      if (!consentRequired) {
        // Already on record for this student: remember it on this phone too.
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(ConsentKeys.consentGiven, true);
        final uid = ref.read(currentUserProvider)?.id;
        if (uid != null) await prefs.setString(PrefKeys.consentOwner, uid);
      }
      if (!consentRequired && mounted) {
        context.go(widget.nextRoute);
        return;
      }
    } catch (_) {
      // API unreachable, 401, or timeout — fall back to local
      final prefs = await SharedPreferences.getInstance();
      if ((prefs.getBool(ConsentKeys.consentGiven) ?? false) && mounted) {
        context.go(widget.nextRoute);
        return;
      }
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  void dispose() {
    _dpdpaTap.dispose();
    _termsTap.dispose();
    _privacyTap.dispose();
    super.dispose();
  }

  // ── Navigation callbacks — open the live legal screens ──
  // Routes defined in router.dart: /legal/privacy, /legal/terms.
  // The DPDPA rights are covered inside the privacy screen, so the
  // DPDPA "learn more" opens the same page.

  void _showDpdpaInfo() {
    context.push('/legal/privacy');
  }

  void _showTerms() {
    context.push('/legal/terms');
  }

  void _showPrivacy() {
    context.push('/legal/privacy');
  }

  // ── Actions ──

  Future<void> _acceptAndContinue() async {
    if (!_canProceed) return;

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    final user = ref.read(currentUserProvider);
    final success = await _persistence.saveConsent(
      uid: user?.id,
      mobileOwner: user?.mobileBelongsTo, // Mother/Father/Self/Other → VPC gate
    );

    if (!mounted) return;

    if (success) {
      // Consent saved → learning analytics may start for this student.
      ref.read(authProvider.notifier).onConsentGranted(user?.id);
      context.go(widget.nextRoute);
    } else {
      setState(() {
        _isSubmitting = false;
        _errorMessage = ref.trNow(
            'error_generic', 'Something went wrong. Please try again.');
      });
    }
  }

  Future<void> _decline() async {
    if (_isSubmitting) return;

    setState(() => _isSubmitting = true);

    await _persistence.clearConsent();
    ref.read(authProvider.notifier).logout();

    if (!mounted) return;
    context.go(ConsentRoutes.onboarding);
  }

  // ── Checkbox handlers ──

  void _onParentConsentChanged(bool? value) {
    if (value == null || _isSubmitting) return;
    setState(() => _parentConsent = value);
  }

  void _onTermsConsentChanged(bool? value) {
    if (value == null || _isSubmitting) return;
    setState(() => _termsAccepted = value);
  }

  // ── Build ──

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(consentI18nProvider);
    if (_checking) {
      return const MitraScaffold(
        body: Center(
          child: CircularProgressIndicator(color: MitraColors.saffron),
        ),
      );
    }

    return MitraScaffold(
      body: SafeArea(
        child: Column(
          children: [
            const _Header(),
            if (_renewal)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: MitraColors.saffron.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: MitraColors.saffron.withValues(alpha: 0.4)),
                ),
                child: Text(
                  ref.trNow('consent_policy_updated',
                      'Our Privacy Policy has been updated. Please read it and accept again to continue.'),
                  style: const TextStyle(fontFamily: 'Mukta', fontSize: 13),
                ),
              ),
            // DPDPA Rule 3: the consent notice must be available in the user's
            // language. This selector switches the app language pack
            // (English / हिंदी / ગુજરાતી). The consent BODY text below is still
            // English — supply counsel-approved Hindi/Gujarati strings to fully
            // localise it (see the delivery note).
            _ConsentLanguageBar(
              current: i18n.langCode,
              // English + Hindi + the detected state's language (de-duplicated).
              langs: _consentBarLangs(
                  ref.read(currentUserProvider)?.assignedState),
              onPick: (code) {
                // Switch the consent notice language…
                ref.read(consentI18nProvider.notifier).load(code);
                // …and the rest of the app UI if a full pack exists for it.
                ref.read(translationProvider.notifier).loadLanguagePack(code);
              },
            ),
            Expanded(
              child: SingleChildScrollView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _GlassSection(
                      title: i18n.t('consent.collect_title'),
                      items: [
                        _kCollectionItems[0]
                            .copyLabel(i18n.t('consent.collect_1')),
                        _kCollectionItems[1]
                            .copyLabel(i18n.t('consent.collect_2')),
                        _kCollectionItems[2]
                            .copyLabel(i18n.t('consent.collect_3')),
                        _kCollectionItems[3]
                            .copyLabel(i18n.t('consent.collect_4')),
                        _kCollectionItems[4]
                            .copyLabel(i18n.t('consent.collect_5')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _GlassSection(
                      title: i18n.t('consent.reason_title'),
                      items: [
                        _kReasonItems[0].copyLabel(i18n.t('consent.reason_1')),
                        _kReasonItems[1].copyLabel(i18n.t('consent.reason_2')),
                        _kReasonItems[2].copyLabel(i18n.t('consent.reason_3')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _RightsSection(rights: [
                      i18n.t('consent.right_1'),
                      i18n.t('consent.right_2'),
                      i18n.t('consent.right_3'),
                      i18n.t('consent.right_4'),
                      i18n.t('consent.right_5'),
                    ]),
                    const SizedBox(height: 20),

                    _ConsentCheckbox(
                      value: _parentConsent,
                      onChanged: _onParentConsentChanged,
                      child: RichText(
                        text: TextSpan(
                          style: const TextStyle(
                            fontFamily: 'Mukta',
                            fontSize: 13,
                            color: MitraColors.textSecondary,
                            height: 1.5,
                          ),
                          children: [
                            TextSpan(text: i18n.t('consent.parent_pre')),
                            TextSpan(
                              text: i18n.t('consent.parent_link'),
                              style: const TextStyle(
                                color: MitraColors.saffron,
                                fontWeight: FontWeight.w600,
                                decoration: TextDecoration.underline,
                                decorationColor: MitraColors.saffron,
                              ),
                              recognizer: _dpdpaTap,
                            ),
                            const TextSpan(text: '.'),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 10),

                    _ConsentCheckbox(
                      value: _termsAccepted,
                      onChanged: _onTermsConsentChanged,
                      child: RichText(
                        text: TextSpan(
                          style: const TextStyle(
                            fontFamily: 'Mukta',
                            fontSize: 13,
                            color: MitraColors.textSecondary,
                            height: 1.5,
                          ),
                          children: [
                            TextSpan(text: i18n.t('consent.terms_pre')),
                            TextSpan(
                              text: i18n.t('consent.terms_link'),
                              style: const TextStyle(
                                color: MitraColors.saffron,
                                fontWeight: FontWeight.w600,
                                decoration: TextDecoration.underline,
                                decorationColor: MitraColors.saffron,
                              ),
                              recognizer: _termsTap,
                            ),
                            TextSpan(text: i18n.t('consent.terms_and')),
                            TextSpan(
                              text: i18n.t('consent.privacy_link'),
                              style: const TextStyle(
                                color: MitraColors.saffron,
                                fontWeight: FontWeight.w600,
                                decoration: TextDecoration.underline,
                                decorationColor: MitraColors.saffron,
                              ),
                              recognizer: _privacyTap,
                            ),
                            const TextSpan(text: '.'),
                          ],
                        ),
                      ),
                    ),

                    // Error banner (only when present)
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 12),
                      _ErrorBanner(message: _errorMessage!),
                    ],

                    const SizedBox(height: 28),
                    _PrimaryActionButton(
                      enabled: _canProceed,
                      isLoading: _isSubmitting,
                      onPressed: _acceptAndContinue,
                    ),
                    const SizedBox(height: 12),
                    _GhostButton(
                      enabled: !_isSubmitting,
                      onPressed: _decline,
                      label: i18n.t('consent.decline'),
                    ),
                    const SizedBox(height: 8),
                    const _DeclineHint(),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════
// Sub-widgets — each owns one visual section
// ════════════════════════════════════════════════════════════

/// Top header with shield icon, title, and MoE badge.
class _Header extends ConsumerWidget {
  const _Header();

  static const _headerBg = Color(0x14FFFFFF); // 0.08 opacity
  static const _borderColor = Color(0x26FFFFFF); // 0.15 opacity

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      decoration: const BoxDecoration(
        color: _headerBg,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
        border: Border(bottom: BorderSide(color: _borderColor, width: 1.5)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _ShieldIcon(),
              SizedBox(width: 14),
              Expanded(
                child: _TitleColumn(),
              ),
              _MoeBadge(),
            ],
          ),
          SizedBox(height: 14),
          Text(
            context.tr(
                ref,
                'auth_mitra_collects_learning_data_under_t',
                'MITRA collects learning data under the Digital Personal Data '
                    'Protection Act, 2023 (DPDPA). Please read and confirm below '
                    'before continuing.'),
            style: TextStyle(
              fontFamily: 'Mukta',
              fontSize: 13,
              color: MitraColors.textSecondary,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _ShieldIcon extends StatelessWidget {
  const _ShieldIcon();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: MitraColors.saffron.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(MitraRadius.sm),
        border: Border.all(color: MitraColors.saffron.withValues(alpha: 0.4)),
      ),
      alignment: Alignment.center,
      child: const Icon(Icons.shield_outlined,
          color: MitraColors.saffron, size: 24),
    );
  }
}

class _TitleColumn extends ConsumerWidget {
  const _TitleColumn();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(ref, 'auth_data_privacy', 'Data & Privacy'),
          style: TextStyle(
            fontFamily: 'Mukta',
            fontSize: 12,
            letterSpacing: 1.2,
            color: MitraColors.textMuted,
          ),
        ),
        Text(
          context.tr(ref, 'auth_consent_required', 'Consent Required'),
          style: TextStyle(
            fontFamily: 'Baloo2',
            fontWeight: FontWeight.w800,
            fontSize: 26,
            color: MitraColors.textPrimary,
          ),
        ),
      ],
    );
  }
}

class _MoeBadge extends ConsumerWidget {
  const _MoeBadge();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: MitraColors.saffron.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(MitraRadius.pill),
        border: Border.all(color: MitraColors.saffron.withValues(alpha: 0.4)),
      ),
      // Ministry of Education mark: the same in every language, never
      // translated (MT turned it into "मो. ई" / "મોઈ").
      child: Text(
        '🇮🇳  MoE',
        style: TextStyle(
          fontFamily: 'Mukta',
          fontWeight: FontWeight.w600,
          fontSize: 12,
          color: MitraColors.saffron,
        ),
      ),
    );
  }
}

/// Glass card showing a list of data items (collection or reasons).
class _GlassSection extends StatelessWidget {
  final String title;
  final List<_DataItem> items;

  const _GlassSection({required this.title, required this.items});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(MitraSpacing.lg),
      decoration: BoxDecoration(
        color: ThemeHelper.ctxGlassFill(context),
        borderRadius: BorderRadius.circular(MitraRadius.md),
        border: Border.all(color: ThemeHelper.ctxGlassBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: 'Baloo2',
              fontWeight: FontWeight.w700,
              fontSize: 14,
              color: MitraColors.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          ...items.map((item) => _DataRow(item: item)),
        ],
      ),
    );
  }
}

/// Single row: coloured icon + label.
class _DataRow extends ConsumerWidget {
  final _DataItem item;
  const _DataRow({required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: item.color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(MitraRadius.xs),
            ),
            child: Icon(item.icon, color: item.color, size: 15),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              context.trText(ref, item.label),
              style: const TextStyle(
                fontFamily: 'Mukta',
                fontSize: 13,
                color: MitraColors.textSecondary,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Emerald-tinted rights section.
class _RightsSection extends ConsumerWidget {
  final List<String> rights;
  const _RightsSection({required this.rights});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(MitraSpacing.lg),
      decoration: BoxDecoration(
        color: MitraColors.emerald.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(MitraRadius.md),
        border: Border.all(color: MitraColors.emerald.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.verified_user_outlined,
                  color: MitraColors.emerald, size: 16),
              SizedBox(width: 8),
              Text(
                context.tr(ref, 'auth_your_rights_under_dpdpa_2023',
                    'Your Rights under DPDPA 2023'),
                style: TextStyle(
                  fontFamily: 'Baloo2',
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: MitraColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...rights.map((text) => _RightRow(text: text)),
        ],
      ),
    );
  }
}

class _RightRow extends StatelessWidget {
  final String text;
  const _RightRow({required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle_outline,
              color: MitraColors.emerald, size: 14),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontFamily: 'Mukta',
                fontSize: 12,
                color: MitraColors.textMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Animated checkbox container — highlights saffron when checked.
class _ConsentCheckbox extends StatelessWidget {
  final bool value;
  final ValueChanged<bool?> onChanged;
  final Widget child;

  const _ConsentCheckbox({
    required this.value,
    required this.onChanged,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: value
            ? MitraColors.saffron.withValues(alpha: 0.07)
            : ThemeHelper.ctxGlassFill(context, dark: 0.05, light: 0.04),
        borderRadius: BorderRadius.circular(MitraRadius.md),
        border: Border.all(
          color: value
              ? MitraColors.saffron.withValues(alpha: 0.40)
              : ThemeHelper.ctxGlassBorder(context, dark: 0.12, light: 0.10),
          width: 1.5,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: Checkbox(
              value: value,
              onChanged: onChanged,
              activeColor: MitraColors.saffron,
              checkColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(5)),
              side: BorderSide(
                  color: ThemeHelper.ctxGlassBorder(context,
                      dark: 0.3, light: 0.25),
                  width: 1.5),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// Saffron pill — primary CTA.
class _PrimaryActionButton extends ConsumerWidget {
  final bool enabled;
  final bool isLoading;
  final VoidCallback onPressed;

  const _PrimaryActionButton({
    required this.enabled,
    required this.isLoading,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SizedBox(
      width: double.infinity,
      height: 54,
      child: ElevatedButton(
        onPressed: enabled ? onPressed : null,
        style: ElevatedButton.styleFrom(
          backgroundColor: MitraColors.saffron,
          disabledBackgroundColor: MitraColors.saffron.withValues(alpha: 0.30),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(MitraRadius.pill),
          ),
          elevation: 0,
          textStyle: const TextStyle(
            fontFamily: 'Baloo2',
            fontWeight: FontWeight.w700,
            fontSize: 16,
          ),
        ),
        child: isLoading
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                    color: Colors.white, strokeWidth: 2.5),
              )
            : Text(
                context.tr(ref, 'auth_i_agree_continue_to_mitra',
                    'I Agree — Continue to MITRA'),
                style: TextStyle(color: Colors.white),
              ),
      ),
    );
  }
}

/// Outlined ghost button — decline action.
class _GhostButton extends StatelessWidget {
  final bool enabled;
  final VoidCallback onPressed;
  final String label;

  const _GhostButton({
    required this.enabled,
    required this.onPressed,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: TextButton(
        onPressed: enabled ? onPressed : null,
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(MitraRadius.pill),
            side: BorderSide(color: ThemeHelper.ctxGlassBorder(context)),
          ),
        ),
        child: Text(
          label,
          style: const TextStyle(
            fontFamily: 'Mukta',
            fontWeight: FontWeight.w500,
            fontSize: 14,
            color: MitraColors.textMuted,
          ),
        ),
      ),
    );
  }
}

/// Error message shown below checkboxes.
class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: MitraColors.crimson.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(MitraRadius.sm),
        border: Border.all(color: MitraColors.crimson.withValues(alpha: 0.30)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: MitraColors.crimson, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontFamily: 'Mukta',
                fontSize: 13,
                color: MitraColors.crimson,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Small hint text below decline button.
class _DeclineHint extends ConsumerWidget {
  const _DeclineHint();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Center(
      child: Text(
        context.tr(ref, 'auth_declining_will_sign_you_out_you',
            'Declining will sign you out. You can re-consent on next login.'),
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: 'Mukta',
          fontSize: 11,
          color: MitraColors.textMuted,
        ),
      ),
    );
  }
}

// Builds the consent language bar list: English + Hindi + the detected state's
// regional language, de-duplicated (so a Hindi-belt or English state shows just
// the two). Falls back to English + Hindi when the state is unknown.
List<MapEntry<String, String>> _consentBarLangs(String? state) {
  final out = <MapEntry<String, String>>[];
  final seen = <String>{};
  void add(String code) {
    if (seen.contains(code)) return;
    final entry = kConsentLangs.firstWhere(
      (e) => e.key == code,
      orElse: () => const MapEntry('', ''),
    );
    if (entry.key.isEmpty) return;
    seen.add(code);
    out.add(entry);
  }

  add('en'); // always English first
  add('hi'); // then Hindi
  final regional = consentLangForState(state); // state's language (or 'en')
  add(regional); // de-duped if it's en/hi
  return out;
}

// Language selector for the consent notice (DPDPA Rule 3).
class _ConsentLanguageBar extends StatelessWidget {
  final String current;
  final ValueChanged<String> onPick;
  final List<MapEntry<String, String>> langs;
  const _ConsentLanguageBar({
    required this.current,
    required this.onPick,
    required this.langs,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: langs.map((e) {
            final selected = current == e.key;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(e.value),
                selected: selected,
                onSelected: (_) => onPick(e.key),
                selectedColor: MitraColors.saffron.withValues(alpha: 0.25),
                labelStyle: TextStyle(
                  color: selected
                      ? MitraColors.saffron
                      : MitraColors.textSecondary,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
                backgroundColor: MitraColors.bgCard,
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}
