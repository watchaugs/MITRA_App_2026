// ═══════════════════════════════════════════════════════════════════════════
// Hero cards + this week's counts — saved on the phone (SharedPreferences),
// like the rest of the student's progress. No new server tables.
//
// Hero cards: scanning a lesson's textbook page (page found in the scanner)
// unlocks that lesson's card once. Card title/subject come from the lesson
// catalog when shown, so only { lessonId: day } is stored.
//
// Week counts (for the parent card): lessons finished and quizzes tried this
// week (Monday start). ModuleProgressStore bumps them when it happens.
// ═══════════════════════════════════════════════════════════════════════════
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/theme_provider.dart'; // sharedPreferencesProvider

const _kCards = 'fun_cards'; // JSON { lessonId: yyyymmdd }
const _kCardsSeen = 'fun_cards_seen'; // list of ids already viewed in the album
const _kWeek = 'fun_wk_start'; // yyyymmdd of this week's Monday
const _kWeekLessons = 'fun_wk_lessons';
const _kWeekQuizzes = 'fun_wk_quizzes';

int _ymd(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

/// Monday of the current week, as yyyymmdd.
int weekStartYmd([DateTime? now]) {
  final n = now ?? DateTime.now();
  final d =
      DateTime(n.year, n.month, n.day).subtract(Duration(days: n.weekday - 1));
  return _ymd(d);
}

class CardStore {
  final SharedPreferences _prefs;
  CardStore(this._prefs);

  /// lessonId → day unlocked (yyyymmdd).
  Map<String, int> get unlocked {
    try {
      final m = jsonDecode(_prefs.getString(_kCards) ?? '{}') as Map;
      return m.map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  Set<String> get seen =>
      (_prefs.getStringList(_kCardsSeen) ?? const []).toSet();

  bool has(String id) => unlocked.containsKey(id);

  /// Unlocks the card. Returns true only the first time.
  Future<bool> unlock(String id) async {
    if (id.isEmpty) return false;
    final m = unlocked;
    if (m.containsKey(id)) return false;
    m[id] = _ymd(DateTime.now());
    await _prefs.setString(_kCards, jsonEncode(m));
    return true;
  }

  Future<void> markAllSeen() async {
    await _prefs.setStringList(_kCardsSeen, unlocked.keys.toList());
  }

  int unlockedThisWeek() {
    final w = weekStartYmd();
    return unlocked.values.where((d) => d >= w).length;
  }
}

/// This week's counters (reset automatically each Monday).
class WeekCounts {
  final SharedPreferences _prefs;
  WeekCounts(this._prefs);

  bool get _current => _prefs.getInt(_kWeek) == weekStartYmd();
  int get lessons => _current ? (_prefs.getInt(_kWeekLessons) ?? 0) : 0;
  int get quizzes => _current ? (_prefs.getInt(_kWeekQuizzes) ?? 0) : 0;

  Future<void> _roll() async {
    if (_current) return;
    await _prefs.setInt(_kWeek, weekStartYmd());
    await _prefs.setInt(_kWeekLessons, 0);
    await _prefs.setInt(_kWeekQuizzes, 0);
  }

  Future<void> addLesson() async {
    await _roll();
    await _prefs.setInt(_kWeekLessons, (_prefs.getInt(_kWeekLessons) ?? 0) + 1);
  }

  Future<void> addQuiz() async {
    await _roll();
    await _prefs.setInt(_kWeekQuizzes, (_prefs.getInt(_kWeekQuizzes) ?? 0) + 1);
  }
}

/// Bumped when a card is unlocked or viewed, so the album/HQ rebuild.
final cardTickProvider = StateProvider<int>((ref) => 0);

// ── Hero visibility ──
// A subject's hero stays hidden until the student opens one of its lessons
// or answers one of its quiz questions. The ids opened are kept here.
const _kEngaged = 'fun_engaged';

Set<String> engagedIds(SharedPreferences prefs) =>
    (prefs.getStringList(_kEngaged) ?? const <String>[]).toSet();

/// Marks a lesson or quiz id as opened. Safe to call from initState.
Future<void> markEngaged(WidgetRef ref, String id) async {
  if (id.isEmpty) return;
  final prefs = ref.read(sharedPreferencesProvider);
  final tick = ref.read(cardTickProvider.notifier);
  final ids = engagedIds(prefs);
  if (!ids.add(id)) return;
  await prefs.setStringList(_kEngaged, ids.toList());
  tick.state++;
}

// ── Cloud copy (progress_sync_service.dart) ──
// Hero cards, cards already viewed, hero visibility and this week's counts,
// so a reinstall or a new phone brings them back. Lists are sorted so the
// same progress always gives the same snapshot (no needless uploads).
Map<String, dynamic> exportFunProgress(SharedPreferences prefs) {
  final store = CardStore(prefs);
  final seen = store.seen.toList()..sort();
  final engaged = engagedIds(prefs).toList()..sort();
  final week = prefs.getInt(_kWeek);
  return {
    'cards': store.unlocked,
    'cardsSeen': seen,
    'engaged': engaged,
    if (week != null)
      'week': {
        'start': week,
        'lessons': prefs.getInt(_kWeekLessons) ?? 0,
        'quizzes': prefs.getInt(_kWeekQuizzes) ?? 0,
      },
  };
}

/// Merges a cloud copy into the phone: union of cards (earliest day kept),
/// union of viewed cards and opened ids, and the higher week count when both
/// are for the same week (a newer week wins). Returns true if anything changed.
Future<bool> mergeFunProgress(
    SharedPreferences prefs, Map<String, dynamic> cloud) async {
  var changed = false;

  final cards = CardStore(prefs).unlocked;
  final cCards = cloud['cards'];
  if (cCards is Map) {
    for (final e in cCards.entries) {
      final id = e.key.toString();
      final day = e.value is num ? (e.value as num).toInt() : null;
      if (id.isEmpty || day == null) continue;
      final mine = cards[id];
      if (mine == null || day < mine) {
        cards[id] = day;
        changed = true;
      }
    }
    if (changed) await prefs.setString(_kCards, jsonEncode(cards));
  }

  Future<bool> union(String key, Object? list) async {
    if (list is! List) return false;
    final have = (prefs.getStringList(key) ?? const <String>[]).toSet();
    final before = have.length;
    have.addAll(list.whereType<String>().where((s) => s.isNotEmpty));
    if (have.length == before) return false;
    await prefs.setStringList(key, have.toList());
    return true;
  }

  if (await union(_kCardsSeen, cloud['cardsSeen'])) changed = true;
  if (await union(_kEngaged, cloud['engaged'])) changed = true;

  final w = cloud['week'];
  if (w is Map && w['start'] is num) {
    final cStart = (w['start'] as num).toInt();
    final cLessons = (w['lessons'] as num?)?.toInt() ?? 0;
    final cQuizzes = (w['quizzes'] as num?)?.toInt() ?? 0;
    final mine = prefs.getInt(_kWeek);
    if (mine == null || cStart > mine) {
      await prefs.setInt(_kWeek, cStart);
      await prefs.setInt(_kWeekLessons, cLessons);
      await prefs.setInt(_kWeekQuizzes, cQuizzes);
      changed = true;
    } else if (cStart == mine) {
      if (cLessons > (prefs.getInt(_kWeekLessons) ?? 0)) {
        await prefs.setInt(_kWeekLessons, cLessons);
        changed = true;
      }
      if (cQuizzes > (prefs.getInt(_kWeekQuizzes) ?? 0)) {
        await prefs.setInt(_kWeekQuizzes, cQuizzes);
        changed = true;
      }
    }
  }
  return changed;
}

final cardStoreProvider = Provider<CardStore>((ref) {
  ref.watch(cardTickProvider);
  return CardStore(ref.watch(sharedPreferencesProvider));
});
