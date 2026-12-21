import '../../demo/demo_data.dart';
// ═════════════════════════════════════════════════════════════
// SCREEN: Learn — Curriculum tree + live quiz feed
//
// Fetches live quizzes from GET /api/quiz, filtered by the
// student's profile (class, state, language). Quizzes are
// grouped by subject for browsing.
//
// Key improvements over the original:
//  1. Typed error hierarchy — no silent swallow, UI gets
//     actionable messages, analytics/crash-reporting can
//     pattern-match without string parsing.
//  2. Validated API response parsing — malformed items are
//     logged & skipped instead of crashing or silently
//     defaulting to empty IDs.
//  3. Repository abstraction — the provider depends on an
//     [QuizRepository] interface, making it trivial to swap
//     in a mock, local-first cache, or different backend.
//  4. Family-aware invalidation — the original called
//     `ref.invalidate(provider)` without family args, which
//     either fails or invalidates *all* family instances.
//     Now the notifier's `refresh()` targets the correct
//     instance.
//  5. Navigation input sanitisation — empty or suspicious
//     quiz IDs are rejected before `context.go()`.
//  6. Accessibility semantics on interactive elements.
//  7. Numeric clamping on parsed values.
//  8. Scroll-aware refresh: preserves visible data during
//     pull-to-refresh so the list doesn't flash away.
//  9. Extracted sub-widgets for readability & reuse.
// 10. Structured logging for observability.
// ═════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../constants/colors.dart';
import '../../services/api_service.dart';
import '../../services/geo_state_service.dart';
import '../../stores/auth_store.dart';
import '../../providers/translation_provider.dart'; // ✨ Added for language filtering
import '../../providers/tr_ext.dart';
import '../../widgets/orbit_explorer.dart';
import '../../stores/module_progress_store.dart';
import '../../services/quiz_resume.dart'; // "Continue · 4/10" on quiz tiles
import '../../services/progress_sync_service.dart'; // backup cadence
import '../../theme/theme_provider.dart' show sharedPreferencesProvider;
import '../../stores/ar_pack_store.dart';
import '../../services/topic_cache.dart'; // next 3 + last 3 topics on the phone
import '../ar/narration_source.dart'; // Opus or AAC for this phone
import '../ar/ar_entry_screen.dart' show kOpenedFromLearn, kWalkInJump;
import '../auth/state_language_map.dart'; // consentLangForState
import '../../models/quiz_model.dart';
import 'package:path_provider/path_provider.dart';

// A3: the data and the small widgets of this screen are in part files
// (same library: they share these imports and the private names).
part 'learn/learn_quiz_data.dart';
part 'learn/learn_ar_catalog.dart';
part 'learn/learn_widgets.dart';

// ═══════════════════════════════════════════════════════════
// SCREEN
// ═══════════════════════════════════════════════════════════

class LearnScreen extends ConsumerStatefulWidget {
  // When a Home subject tile is tapped, the subject name is passed here so the
  // Learn screen opens on that subject's filter instead of defaulting to 'All'.
  final String? initialSubject;
  const LearnScreen({super.key, this.initialSubject});

  // ✨ Hardcoded mapping of AR Lessons to their respective subjects
  static const _arLessonsBySubject = <String,
      List<
          ({
            String id,
            String title,
            String topic,
            String languageTag,
            String classTag,
            bool locked,
          })>>{
    'Science': [
      (
        id: 'cell-division',
        title: 'Cell Division 3D',
        topic: 'Biology',
        languageTag: 'all',
        classTag: '',
        locked: false,
      ),
      (
        id: 'atom-structure-en',
        title: 'Atom Structure (English Audio)',
        topic: 'Chemistry',
        languageTag: 'en',
        classTag: '',
        locked: false,
      ),
      (
        id: 'atom-structure-hi',
        title: 'Atom Structure (Hindi Audio)',
        topic: 'Chemistry',
        languageTag: 'hi',
        classTag: '',
        locked: false,
      ),
    ],
    'Geography': [
      (
        id: 'solar-system',
        title: 'Solar System 3D',
        topic: 'Space',
        languageTag: 'all',
        classTag: '',
        locked: false,
      ),
      (
        id: 'ocean-layers',
        title: 'Ocean Layers 3D',
        topic: 'Earth',
        languageTag: 'all',
        classTag: '',
        locked: false,
      ),
    ],
    'History': [
      (
        id: 'ancient-rome',
        title: 'Ancient Rome 3D',
        topic: 'World History',
        languageTag: 'all',
        classTag: '',
        locked: false,
      ),
    ],
  };

