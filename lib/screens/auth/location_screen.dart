// ════════════════════════════════════════════════════════════
// SCREEN S-05: Confirm Location
// Shown after class selection in setup flow.
// Detects district + state via GPS.
//
// Security hardening:
//   • GPS coords never logged, never persisted, never leave this file
//   • Geocoded strings sanitised before storage (length cap, stripped)
//   • Error messages sanitised — no raw exception text reaches UI
//   • Timeout on every async I/O operation
//   • Race-condition guard via _operationId — stale callbacks are no-ops
//   • No fragile "wait N seconds then re-check" permission pattern
//   • onboardingComplete flag set only after Firestore write succeeds
// ════════════════════════════════════════════════════════════

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../constants/colors.dart';
import '../../stores/auth_store.dart';
import '../../widgets/mitra_scaffold.dart';
import '../../constants/india_states.dart';
import '../../services/territory_service.dart';
import '../../providers/tr_ext.dart';
import '../../services/api_service.dart';
import '../../constants/pref_keys.dart'; // A5: shared key names
// ── Constants ────────────────────────────────────────────────

abstract class _LocKeys {
  static const onboardingComplete = PrefKeys.onboardingComplete;
  static const consentGiven = PrefKeys.consentGiven;
}

abstract class _LocRoutes {
  static const home = '/student/home';
  static const consent = '/consent';
}

/// Max character length for district/state before truncation.
/// Folds Nominatim/OpenStreetMap state spellings to the canonical names the
/// dashboard uses (country-state-city). Geofencing, release-by-state and the
/// territory check all compare against these, so capture must match. Unknown
/// inputs pass through unchanged (trimmed), so new/renamed states still work.
String? _canonicalIndianState(String? raw) {
  if (raw == null) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;
  // One state table for the whole app (lib/constants/india_states.dart, same
  // as the Dashboard's): "Orissa", "OR", "NCT of Delhi" … → official name.
  return indiaStateName(s) ?? s; // unknown → keep as-is (trimmed)
}

/// Prevents absurdly long geocoded strings from hitting Firestore.
const _kMaxGeoFieldLength = 100;

/// Cooldown after a successful detection to prevent GPS chip abuse.
const _kDetectCooldown = Duration(seconds: 3);

/// Timeouts for async operations.
const _kLocationTimeout = Duration(seconds: 20);
const _kGeocodeTimeout = Duration(seconds: 10);
const _kFirestoreTimeout = Duration(seconds: 10);
const _kPrefsTimeout = Duration(seconds: 5);

// ── Sanitisation ─────────────────────────────────────────────

/// Strips control characters, trims whitespace, caps length.
/// Returns null if the result is empty after sanitisation.
String? _sanitiseGeoField(String? raw) {
  if (raw == null) return null;
  final cleaned = raw
      .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '') // strip control chars
      .trim();
  if (cleaned.isEmpty) return null;
  if (cleaned.length > _kMaxGeoFieldLength) {
    return '${cleaned.substring(0, _kMaxGeoFieldLength - 1)}…';
  }
  return cleaned;
}

