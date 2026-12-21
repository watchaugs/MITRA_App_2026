// ═══════════════════════════════════════════════════════════════════════════
// SERVICE: Cloud progress sync (XP / streak / lessons / quizzes / heroes).
//
// WHY: Progress lives on the phone (Isar XP + SharedPreferences). Clearing the
// app's data or reinstalling wipes it, so it is copied to ONE Firestore doc
// per student (student_progress/{uid}) and merged back at sign-in.
//
// WHAT IS COPIED: XP, streak, tier, badges; each lesson's quiz %, AR % and
// watched flag, with the saved quiz attempt; each lesson's XP record
// (TopicProgress); hero cards, cards viewed, hero visibility (opened ids);
// this week's counts; the "Continue Learning" lesson.
//
// WHEN (batched, scheduled): the phone checks at sign-in, app start, when the
// app comes back to the screen and when it goes to the background. It uploads
// only when the progress has CHANGED since the last upload, and at most once
// every `progress_backup_days` days (dashboard: Curriculum → learning
// settings, 1–30, default 1). Plus: after the sign-in merge, at sign-out, and
// when the student taps "Save my progress now". A student who learned nothing
// new costs nothing. Restore is ONE read at sign-in.
//
// MERGE (max-wins): higher XP, higher streak, union of badges and cards,
// better quiz %, higher AR %, OR'd flags — progress made on either side is
// never lost.
//
// SHARED PHONES: merge and push only touch the live set when it belongs to
// that student (stores/device_owner.dart), so one student's progress is never
// merged into or uploaded as another's.
//
// HOME STATE: the student's OWN copy is read and merged anywhere (restore
// right away). Uploads still wait for the home-state check (TerritoryGate).
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'achievement_engine.dart';
import '../fun/fun_cards.dart'; // hero cards, hero visibility, week counts
import '../stores/device_owner.dart';
import 'territory_service.dart'; // TerritoryGate (home-state rule)
import '../stores/module_progress_store.dart';
import '../theme/theme_provider.dart'; // sharedPreferencesProvider

/// Result of a save the student asked for (button, sign-out).
enum ProgressSaveResult {
  /// The server has it.
  saved,

  /// Kept on the phone; Firestore sends it when the phone is online.
  queued,

  /// Not allowed now (not merged yet, outside the home state, another
  /// student's set) or failed.
  notSaved,
}

class ProgressSyncService {
  final AchievementEngine _engine;
  final ModuleProgressStore _modules;
  final SharedPreferences _prefs;
  final void Function() _onRestored;
  ProgressSyncService(this._engine, this._modules, this._prefs,
      {void Function()? onRestored})
      : _onRestored = onRestored ?? _noop;

  static void _noop() {}

  /// Upload cadence in days, set on the dashboard (learning settings) and
  /// cached here by the app. Device-wide, not per student.
  static const cadenceKey = 'progress_backup_days';
  static const int defaultCadenceDays = 1;

  /// Saves the dashboard's cadence (1–30 days). Null / out of range → default.
  static Future<void> cacheCadence(SharedPreferences prefs, Object? days) async {
    final n = days is num ? days.toInt() : int.tryParse('${days ?? ''}');
    if (n == null || n < 1 || n > 30) {
      await prefs.remove(cadenceKey);
    } else {
      await prefs.setInt(cadenceKey, n);
    }
  }

  Duration get _pushEvery {
    final d = _prefs.getInt(cadenceKey) ?? defaultCadenceDays;
    return Duration(days: d.clamp(1, 30));
  }

  String _mergedKey(String uid) => DeviceOwner.mergedKey(uid);
  String _pushedKey(String uid) => 'progress_pushed_at_$uid';
  // Fingerprint of the last snapshot handed to Firestore (sent or queued).
  String _sentHashKey(String uid) => 'progress_sent_hash_$uid';
  // Fingerprint + time of the last snapshot the SERVER confirmed.
  String _savedHashKey(String uid) => 'progress_saved_hash_$uid';
  String _savedAtKey(String uid) => 'progress_saved_at_$uid';

  Future<void>? _restoring; // one login merge at a time per student
  String? _restoringUid;
  Future<ProgressSaveResult>? _pushing; // one upload at a time

  bool _isLiveOwner(String uid) => DeviceOwner.ownerOf(_prefs) == uid;