  static Map<String, List<QuizSummary>> _groupQuizzesBySubject(
    List<QuizSummary> quizzes, [
    Map<String, String> treeSubject = const {},
  ]) {
    final grouped = <String, List<QuizSummary>>{};
    for (final q in quizzes) {
      grouped.putIfAbsent(_quizSubject(q, treeSubject), () => []).add(q);
    }
    return grouped;
  }

  static void _navigateToQuiz(BuildContext context, WidgetRef ref, String id) {
    if (id.isEmpty) return;
    if (id.contains('/') || id.contains('..')) return;
    final mps = ref.read(moduleProgressStoreProvider);
    // Already mastered + a saved attempt exists → open the RESULT screen in
    // review mode instead of re-launching the quiz for re-answering.
    if (mps.isMastered(id) && mps.hasSavedAttempt(id)) {
      final a = mps.readQuizAttempt(id)!;
      final qtexts = (a['questionTexts'] as List).cast<String>();
      final opts = (a['options'] as List)
          .map((o) => (o as List).cast<String>())
          .toList();
      final correct = (a['correct'] as List).cast<int>();
      final expl = (a['explanations'] as List).cast<String>();
      final answers = (a['answers'] as List).cast<int?>();
      final meta = (a['meta'] as List?) ?? const []; // picture / sequence info
      final questions = <QuizQuestion>[
        for (int i = 0; i < qtexts.length; i++)
          QuizQuestion(
            questionText: qtexts[i],
            options: i < opts.length ? opts[i] : const [],
            correctAnswerIndex: i < correct.length ? correct[i] : 0,
            explanation: i < expl.length && expl[i].isNotEmpty ? expl[i] : null,
          ).withMeta(i < meta.length ? meta[i] : null),
      ];
      final score = [
        for (int i = 0; i < questions.length; i++)
          if (i < answers.length &&
              answers[i] == questions[i].correctAnswerIndex)
            1
      ].length;
      context.push('/quiz-result', extra: {
        'score': score,
        'total': questions.length,
        'xpEarned': score * 50,
        'quizId': id,
        'questions': questions,
        'studentAnswers': answers,
        'review': true,
      });
      return;
    }
    // Back from the quiz (finished or left midway): refresh the tiles, so a
    // quiz left midway shows "Continue · 4/10".
    context.push('/quiz/$id').whenComplete(() {
      if (context.mounted) {
        ref.read(moduleProgressTickProvider.notifier).state++;
      }
    });
  }

  @override
  ConsumerState<LearnScreen> createState() => _LearnScreenState();
}

class _LearnScreenState extends ConsumerState<LearnScreen> {
  // ✨ State to track which subject tile is tapped!
  String _selectedSubject = 'All';

  @override
  void initState() {
    super.initState();
    // Open on the subject passed from the Home tile (if any). If that subject
    // isn't in the loaded list, the build() guard falls back to 'All'.
    final s = widget.initialSubject;
    if (s != null && s.trim().isNotEmpty) _selectedSubject = s;
  }