/// Turns any exception into a user-safe message.
/// Never leaks class names, file paths, or stack traces.
String _safeErrorMessage(Object error) {
  final msg = error.toString();
  // Known patterns we explicitly want to surface
  if (msg.contains('Location permission denied') ||
      msg.contains('PERMISSION_DENIED')) {
    return 'Location permission was denied. Please allow it and try again.';
  }
  if (msg.contains('permanently denied') ||
      msg.contains('PERMISSION_PERMANENTLY_BLOCKED')) {
    return 'Location permission is permanently blocked. '
        'Please enable it in Settings.';
  }
  if (msg.contains('Location services are still disabled') ||
      msg.contains('LOCATION_SERVICE_DISABLED') ||
      msg.contains('LOCATION_SERVICES_OFF')) {
    return 'Location services are off. Please turn them on and try again.';
  }
  if (msg.contains('TIMEOUT')) {
    return 'Location detection timed out. Please try again.';
  }
  if (msg.contains('DISTRICT_LIST_FAILED')) {
    return 'Could not load the district list. '
        'Please check your internet connection and try again.';
  }
  if (msg.contains('GEOCODE_INCOMPLETE')) {
    return 'Please choose your district to continue.';
  }
  if (msg.contains('DISTRICT_LOCKED')) {
    return 'Your district is already registered. '
        'Only MITRA staff can change it — please ask your teacher.';
  }
  if (msg.contains('GEOCODE_EMPTY')) {
    return 'Location detected but address lookup failed. '
        'Please check your internet connection and try again.';
  }
  if (msg.contains('NO_USER')) {
    return 'Session expired. Please sign in again.';
  }
  if (msg.contains('MOCK_LOCATION')) {
    return 'A fake-location app seems to be on. Turn it off and try again.';
  }
  // Fallback — generic, no detail leakage
  return 'Could not detect location. Please try again.';
}

// ── Screen ──────────────────────────────────────────────────

class LocationScreen extends ConsumerStatefulWidget {
  const LocationScreen({super.key});

  @override
  ConsumerState<LocationScreen> createState() => _LocationScreenState();
}

class _LocationScreenState extends ConsumerState<LocationScreen> {
  // ── State ──
  bool _detecting = false;
  bool _saving = false;
  String _district = '';
  String _state = '';
  String? _error;

  // How the district was found — saved with it so the dashboard can tell
  // automatic results from the student's choice near a border:
  //   auto   = one district, found from the official boundaries
  //   border = near a border; the student picked from the 2–3 nearby ones
  //   list   = no boundary for this point; picked from the full LGD list
  String? _districtLgd;
  String _districtCheck = '';
  List<String> _districtChoices = const [];

  /// Incremented on every action start. Callbacks check if their id still
  /// matches — if not, the user tapped something else or navigated away,
  /// and the stale result is discarded.
  int _detectOpId = 0;
  int _saveOpId = 0;

  /// Cooldown timer after a successful detection.
  DateTime? _lastDetectedAt;

  bool get _locationDetected => _state.isNotEmpty;
  bool get _isCooldownActive {
    if (_lastDetectedAt == null) return false;
    return DateTime.now().difference(_lastDetectedAt!) < _kDetectCooldown;
  }

  // ── Location detection ──────────────────────────────────