  // Same '(default)' database instance the rest of the app writes to.
  CollectionReference<Map<String, dynamic>> get _col =>
      FirebaseFirestore.instanceFor(
        app: Firebase.app(),
        databaseId: '(default)',
      ).collection('student_progress');

  // ── Snapshot + fingerprint ────────────────────────────────────────────────
  Future<Map<String, dynamic>> _snapshot() async => {
        'profile': await _engine.exportProfile(),
        'modules': _modules.exportProgress(),
        'topics': await _engine.exportTopics(),
        'fun': exportFunProgress(_prefs),
        'misc': _modules.exportMisc(),
      };

  // Same progress → same fingerprint, whatever order the keys come in.
  static Object? _canonical(Object? v) {
    if (v is Map) {
      final keys = v.keys.map((k) => k.toString()).toList()..sort();
      return {for (final k in keys) k: _canonical(v[k])};
    }
    if (v is List) return v.map(_canonical).toList();
    return v;
  }

  static String _fingerprint(Map<String, dynamic> snap) =>
      sha1.convert(utf8.encode(jsonEncode(_canonical(snap)))).toString();

  /// When the server last confirmed this student's progress (this phone).
  DateTime? lastSavedAt(String uid) =>
      DateTime.tryParse(_prefs.getString(_savedAtKey(uid)) ?? '');

  /// True when progress on the phone differs from what the server last
  /// confirmed — used to warn before sign-out. False before the first merge
  /// (nothing of this student's can be lost then: the cloud copy is intact).
  Future<bool> hasUnsavedChanges(String uid) async {
    if (uid.isEmpty || !_isLiveOwner(uid)) return false;
    if (_prefs.getBool(_mergedKey(uid)) != true) return false;
    try {
      final h = _fingerprint(await _snapshot());
      return h != _prefs.getString(_savedHashKey(uid));
    } catch (_) {
      return false;
    }
  }

  /// "Save my progress now" and the sign-out check: merges first if this
  /// phone never has, uploads only when something changed since the last
  /// confirmed save (no extra write when nothing is new).
  Future<ProgressSaveResult> saveNow(String uid,
      {Duration wait = const Duration(seconds: 8)}) async {
    if (uid.isEmpty) return ProgressSaveResult.notSaved;
    if (_prefs.getBool(_mergedKey(uid)) != true) await restoreAndMerge(uid);
    if (_prefs.getBool(_mergedKey(uid)) != true) {
      return ProgressSaveResult.notSaved; // no server read yet (offline)
    }
    if (!await hasUnsavedChanges(uid)) return ProgressSaveResult.saved;
    return push(uid, wait: wait);
  }

  // ── Upload ────────────────────────────────────────────────────────────────
  /// Uploads now (button, sign-out, after the merge). Waits up to [wait] for
  /// the server; after that the write stays queued on the phone. Never throws.
  Future<ProgressSaveResult> push(String uid,
      {Duration wait = const Duration(seconds: 8)}) async {
    if (uid.isEmpty) return ProgressSaveResult.notSaved;
    await DeviceOwner.settled();
    // Never upload the live set as someone else's, and never before this
    // student's cloud copy has been merged in (that could lower cloud XP).
    if (!_isLiveOwner(uid) || _prefs.getBool(_mergedKey(uid)) != true) {
      return ProgressSaveResult.notSaved;
    }
    if (!TerritoryGate.syncAllowed) return ProgressSaveResult.notSaved;
    final running = _pushing;
    if (running != null) return running;
    final f = _upload(uid, wait);
    _pushing = f;
    return f.whenComplete(() {
      if (identical(_pushing, f)) _pushing = null;
    });
  }

  Future<ProgressSaveResult> _upload(String uid, Duration wait) async {
    try {
      final snap = await _snapshot();
      final hash = _fingerprint(snap);
      final write = _col.doc(uid).set({
        ...snap,
        'updatedAt': FieldValue.serverTimestamp(),
        'schema': 2,
      }, SetOptions(merge: true));
      // Firestore keeps the write on the phone and sends it when online, so
      // it counts as sent now (no second copy is queued for the same data).
      await _prefs.setString(_pushedKey(uid), DateTime.now().toIso8601String());
      await _prefs.setString(_sentHashKey(uid), hash);
      try {
        await write.timeout(wait);
      } catch (_) {
        return ProgressSaveResult.queued;
      }
      await _prefs.setString(_savedHashKey(uid), hash);
      await _prefs.setString(
          _savedAtKey(uid), DateTime.now().toIso8601String());
      return ProgressSaveResult.saved;
    } catch (_) {
      return ProgressSaveResult.notSaved; // best-effort; next check retries
    }
  }