  @override
  Widget build(BuildContext context) {
    // ── Territory licensing gate (GPS-primary) ──────────────────────────────
    // Strict: a student outside every geofenced/licensed state gets no content.
    // Safety valve: GPS unavailable/denied → "enable location" prompt, not a lockout.
    if (!kPresentationMode) {
      final geoAsync = ref.watch(geoStateProvider);
      final geo = geoAsync.valueOrNull;
      if (geoAsync.isLoading && geo == null) {
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: OrbitLoader(
              message: context.tr(
                  ref, 'student_finding_your_state', 'Finding your state…')),
        );
      }
      if (geo != null && geo.status != GeoStatus.insideTerritory) {
        final isGps = geo.status == GeoStatus.gpsUnavailable;
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isGps ? '📍' : '🌏',
                      style: const TextStyle(fontSize: 48),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      isGps
                          ? context.tr(
                              ref,
                              'learn_location_needed',
                              'Location needed',
                            )
                          : context.tr(
                              ref,
                              'learn_not_available_here',
                              'Not available here yet',
                            ),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Baloo2',
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      geo.message != null
                          ? context.trText(ref, geo.message!)
                          : (isGps
                              ? context.tr(
                                  ref,
                                  'learn_location_needed_body',
                                  'Turn on location to access your state\'s lessons.',
                                )
                              : context.tr(
                                  ref,
                                  'learn_not_available_body',
                                  'MITRA is not yet available in your location.',
                                )),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Mukta',
                        fontSize: 14,
                        color: Colors.white70,
                      ),
                    ),
                    const SizedBox(height: 20),
                    if (isGps)
                      ElevatedButton(
                        onPressed: () => ref.invalidate(geoStateProvider),
                        child: Text(
                          context.tr(ref, 'btn_try_again', 'Try again'),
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

    final params = ref.watch(quizFilterParamsProvider);
    final quizAsync = ref.watch(quizFeedProvider(params));

    final currentLang = ref.watch(translationProvider).langCode;
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;

    return Scaffold(
      backgroundColor: Colors.transparent, // ✨ Global background support
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ✨ DYNAMIC THEMED HEADER: Adapts to the clicked Subject tile and shows real-time stats!
            _LearnHeader(selectedSubject: _selectedSubject),
            Expanded(
              child: quizAsync.when(
                loading: () => OrbitLoader(
                    message: context.tr(ref, 'student_loading_your_lessons',
                        'Loading your lessons…')),
                error: (error, _) => _ErrorState(
                  // Localised via the app's i18n, falling back to the failure's
                  // English displayMessage if the translation pack lacks the key.
                  message: switch (error) {
                    LearnFailure f =>
                      context.tr(ref, f.messageKey, f.displayMessage),
                    _ => context.tr(ref, 'error_generic',
                        'Something went wrong. Please try again.'),
                  },
                  onRetry: () =>
                      ref.read(quizFeedProvider(params).notifier).refresh(),
                ),
                data: (quizzes) {
                  // Live-or-demo AR catalog (geofenced by state when live),
                  // with the demo map as fallback so the list is never empty.
                  final arCatalog = ref.watch(arCatalogProvider).valueOrNull;
                  final arBySubject = arCatalog?.bySubject ??
                      const <String, List<ArLessonRec>>{};
                  final arGlbById =
                      arCatalog?.glbById ?? const <String, String>{};

                  // Only the student's own class (the server sends the
                  // whole state's quizzes).
                  final myClass =
                      ref.watch(currentUserProvider)?.classGrade ?? '';
                  // A quiz linked in this class's Curriculum Map counts as
                  // this class's quiz, whatever class its own record says.
                  final treeSubject =
                      _treeSubjectByQuiz(arCatalog, arBySubject, myClass);
                  // Every language copy → its quiz set (shared results).
                  QuizSets.register([
                    for (final q in quizzes)
                      (
                        q.id,
                        q.groupKey,
                        q.languageTag == 'all' ? '' : q.languageTag
                      ),
                  ]);
                  // One language per quiz (theirs, else English).
                  final filteredQuizzes =
                      quizzesForLang(quizzes, currentLang).where((q) {
                    return treeSubject.containsKey(q.id) ||
                        _sameClass(q.className, myClass);
                  }).toList();

                  // Linked quizzes sit under their Curriculum Map subject.
                  final grouped = LearnScreen._groupQuizzesBySubject(
                    filteredQuizzes,
                    treeSubject,
                  );

                  // A subject tile only when it has a lesson for this class.
                  for (final e in arBySubject.entries) {
                    if (e.value.any((ar) =>
                        (ar.languageTag == currentLang ||
                            ar.languageTag == 'all') &&
                        _sameClass(ar.classTag, myClass))) {
                      grouped.putIfAbsent(e.key, () => []);
                    }
                  }

                  if (grouped.isEmpty) {
                    // Outside MITRA's approved territory → geofence message;
                    // otherwise the playful "coming soon".
                    return OrbitEmptyView(
                      type: (arCatalog?.territorySupported ?? true)
                          ? OrbitErrorType.comingSoon
                          : OrbitErrorType.unavailable,
                    );
                  }

                  // Gather all unique subjects for the top tiles
                  final allSubjects = ['All', ...grouped.keys.toList()..sort()];

                  // Ensure selected subject is valid
                  if (!allSubjects.contains(_selectedSubject)) {
                    _selectedSubject = 'All';
                  }

                  // ✨ Filter the vertical list below based on the tapped tile!
                  final displayEntries = _selectedSubject == 'All'
                      ? grouped.entries
                      : grouped.entries.where((e) => e.key == _selectedSubject);

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Download-for-offline: caches this state's AR models +
                      // audio over Wi-Fi so lessons open without a live
                      // connection. No-op (with a hint) if not on Wi-Fi.
                      Padding(
                        padding: const EdgeInsets.fromLTRB(MitraSpacing.lg,
                            MitraSpacing.sm, MitraSpacing.lg, 0),
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            icon: const Icon(
                                Icons.download_for_offline_outlined,
                                size: 18),
                            label: Text(context.tr(
                                ref,
                                'student_save_lessons_offline',
                                'Save lessons offline')),
                            onPressed: () async {
                              final messenger = ScaffoldMessenger.of(context);
                              final models = arCatalog?.glbById ??
                                  const <String, String>{};
                              final audio = arCatalog?.audioById ??
                                  const <String, String>{};
                              // Page videos are saved with everything else.
                              final videos = arCatalog?.videoById ??
                                  const <String, String>{};
                              if (models.isEmpty &&
                                  audio.isEmpty &&
                                  videos.isEmpty) {
                                messenger.showSnackBar(SnackBar(
                                    content: Text(ref.trNow(
                                        'student_no_downloadable_lessons_for_your_sta',
                                        'No downloadable lessons for your state yet.'))));
                                return;
                              }
                              messenger.showSnackBar(SnackBar(
                                  content: Text(context.tr(
                                      ref,
                                      'student_downloading_over_wi_fi',
                                      'Downloading over Wi-Fi…'))));
                              final n = await ArPackStore.instance.downloadPack(
                                models: models,
                                audios: audio,
                                videos: videos,
                                wifiOnly: true,
                              );
                              messenger.showSnackBar(SnackBar(
                                  content: Text(n > 0
                                      ? ref.trpNow(
                                          'student_saved_n_files_for_offline_use',
                                          '✅ Saved {n} files for offline use', {
                                          'n': '$n'
                                        })
                                      : ref.trNow(
                                          'student_connect_to_wi_fi_to_download',
                                          'Connect to Wi-Fi to download lessons.'))));
                            },
                          ),
                        ),
                      ),
                      // ════════════════════════════════════════════════
                      // ✨ TOP SECTION: Square Subject Filter Tiles
                      // ════════════════════════════════════════════════
                      SizedBox(
                        height: 110,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(
                            horizontal: MitraSpacing.lg,
                          ),
                          itemCount: allSubjects.length,
                          itemBuilder: (context, index) {
                            final subject = allSubjects[index];
                            final isSelected = subject == _selectedSubject;

                            return GestureDetector(
                              onTap: () {
                                setState(() {
                                  _selectedSubject = subject;
                                });
                              },
                              child: Container(
                                width: 100, // ✨ Square Tile Layout
                                margin: const EdgeInsets.only(right: 12),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? MitraColors.saffron.withValues(
                                          alpha: 0.15,
                                        )
                                      : onSurface.withValues(alpha: 0.05),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: isSelected
                                        ? MitraColors.saffron
                                        : onSurface.withValues(alpha: 0.1),
                                    width: isSelected ? 2 : 1,
                                  ),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      subject == 'All'
                                          ? '🌐'
                                          : _emojiFor(subject),
                                      style: const TextStyle(fontSize: 32),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      context.trText(ref, subject),
                                      textAlign: TextAlign.center,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontFamily: 'Baloo2',
                                        fontWeight: isSelected
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                        fontSize: 14,
                                        color: isSelected
                                            ? MitraColors.saffron
                                            : onSurface,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: MitraSpacing.md),

                      // ════════════════════════════════════════════════
                      // ✨ BOTTOM SECTION: Chapters and Topics
                      // ════════════════════════════════════════════════
                      Expanded(
                        child: RefreshIndicator(
                          color: MitraColors.saffron,
                          backgroundColor: MitraColors.bgCard,
                          onRefresh: () => ref
                              .read(quizFeedProvider(params).notifier)
                              .refresh(),
                          child: ListView(
                            padding: EdgeInsets.fromLTRB(
                              MitraSpacing.lg,
                              0,
                              MitraSpacing.lg,
                              MediaQuery.paddingOf(context).bottom +
                                  MitraSpacing.lg,
                            ),
                            children: displayEntries.map((entry) {
                              final arLessonsForSubject =
                                  arBySubject[entry.key] ?? [];

                              // Scope to the student's OWN class: a Class IX
                              // student must not see other classes' modules.
                              // Lessons with no class tag are shown (ungated
                              // legacy content), as are exact class matches.
                              final userClass =
                                  (ref.watch(currentUserProvider)?.classGrade ??
                                          '')
                                      .trim()
                                      .toLowerCase();
                              final filteredArLessons =
                                  arLessonsForSubject.where((ar) {
                                final langOk = ar.languageTag == currentLang ||
                                    ar.languageTag == 'all';
                                return langOk &&
                                    _sameClass(ar.classTag, userClass);
                              }).toList();

                              if (entry.value.isEmpty &&
                                  filteredArLessons.isEmpty) {
                                return const SizedBox.shrink();
                              }

                              // Opens a lesson; "Walk inside" in a tabletop
                              // lesson closes it and opens its walk-in here.
                              late final ValueChanged<String> openAr;
                              return _SubjectSection(
                                subject: entry.key,
                                quizzes: entry.value,
                                arLessons: filteredArLessons,
                                audiosByLangById:
                                    arCatalog?.audiosByLangById ?? const {},
                                quizIdsByArId:
                                    arCatalog?.quizIdsByArId ?? const {},
                                walkInById: arCatalog?.walkInById ?? const {},
                                allArBySubject: arBySubject,
                                hideHeader: _selectedSubject !=
                                    'All', // ✨ Hides redundant headings when filtered!
                                onQuizTap: (id) => LearnScreen._navigateToQuiz(
                                    context, ref, id),
                                onArTap: openAr = (id) {
                                  // Remember this as the last-opened lesson so
                                  // Home's "Continue Learning" card shows REAL
                                  // data (title/subject/topic/%), not a stub.
                                  final rec = filteredArLessons
                                      .where((l) => l.id == id)
                                      .cast<ArLessonRec?>()
                                      .firstWhere(
                                        (_) => true,
                                        orElse: () => null,
                                      );
                                  if (rec != null) {
                                    ref
                                        .read(moduleProgressStoreProvider)
                                        .recordOpenedModule(
                                          id: rec.id,
                                          title: rec.title,
                                          subject: entry.key,
                                          topic: rec.topic,
                                        );
                                  }
                                  // Fixes the old '/ar/$id' route (no such
                                  // route existed) and carries the real model
                                  // URL when the dashboard supplied one.
                                  // Offline-first: prefer a cached on-device
                                  // file (downloaded over Wi-Fi) over the
                                  // network URL. Falls back to the URL.
                                  // A saved copy is used only while it
                                  // matches the current file (not replaced).
                                  final localGlb = ArPackStore.instance
                                      .localModel(id, url: arGlbById[id]);
                                  final localAud = ArPackStore.instance
                                      .localAudio(id,
                                          url: arCatalog?.audioById[id]);
                                  final glb = localGlb ?? arGlbById[id];
                                  final nativeGlb =
                                      arCatalog?.nativeGlbById[id];
                                  final vid = arCatalog?.videoById[id];
                                  final aud =
                                      localAud ?? arCatalog?.audioById[id];
                                  final chroma = arCatalog?.chromaById[id];
                                  final qp = <String>[];
                                  if (glb != null && glb.isNotEmpty) {
                                    qp.add('glb=${Uri.encodeComponent(glb)}');
                                  }
                                  if (nativeGlb != null &&
                                      nativeGlb.isNotEmpty) {
                                    qp.add(
                                      'nglb=${Uri.encodeComponent(nativeGlb)}',
                                    );
                                  }
                                  if (vid != null && vid.isNotEmpty) {
                                    qp.add('video=${Uri.encodeComponent(vid)}');
                                  }
                                  if (aud != null && aud.isNotEmpty) {
                                    qp.add('audio=${Uri.encodeComponent(aud)}');
                                  }
                                  final auds = arCatalog?.audiosByLangById[id];
                                  if (auds != null && auds.isNotEmpty) {
                                    qp.add(
                                        'audios=${Uri.encodeComponent(jsonEncode(auds))}');
                                  }
                                  final audsAac =
                                      arCatalog?.audiosAacByLangById[id];
                                  if (audsAac != null && audsAac.isNotEmpty) {
                                    qp.add(
                                        'audios_aac=${Uri.encodeComponent(jsonEncode(audsAac))}');
                                  }
                                  if (chroma != null && chroma.isNotEmpty) {
                                    qp.add(
                                      'chroma=${Uri.encodeComponent(chroma)}',
                                    );
                                  }
                                  // Page target → offers "Scan page" in the
                                  // AR chooser (was never passed, so the
                                  // option never appeared).
                                  final mind = arCatalog?.mindById[id];
                                  if (mind != null && mind.isNotEmpty) {
                                    qp.add('mind=${Uri.encodeComponent(mind)}');
                                  }
                                  // The page image → native ARCore scan.
                                  final img = arCatalog?.targetImageById[id];
                                  if (img != null && img.isNotEmpty) {
                                    qp.add('img=${Uri.encodeComponent(img)}');
                                  }
                                  // Page video: where it sits on the page,
                                  // whose sound plays, which view opens.
                                  final vr = arCatalog?.videoRegionById[id];
                                  if (vid != null && vid.isNotEmpty) {
                                    if (vr != null) {
                                      qp.add(
                                          'vregion=${Uri.encodeComponent(vr)}');
                                    }
                                    final vs = arCatalog?.videoSoundById[id];
                                    if (vs != null) qp.add('vsound=$vs');
                                    final vv = arCatalog?.videoViewById[id];
                                    if (vv != null) qp.add('vview=$vv');
                                  }
                                  // Life-size walk-in: this lesson IS one
                                  // (walk=<space>), or a tabletop lesson with
                                  // its walk-in right next to it in the same
                                  // topic (walkin=<that lesson's title>).
                                  final walkIns = arCatalog?.walkInById ??
                                      const <String, String>{};
                                  final walkInSib = walkIns.containsKey(id)
                                      ? null
                                      : _walkInSibling(
                                          filteredArLessons, id, walkIns);
                                  if (walkIns.containsKey(id)) {
                                    qp.add(
                                        'walk=${Uri.encodeComponent(walkIns[id]!)}');
                                  } else if (walkInSib != null) {
                                    qp.add(
                                        'walkin=${Uri.encodeComponent(walkInSib.title)}');
                                  }
                                  final query =
                                      qp.isEmpty ? '' : '?${qp.join('&')}';
                                  // Refresh locks + header counters when the
                                  // student comes back (AR progress is saved
                                  // while watching, but nothing told Learn).
                                  context
                                      .push<Object?>('/student/ar/$id$query',
                                          extra: kOpenedFromLearn)
                                      .then((result) {
                                    if (!mounted) return;
                                    ref
                                        .read(
                                            moduleProgressTickProvider.notifier)
                                        .state++;
                                    // "Walk inside": the tabletop lesson has
                                    // closed (its AR/3D view is gone), so the
                                    // walk-in opens on its own.
                                    final sib = walkInSib;
                                    if (result == kWalkInJump && sib != null) {
                                      openAr(sib.id);
                                    }
                                  });
                                },
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