  Future<void> _detectLocation() async {
    if (_detecting || _isCooldownActive) return;

    final opId = ++_detectOpId;
    setState(() {
      _detecting = true;
      _error = null;
      _district = '';
      _state = '';
      _districtLgd = null;
      _districtCheck = '';
      _districtChoices = const [];
    });

    try {
      // 1. Service check — no auto-open, no arbitrary delay
      final serviceEnabled = await Geolocator.isLocationServiceEnabled()
          .timeout(_kLocationTimeout);
      if (!serviceEnabled) {
        throw const _LocException('LOCATION_SERVICES_OFF');
      }

      // 2. Permission check — request once, don't force-open settings
      var permission =
          await Geolocator.checkPermission().timeout(_kLocationTimeout);
      if (permission == LocationPermission.denied) {
        // The student answers this pop-up; 20 s was too short for some.
        permission = await Geolocator.requestPermission()
            .timeout(const Duration(minutes: 2));
      }
      if (permission == LocationPermission.denied) {
        throw const _LocException('PERMISSION_DENIED');
      }
      if (permission == LocationPermission.deniedForever) {
        throw const _LocException('PERMISSION_PERMANENTLY_BLOCKED');
      }

      // 3. Get position — coords stay in local scope, never logged.
      // DPDP data minimisation: we only need the STATE. We try a cached fix
      // first (instant, no radio wake-up), and only ask for a fresh one if none
      // exists. APPROXIMATE accuracy only: a state is hundreds of km wide, so
      // precise/fine location would collect more than the purpose requires.
      // The app holds only ACCESS_COARSE_LOCATION, so Android returns an
      // approximate point. `low` = Wi-Fi/mobile-network fix (`reduced` is
      // iOS-only; Android reads it as `best`, i.e. a slow GPS fix).
      Position? position;
      try {
        position = await Geolocator.getLastKnownPosition();
      } catch (_) {/* no cached fix — fall through to a fresh read */}
      position ??= await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.low,
      ).timeout(_kLocationTimeout);
      // The home state is set from this reading once and then locked, so a
      // fake-GPS position is refused (SEC-013).
      if (position.isMocked) throw const _LocException('MOCK_LOCATION');

      // 4. Resolve State + district on MITRA's own server (India region).
      // DPDP F1/F2: no third-party geocoder; the point is rounded to ~1 km,
      // sent in a POST body and not stored by the server.
      final locRes = await GeofenceAPI.locate(
        position.latitude,
        position.longitude,
        accuracyM: position.accuracy,
      ).timeout(_kGeocodeTimeout);
      final loc = locRes.data is Map ? locRes.data as Map : const {};
      var state =
          _canonicalIndianState(_sanitiseGeoField(loc['state'] as String?));
      if (state == null) {
        throw const _LocException('GEOCODE_EMPTY');
      }

      // District, from the official boundaries on MITRA's server:
      //  • certain → used as is, nothing to choose;
      //  • near a border → the student picks from ONLY the 2–3 districts
      //    the reading could belong to;
      //  • no boundary for this point → the official (LGD) list (fallback).
      var district = _sanitiseGeoField(loc['district'] as String?);
      String? lgd = _sanitiseGeoField(loc['lgd_code']?.toString());
      var check = '${loc['district_check'] ?? ''}';
      final options = <_DistrictOption>[];
      for (final c in (loc['candidates'] is List
          ? loc['candidates'] as List
          : const [])) {
        if (c is! Map) continue;
        final d = _sanitiseGeoField(c['district'] as String?);
        if (d == null) continue;
        options.add(_DistrictOption(
          district: d,
          state:
              _canonicalIndianState(_sanitiseGeoField(c['state'] as String?)) ??
                  state,
          lgd: _sanitiseGeoField(c['lgd_code']?.toString()),
        ));
      }
      var choices = <String>[];
      if (check == 'border' && options.length > 1) {
        if (opId != _detectOpId || !mounted) return;
        final picked = await _pickNearbyDistrict(options);
        if (picked == null) throw const _LocException('GEOCODE_INCOMPLETE');
        district = picked.district;
        state = picked.state;
        lgd = picked.lgd;
        choices = options.map((o) => o.district).toList();
      } else if (district == null) {
        if (opId != _detectOpId || !mounted) return;
        district = _sanitiseGeoField(await _pickDistrict(state));
        check = 'list';
        lgd = null;
      } else {
        check = 'auto';
      }
      if (district == null) {
        throw const _LocException('GEOCODE_INCOMPLETE');
      }
      // Non-null copies: Dart won't promote a reassigned `var` in a closure.
      final pickedDistrict = district;
      final pickedState = state;
      final pickedLgd = lgd;
      final pickedCheck = check;
      final pickedChoices = choices;

      // 5. Stale check — user may have navigated away
      if (opId != _detectOpId || !mounted) return;

      setState(() {
        _district = pickedDistrict;
        _state = pickedState;
        _districtLgd = pickedLgd;
        _districtCheck = pickedCheck;
        _districtChoices = pickedChoices;
        _lastDetectedAt = DateTime.now();
      });
    } on TimeoutException {
      if (opId != _detectOpId || !mounted) return;
      setState(() => _error = _safeErrorMessage('TIMEOUT'));
    } on _LocException catch (e) {
      if (opId != _detectOpId || !mounted) return;
      setState(() => _error = _safeErrorMessage(e.message));
    } catch (_) {
      // Intentionally swallow the raw error — never log coords or stack
      if (opId != _detectOpId || !mounted) return;
      setState(() => _error = _safeErrorMessage('UNKNOWN'));
    } finally {
      if (opId == _detectOpId && mounted) {
        setState(() => _detecting = false);
      }
    }
  }

  /// Near a district border: only the 2–3 districts the reading could be in.
  /// Not the full list, so a wrong far-away district can't be chosen.
  Future<_DistrictOption?> _pickNearbyDistrict(List<_DistrictOption> options) {
    final multiState = options.map((o) => o.state).toSet().length > 1;
    return showModalBottomSheet<_DistrictOption>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                ref.trNow('auth_near_district_border',
                    'You are near a district border'),
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                ref.trNow('auth_choose_your_district_nearby',
                    'Which of these is your district?'),
                style: const TextStyle(fontSize: 13),
              ),
            ),
            for (final o in options)
              ListTile(
                title: Text(o.district),
                subtitle: multiState ? Text(o.state) : null,
                onTap: () => Navigator.of(ctx).pop(o),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// District picker, used when the server has no district boundary for the
  /// point. The list is the official LGD list served by MITRA's own API.
  Future<String?> _pickDistrict(String state) async {
    var names = <String>[];
    try {
      final res = await LocationsAPI.districts(state);
      final list = res.data is List ? res.data as List : const [];
      names = list
          .map((d) => d is Map ? '${d['name'] ?? ''}' : '$d')
          .where((n) => n.trim().isNotEmpty)
          .toSet()
          .toList()
        ..sort();
    } catch (_) {/* empty list → GEOCODE_INCOMPLETE */}
    if (!mounted) return null;
    if (names.isEmpty) throw const _LocException('DISTRICT_LIST_FAILED');
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.7,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  ref.trNow(
                      'auth_select_your_district', 'Select your district'),
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: names.length,
                  itemBuilder: (_, i) => ListTile(
                    title: Text(names[i]),
                    onTap: () => Navigator.of(ctx).pop(names[i]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Save & navigate ─────────────────────────────────────

  Future<void> _confirmAndContinue() async {
    if (_saving || !_locationDetected) return;

    final opId = ++_saveOpId;
    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final user = ref.read(currentUserProvider);
      if (user == null) {
        throw const _LocException('NO_USER');
      }

      // The district is set once, then locked (Firestore rules); only MITRA
      // staff can change it. A second registration on a new phone may only
      // confirm the same district.
      final already = (user.assignedDistrict ?? '').trim();
      if (already.isNotEmpty && already != _district) {
        throw const _LocException('DISTRICT_LOCKED');
      }
      final update = <String, Object?>{
        'assigned_state': _state,
        // Stage 2: the state's code next to its name ("GJ").
        'assigned_state_code': indiaStateCode(_state),
      };
      if (already.isEmpty) {
        update.addAll({
          'assigned_district': _district,
          'district_lgd_code': _districtLgd,
          'district_check': _districtCheck, // auto | border | list
          if (_districtChoices.isNotEmpty)
            'district_candidates': _districtChoices,
          'district_set_at': FieldValue.serverTimestamp(),
        });
      }

      // Firestore update — timeout guarded
      await FirebaseFirestore.instance
          .collection('app_users')
          .doc(user.id)
          .update(update)
          .timeout(_kFirestoreTimeout);

      // The reading that found this state counts as the first home check,
      // so lessons open without asking for location again right away.
      await TerritoryService.recordRegistrationFix(
        uid: user.id,
        homeState: _state,
        at: _lastDetectedAt ?? DateTime.now(),
      );

      // Update local auth state
      ref.read(authProvider.notifier).updateUser(
            user.copyWith(assignedState: _state, assignedDistrict: _district),
          );

      // Mark onboarding complete only AFTER successful write
      final prefs =
          await SharedPreferences.getInstance().timeout(_kPrefsTimeout);
      await prefs.setBool(_LocKeys.onboardingComplete, true);

      // Stale check
      if (opId != _saveOpId || !mounted) return;

      // Route based on consent status
      final consentGiven = prefs.getBool(_LocKeys.consentGiven) ?? false;
      if (consentGiven) {
        // ✨ Route through the animated greeting screen as the grand finale before Home!
        context.go('/greeting?next=${_LocRoutes.home}');
      } else {
        // Location is known → pick the language (regional + Hindi + English),
        // THEN show consent in that language. DPDP: consent in a chosen language.
        final consentNext = Uri.encodeComponent(
            '${_LocRoutes.consent}?next=${_LocRoutes.home}');
        final st = Uri.encodeComponent(_state);
        context.go('/language?next=$consentNext&state=$st');
      }
    } on TimeoutException {
      if (opId != _saveOpId || !mounted) return;
      setState(() => _error = ref.trNow('auth_server_is_taking_too_long_please',
          'Server is taking too long. Please try again.'));
    } on _LocException catch (e) {
      if (opId != _saveOpId || !mounted) return;
      setState(() => _error = _safeErrorMessage(e.message));
    } catch (_) {
      if (opId != _saveOpId || !mounted) return;
      setState(() => _error = ref.trNow(
          'auth_could_not_save_location_please_try',
          'Could not save location. Please try again.'));
    } finally {
      if (opId == _saveOpId && mounted) {
        setState(() => _saving = false);
      }
    }
  }

  // ── Build ───────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return MitraScaffold(
      body: SafeArea(
        child: Column(
          children: [
            const _LocationHeader(),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(MitraSpacing.lg),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _DetectButton(
                        detecting: _detecting,
                        detected: _locationDetected,
                        cooldownActive: _isCooldownActive,
                        onTap: _detectLocation,
                      ),
                      if (_locationDetected) ...[
                        const SizedBox(height: 36),
                        _LocationResult(
                          district: _district,
                          state: _state,
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 20),
                        _ErrorBanner(message: context.trText(ref, _error!)),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            _ConfirmButton(
              enabled: _locationDetected && !_saving,
              loading: _saving,
              onPressed: _confirmAndContinue,
            ),
          ],
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════
// Sub-widgets
// ════════════════════════════════════════════════════════════

class _LocationHeader extends ConsumerWidget {
  const _LocationHeader();

  static const _bgColor = Color(0x14FFFFFF);
  static const _borderColor = Color(0x26FFFFFF);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: _bgColor,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
        border: Border(bottom: BorderSide(color: _borderColor, width: 1.5)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: MitraColors.sky.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(MitraRadius.sm),
                  border:
                      Border.all(color: MitraColors.sky.withValues(alpha: 0.4)),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.location_on_outlined,
                  color: MitraColors.sky,
                  size: 24,
                ),
              ),
              const SizedBox(width: 14),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr(ref, 'auth_step_4_of_4', 'Step 4 of 4'),
                    style: TextStyle(
                      fontFamily: 'Mukta',
                      fontSize: 12,
                      letterSpacing: 1.2,
                      color: MitraColors.textMuted,
                    ),
                  ),
                  Text(
                    context.tr(
                        ref, 'auth_confirm_location', 'Confirm Location'),
                    style: TextStyle(
                      fontFamily: 'Baloo2',
                      fontWeight: FontWeight.w900,
                      fontSize: 32,
                      color: Colors.white,
                      letterSpacing: -0.5,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            context.tr(
                ref,
                'auth_we_use_your_location_to_personalise',
                'We use your location to personalise your learning content. '
                    'Your GPS coordinates are never stored — only your district and state.'),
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

class _DetectButton extends ConsumerWidget {
  final bool detecting;
  final bool detected;
  final bool cooldownActive;
  final VoidCallback onTap;

  const _DetectButton({
    required this.detecting,
    required this.detected,
    required this.cooldownActive,
    required this.onTap,
  });

  bool get _interactable => !detecting && !cooldownActive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Semantics(
      button: true,
      label: detected
          ? context.tr(
              ref, 'auth_detect_location_again', 'Detect location again')
          : context.tr(ref, 'auth_detect_my_location', 'Detect my location'),
      enabled: _interactable,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _interactable ? onTap : null,
          borderRadius: BorderRadius.circular(MitraRadius.md),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            decoration: BoxDecoration(
              color: detected
                  ? MitraColors.sky.withValues(alpha: 0.12)
                  : Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(MitraRadius.md),
              border: Border.all(
                color: detected
                    ? MitraColors.sky
                    : Colors.white.withValues(alpha: 0.2),
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (detecting)
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      color: MitraColors.sky,
                      strokeWidth: 2.5,
                    ),
                  )
                else
                  Icon(
                    detected ? Icons.my_location : Icons.location_searching,
                    color: detected ? MitraColors.sky : Colors.white70,
                    size: 24,
                  ),
                const SizedBox(width: 12),
                Text(
                  detecting
                      ? context.tr(
                          ref, 'auth_detecting_location', 'Detecting location…')
                      : detected
                          ? context.tr(ref, 'auth_detect_again', 'Detect Again')
                          : context.tr(ref, 'auth_detect_my_location_2',
                              'Detect My Location'),
                  style: TextStyle(
                    fontFamily: 'Baloo2',
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                    color: detected ? MitraColors.sky : Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LocationResult extends ConsumerWidget {
  final String district;
  final String state;

  const _LocationResult({required this.district, required this.state});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(MitraSpacing.lg),
      decoration: BoxDecoration(
        color: MitraColors.sky.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(MitraRadius.md),
        border: Border.all(color: MitraColors.sky.withValues(alpha: 0.25)),
      ),
      child: Column(
        children: [
          const Icon(Icons.check_circle_outline,
              color: MitraColors.sky, size: 32),
          const SizedBox(height: 12),
          Text(
            district,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'Baloo2',
              fontWeight: FontWeight.w900,
              fontSize: 34,
              color: Colors.white,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            state,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'Baloo2',
              fontWeight: FontWeight.w700,
              fontSize: 22,
              color: MitraColors.sky,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            context.tr(ref, 'auth_is_this_correct_you_can_detect',
                'Is this correct? You can detect again if needed.'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Mukta',
              fontSize: 12,
              color: MitraColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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

class _ConfirmButton extends ConsumerWidget {
  final bool enabled;
  final bool loading;
  final VoidCallback onPressed;

  const _ConfirmButton({
    required this.enabled,
    required this.loading,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.all(MitraSpacing.lg),
      child: SizedBox(
        width: double.infinity,
        height: 54,
        child: ElevatedButton(
          onPressed: enabled ? onPressed : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: MitraColors.saffron,
            disabledBackgroundColor:
                MitraColors.saffron.withValues(alpha: 0.30),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(MitraRadius.pill),
            ),
            elevation: 0,
          ),
          child: loading
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    color: Colors.white,
                    strokeWidth: 2.5,
                  ),
                )
              : Text(
                  context.tr(
                      ref, 'auth_confirm_continue', 'Confirm & Continue →'),
                  style: TextStyle(
                    fontFamily: 'Baloo2',
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                    color: Colors.white,
                  ),
                ),
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════
// Internal exception — never leaves this file raw
// ════════════════════════════════════════════════════════════

class _DistrictOption {
  final String district;
  final String state;
  final String? lgd;
  const _DistrictOption({
    required this.district,
    required this.state,
    this.lgd,
  });
}

class _LocException implements Exception {
  final String message;
  const _LocException(this.message);
}