  /// The scheduled check (sign-in, app start, app resumed / backgrounded):
  /// merges once if this phone never has for this student; else uploads when
  /// progress changed AND the last upload is at least the cadence old.
  Future<void> pushIfDue(String uid) async {
    if (uid.isEmpty) return;
    await DeviceOwner.settled();
    if (!_isLiveOwner(uid)) return;
    if (_prefs.getBool(_mergedKey(uid)) != true) {
      await restoreAndMerge(uid);
      return;
    }
    if (!TerritoryGate.syncAllowed) return;
    final last = DateTime.tryParse(_prefs.getString(_pushedKey(uid)) ?? '');
    if (last != null && DateTime.now().difference(last) < _pushEvery) return;
    try {
      final h = _fingerprint(await _snapshot());
      if (h == _prefs.getString(_sentHashKey(uid))) return; // nothing new
    } catch (_) {
      return;
    }
    await push(uid, wait: const Duration(seconds: 3));
  }

  // ── Restore ───────────────────────────────────────────────────────────────
  // Read the cloud snapshot and MERGE it into local (max-wins). Runs at
  // sign-in, and again at app start until one server read has succeeded.
  Future<void> restoreAndMerge(String uid) {
    if (uid.isEmpty) return Future.value();
    final running = _restoring;
    if (running != null && _restoringUid == uid) return running;
    _restoringUid = uid;
    final f = _restore(uid);
    _restoring = f;
    return f.whenComplete(() {
      if (identical(_restoring, f)) _restoring = null;
    });
  }

  Future<void> _restore(String uid) async {
    // Wait for the sign-in switch so we merge into THIS student's set.
    await DeviceOwner.settled();
    if (!_isLiveOwner(uid)) return;
    // The student's own copy is read and merged anywhere; only uploads wait
    // for the home-state check (push).
    try {
      final snap = await _col.doc(uid).get();
      if (snap.exists) {
        final data = snap.data() ?? const {};
        Map<String, dynamic>? part(String k) =>
            (data[k] as Map?)?.cast<String, dynamic>();

        final profile = part('profile');
        if (profile != null) await _engine.mergeProfile(profile);
        final topics = part('topics');
        if (topics != null) await _engine.mergeTopics(topics);
        final modules = part('modules');
        if (modules != null) await _modules.mergeProgress(modules);
        final fun = part('fun');
        if (fun != null) await mergeFunProgress(_prefs, fun);
        final misc = part('misc');
        if (misc != null) await _modules.mergeMisc(misc);
        // Rebuilt on the dashboard from server records (best quiz %, lessons
        // and quizzes opened). Max-wins like the rest; the phone never
        // uploads over this field.
        final rebuild = part('rebuild');
        if (rebuild != null) {
          final rm = (rebuild['modules'] as Map?)?.cast<String, dynamic>();
          if (rm != null) await _modules.mergeProgress(rm);
          final rf = (rebuild['fun'] as Map?)?.cast<String, dynamic>();
          if (rf != null) await mergeFunProgress(_prefs, rf);
        }
        _onRestored(); // screens re-read the restored progress
      }
      // Only a copy from the server proves the cloud has nothing newer.
      // (Offline, the cached copy is merged but nothing is uploaded.)
      if (snap.metadata.isFromCache) return;
      // Merged (or a fresh account): pushes are safe from now on.
      await _prefs.setBool(_mergedKey(uid), true);

      // Persist the merged state back so both sides converge (waits for the
      // home-state check like every upload).
      await push(uid);
    } catch (_) {/* never block login on a sync failure */}
  }
}

final progressSyncServiceProvider = Provider<ProgressSyncService>((ref) {
  return ProgressSyncService(
    ref.watch(achievementEngineProvider),
    ref.watch(moduleProgressStoreProvider),
    ref.watch(sharedPreferencesProvider),
    onRestored: () {
      try {
        ref.read(moduleProgressTickProvider.notifier).state++;
        ref.read(cardTickProvider.notifier).state++;
      } catch (_) {/* provider disposed */}
    },
  );
});
