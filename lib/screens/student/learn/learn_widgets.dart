part of '../learn_screen.dart';

// The Learn screen's smaller widgets.
// Moved unchanged from learn_screen.dart (A3); same library, so it shares
// that file's imports and private names.

// ── Dynamic Themed Header ────────────────────────────────

class _LearnHeader extends ConsumerWidget {
  final String selectedSubject;
  const _LearnHeader({required this.selectedSubject});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;

    // Counters read the SAME list the student is looking at (the selected
    // subject, or everything on "All") and show done / available. They used to
    // be guessed from XP (xp/100, xp/500), so they sat at 0 with content live.
    ref.watch(moduleProgressTickProvider);
    final progress = ref.watch(moduleProgressStoreProvider);
    final threshold = ref.watch(arWatchThresholdProvider).maybeWhen(
          data: (v) => v,
          orElse: () => 85,
        );
    final lang = ref.watch(translationProvider).langCode;
    bool inSubject(String subject) =>
        selectedSubject == 'All' || subject == selectedSubject;
    // The student's own class only, same as the list below (not the state).
    final myClass =
        ref.watch(currentUserProvider.select((u) => u?.classGrade ?? ''));
    final arCatalog = ref.watch(arCatalogProvider).valueOrNull;
    final arBySubject =
        arCatalog?.bySubject ?? const <String, List<ArLessonRec>>{};
    final treeSubject = _treeSubjectByQuiz(arCatalog, arBySubject, myClass);
    final quizzes = quizzesForLang(
            ref
                    .watch(
                        quizFeedProvider(ref.watch(quizFilterParamsProvider)))
                    .valueOrNull ??
                const <QuizSummary>[],
            lang)
        .where((q) =>
            (treeSubject.containsKey(q.id) ||
                _sameClass(q.className, myClass)) &&
            inSubject(_quizSubject(q, treeSubject)))
        .toList();
    final lessons = [
      for (final e in arBySubject.entries)
        if (inSubject(e.key))
          ...e.value.where((l) =>
              !l.locked &&
              (l.languageTag == lang || l.languageTag == 'all') &&
              _sameClass(l.classTag, myClass)),
    ];
    final topicsWatched =
        lessons.where((l) => progress.arWatchedPct(l.id) >= threshold).length;
    final quizzesTaken = quizzes
        .where(
            (q) => progress.bestPct(q.id) > 0 || progress.hasSavedAttempt(q.id))
        .length;
    final topicsLabel = '$topicsWatched/${lessons.length}';
    final quizzesLabel = '$quizzesTaken/${quizzes.length}';

    final isAll = selectedSubject == 'All';
    final title = isAll
        ? context.tr(ref, 'student_learn_modules', 'Learn Modules')
        : selectedSubject;
    final emoji = isAll ? '📚' : _emojiFor(selectedSubject);
    final themeColor = isAll ? MitraColors.saffron : MitraColors.indigoLight;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Row(
              children: [
                Container(
                  height: 54,
                  width: 54,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: themeColor.withValues(alpha: 0.5),
                      width: 2,
                    ),
                    color: themeColor.withValues(alpha: 0.15),
                  ),
                  child: Center(
                    child: Text(emoji, style: const TextStyle(fontSize: 26)),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isAll
                            ? context.tr(
                                ref, 'student_curriculum', 'Curriculum')
                            : context.tr(ref, 'student_subject', 'Subject'),
                        style: TextStyle(
                          fontFamily: 'Mukta',
                          fontSize: 12,
                          color: onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Baloo2',
                          fontWeight: FontWeight.w800,
                          fontSize: 24,
                          color: onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          // ✨ Real-time student status tracking
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _StatBadge(
                icon: '🎯',
                label: context.trp(ref, 'student_topicsconsumed_topics',
                    '{topicsConsumed} Topics', {'topicsConsumed': topicsLabel}),
                color: onSurface,
              ),
              const SizedBox(height: 6),
              _StatBadge(
                icon: '📝',
                label: context.trp(ref, 'student_quizzestaken_quizzes',
                    '{quizzesTaken} Quizzes', {'quizzesTaken': quizzesLabel}),
                color: onSurface,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatBadge extends StatelessWidget {
  final String icon;
  final String label;
  final Color color;

  const _StatBadge({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.15)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(icon, style: const TextStyle(fontSize: 12)),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontFamily: 'SpaceMono',
              fontWeight: FontWeight.w600,
              fontSize: 10,
              color: color.withValues(alpha: 0.8),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Subject section ──────────────────────────────────────

class _SubjectSection extends ConsumerWidget {
  final String subject;
  final List<QuizSummary> quizzes;
  final List<ArLessonRec> arLessons;
  final bool hideHeader; // ✨ New parameter to control header visibility
  final ValueChanged<String> onQuizTap;
  final ValueChanged<String> onArTap;
  final Map<String, Map<String, String>> audiosByLangById; // #8b
  final Map<String, List<String>> quizIdsByArId; // tree-linked quizzes
  // Life-size walk-in lessons: id -> space needed ('' if not given).
  final Map<String, String> walkInById;
  // Every subject's lessons (before the language/class filter), so a quiz
  // whose lesson sits under another subject name still waits for it.
  final Map<String, List<ArLessonRec>> allArBySubject;

  const _SubjectSection({
    required this.subject,
    required this.quizzes,
    required this.arLessons,
    this.hideHeader = false,
    required this.onQuizTap,
    required this.onArTap,
    this.audiosByLangById = const {},
    this.quizIdsByArId = const {},
    this.walkInById = const {},
    this.allArBySubject = const {},
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rebuild locks/badges whenever progress changes.
    ref.watch(moduleProgressTickProvider);
    // #8b: the student's chosen UI/narration language (for availability badge).
    final myLang = ref.watch(translationProvider).langCode.toLowerCase();
    final progress = ref.watch(moduleProgressStoreProvider);
    // A quiz left midway (saved on the phone) → "Continue · 4/10" on its tile.
    final prefs = ref.read(sharedPreferencesProvider);
    final me = ref.read(currentUserProvider)?.id ?? '';
    ({int answered, int total})? resumeOf(QuizSummary q) =>
        QuizResume.peek(prefs, QuizSets.idsOf(q.id), me);

    // AR-watch % needed to unlock a quiz. Dashboard-configurable; 85 until the
    // setting loads or if the fetch fails.
    final arWatchThreshold = ref.watch(arWatchThresholdProvider).maybeWhen(
          data: (v) => v,
          orElse: () => 85,
        );

    // Match each AR module to its quiz. Dashboard quizzes and AR modules have
    // DIFFERENT ids, so an id-only match never fired — every quiz fell through
    // to the ungated "standalone" list. Match by id first, then by topic
    // (both are tagged class → subject → topic on the dashboard; this section
    // is already one subject).
    final quizById = {for (final q in quizzes) q.id: q};
    final quizByTopic = <String, QuizSummary>{};
    for (final q in quizzes) {
      final k = _topicKey(q.topic);
      if (k.isNotEmpty) quizByTopic.putIfAbsent(k, () => q);
    }
    // 1) a quiz linked to this lesson's topic in the Curriculum tree (the
    //    tree decides), 2) same id, 3) same topic text.
    QuizSummary? quizFor(ArLessonRec ar) {
      for (final qid in quizIdsByArId[ar.id] ?? const <String>[]) {
        final q = quizById[qid];
        if (q != null) return q;
      }
      return quizById[ar.id] ?? quizByTopic[_topicKey(ar.topic)];
    }

    // A topic's quiz unlocks once ANY of that topic's modules is watched
    // past the threshold.
    bool topicWatched(ArLessonRec ar) {
      final k = _topicKey(ar.topic);
      final myQuiz = quizFor(ar)?.id;
      return arLessons.any((x) =>
          (x.id == ar.id ||
              (k.isNotEmpty && _topicKey(x.topic) == k) ||
              // modules linked to the same quiz in the tree count together
              (myQuiz != null && quizFor(x)?.id == myQuiz)) &&
          progress.arWatchedPct(x.id) >= arWatchThreshold);
    }

    final totalItems = quizzes.length + arLessons.length;

    return Semantics(
      header: true,
      label: context.trp(ref, 'student_subject_totalitems_items',
          '{subject}, {totalItems} items', {
        'subject': context.trText(ref, subject),
        'totalItems': totalItems.toString()
      }),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!hideHeader) // ✨ Only show header when 'All' is selected
            Padding(
              padding: const EdgeInsets.only(bottom: MitraSpacing.sm),
              child: Row(
                children: [
                  Text(
                    _emojiFor(subject),
                    style: const TextStyle(fontSize: 20),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      subject,
                      style: TextStyle(
                        fontFamily: 'Baloo2',
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface, // ✨ Themed
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: MitraColors.saffron.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(MitraRadius.pill),
                      border: Border.all(
                        color: MitraColors.saffron.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Text(
                      '$totalItems',
                      style: const TextStyle(
                        fontFamily: 'SpaceMono',
                        fontWeight: FontWeight.w700,
                        fontSize: 10,
                        color: MitraColors.saffron,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          // Gated modules, in list order. The first is always open; each later
          // one unlocks only when the previous module is mastered (quiz at the
          // dashboard's mastery %, 100 by default).
          ...() {
            final widgets = <Widget>[];
            final shownQuizIds = <String>{};
            bool prevMastered = true; // first module in the subject is open
            // The last openable module: a tabletop model and a life-size
            // walk-in of the same topic next to each other are ONE module seen
            // two ways — the second opens with the first and doesn't move the
            // chain (so "Walk inside" from the tabletop is never locked).
            String? prevTopic;
            bool prevWalkIn = false;
            bool prevUnlocked = true;
            for (int i = 0; i < arLessons.length; i++) {
              final ar = arLessons[i];

              // Rule 3: a "coming soon" scheduled teaser — show it greyed and
              // non-openable (name + lock only), and do NOT let it affect the
              // mastery chain or the first-module-open rule.
              if (ar.locked) {
                widgets.add(_ArTile(
                  lesson: ar,
                  onTap: (_) {},
                  unlocked: false,
                  bestPct: 0,
                  questionCount: 0,
                  completed: false,
                  comingSoon: true,
                  subjectEmoji: _emojiFor(subject),
                ));
                continue;
              }

              final walkIn = walkInById.containsKey(ar.id);
              final topicKey = _topicKey(ar.topic);
              final sameModule = (walkIn || prevWalkIn) &&
                  topicKey.isNotEmpty &&
                  topicKey == prevTopic;
              final unlocked =
                  sameModule ? prevUnlocked : ((i == 0) || prevMastered);
              final matchedQuiz = quizFor(ar);
              // Quiz results are stored under the QUIZ id.
              final best = progress.bestPct(matchedQuiz?.id ?? ar.id);
              // Quiz unlocks only after the AR narration is heard past the
              // dashboard-configured threshold (default 85%).
              final watched = topicWatched(ar);
              final qCount = matchedQuiz?.questionCount ?? 0;

              widgets.add(
                _ArTile(
                  lesson: ar,
                  onTap: onArTap,
                  unlocked: unlocked,
                  bestPct: best,
                  questionCount: qCount,
                  subjectEmoji: _emojiFor(subject),
                  walkInSpace: walkInById[ar.id],
                  // NEW until the student starts it (some narration heard or
                  // a quiz score).
                  isNew: unlocked &&
                      progress.arWatchedPct(ar.id) == 0 &&
                      best == 0,
                  // VIEWED badge only once the whole narration was heard.
                  completed: progress.arWatchedPct(ar.id) >= 100,
                  watchedPct: progress.arWatchedPct(ar.id),
                  watchThreshold: arWatchThreshold,
                  audioLabel: () {
                    final langs =
                        (audiosByLangById[ar.id] ?? const {}).keys.toSet();
                    if (langs.isEmpty) return '';
                    if (myLang.isNotEmpty && langs.contains(myLang)) {
                      return context.tr(
                          ref, 'student_your_language', 'Your language');
                    }
                    if (langs.contains('hi') || langs.contains('en')) {
                      return context.tr(
                          ref, 'student_hindi_english', 'Hindi/English');
                    }
                    return '';
                  }(),
                ),
              );

              // Once the module is unlocked, its quiz is ALWAYS shown. If the AR
              // hasn't been watched enough yet, the quiz appears greyed and
              // tapping it opens the "finish the AR first" dialog (Rule 1).
              if (unlocked &&
                  matchedQuiz != null &&
                  !shownQuizIds.contains(matchedQuiz.id)) {
                shownQuizIds.add(matchedQuiz.id);
                widgets.add(
                  _QuizTile(
                    quiz: matchedQuiz,
                    onTap: onQuizTap,
                    bestPct: best,
                    locked: !watched,
                    resume: resumeOf(matchedQuiz),
                    onLockedTap: () => _showWatchArFirstDialog(
                        context, arWatchThreshold, () => onArTap(ar.id)),
                  ),
                );
              }

              // A quiz linked to a module that is still locked must not leak
              // out as an open standalone tile below.
              if (matchedQuiz != null) shownQuizIds.add(matchedQuiz.id);

              // Chain: the next module needs THIS one mastered (its quiz at the
              // mastery %). A module with no quiz counts once it has been watched.
              if (!sameModule) {
                prevMastered = matchedQuiz != null
                    ? progress.isMastered(matchedQuiz.id)
                    : progress.arWatchedPct(ar.id) >= arWatchThreshold;
              }
              prevTopic = topicKey;
              prevWalkIn = walkIn;
              prevUnlocked = unlocked;
            }

            // Quizzes with no AR module in this list. One still linked to a
            // lesson (Curriculum tree link, same id, or same topic under the
            // same subject, any case) waits for that lesson's narration, even
            // when the lesson sits under another subject name or is hidden by
            // the language/class filter. Only a quiz with no lesson is open.
            final qSubject = _topicKey(subject);
            final myClass = ref.read(currentUserProvider)?.classGrade ?? '';
            for (final q in quizzes) {
              if (shownQuizIds.contains(q.id)) continue;
              final qTopic = _topicKey(q.topic);
              final linked = <ArLessonRec>[
                for (final e in allArBySubject.entries)
                  for (final x in e.value)
                    if (!x.locked &&
                        ((quizIdsByArId[x.id] ?? const <String>[])
                                .contains(q.id) ||
                            x.id == q.id ||
                            (qTopic.isNotEmpty &&
                                _topicKey(e.key) == qSubject &&
                                _topicKey(x.topic) == qTopic &&
                                _sameClass(x.classTag, myClass))))
                      x,
              ];
              final watchedAny = linked
                  .any((x) => progress.arWatchedPct(x.id) >= arWatchThreshold);
              widgets.add(
                _QuizTile(
                  quiz: q,
                  onTap: onQuizTap,
                  bestPct: progress.bestPct(q.id),
                  locked: linked.isNotEmpty && !watchedAny,
                  resume: resumeOf(q),
                  onLockedTap: linked.isEmpty
                      ? null
                      : () => _showWatchArFirstDialog(context, arWatchThreshold,
                          () => onArTap(linked.first.id)),
                ),
              );
            }
            return widgets;
          }(),
          const SizedBox(height: MitraSpacing.lg),
        ],
      ),
    );
  }
}

// ── Individual quiz tile ─────────────────────────────────

class _QuizTile extends StatelessWidget {
  final QuizSummary quiz;
  final ValueChanged<String> onTap;
  final int bestPct; // 0..100 — this student's best score on this module
  // Rule 1: when the AR hasn't been watched enough, the quiz shows greyed and
  // tapping it fires onLockedTap (the "watch the AR first" dialog) instead.
  final bool locked;
  final VoidCallback? onLockedTap;
  // Left midway: answered so far / questions → "Continue · 4/10".
  final ({int answered, int total})? resume;

  const _QuizTile({
    required this.quiz,
    required this.onTap,
    this.bestPct = 0,
    this.locked = false,
    this.onLockedTap,
    this.resume,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;

    return Semantics(
      button: true,
      label: '${quiz.title}. '
          '${quiz.questionCount} questions. '
          '${locked ? 'Locked. Finish the AR module first. ' : ''}'
          '${resume != null && !locked ? 'Half done: ${resume!.answered} of ${resume!.total} answered. ' : ''}'
          '${quiz.topic.isNotEmpty ? 'Topic: ${quiz.topic}.' : ''}'
          '${quiz.avgScore > 0 ? ' Average score ${quiz.avgScore.toStringAsFixed(0)} percent.' : ''}',
      child: ExcludeSemantics(
        child: Opacity(
          opacity: locked ? 0.5 : 1.0,
          child: GestureDetector(
            onTap: () => locked ? (onLockedTap?.call()) : onTap(quiz.id),
            child: Container(
              margin: const EdgeInsets.only(bottom: MitraSpacing.sm),
              padding: const EdgeInsets.all(MitraSpacing.lg),
              decoration: BoxDecoration(
                // ✨ Global Glass Theme Applied
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    onSurface.withValues(alpha: 0.08),
                    onSurface.withValues(alpha: 0.02),
                  ],
                ),
                borderRadius: BorderRadius.circular(MitraRadius.md),
                border: Border.all(color: onSurface.withValues(alpha: 0.15)),
              ),
              child: Row(
                children: [
                  _QuestionCountBadge(count: quiz.questionCount),
                  const SizedBox(width: MitraSpacing.md),
                  Expanded(
                    child: _QuizInfo(title: quiz.title, topic: quiz.topic),
                  ),
                  if (resume != null && !locked) ...[
                    const SizedBox(width: 8),
                    _ContinueChip(
                        answered: resume!.answered, total: resume!.total),
                  ] else if (bestPct > 0) ...[
                    const SizedBox(width: 8),
                    _ScoreBadge(pct: bestPct),
                  ] else if (quiz.avgScore > 0) ...[
                    const SizedBox(width: 8),
                    _AvgScoreChip(score: quiz.avgScore),
                  ],
                  const SizedBox(width: 8),
                  Icon(
                    locked ? Icons.lock_outline : Icons.arrow_forward_ios,
                    size: locked ? 16 : 14,
                    color: onSurface.withValues(alpha: 0.4),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// "Continue · 4/10": a quiz left midway (answers saved on the phone).
class _ContinueChip extends ConsumerWidget {
  final int answered;
  final int total;
  const _ContinueChip({required this.answered, required this.total});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: MitraColors.saffron.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(MitraRadius.pill),
        border: Border.all(color: MitraColors.saffron.withValues(alpha: 0.4)),
      ),
      child: Text(
        context.trp(ref, 'learn_quiz_continue', 'Continue · {done}/{total}',
            {'done': '$answered', 'total': '$total'}),
        style: const TextStyle(
            fontFamily: 'Baloo2',
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: MitraColors.saffron),
      ),
    );
  }
}

// ── AR Lesson tile (gated + badge + N-questions subtext) ─────────────────

class _ArTile extends ConsumerWidget {
  final ArLessonRec lesson;
  final ValueChanged<String> onTap;
  final bool unlocked; // false = greyed, tap shows "unlock" hint
  final int bestPct; // 0..100 best score on this module
  final int questionCount; // shown as "N questions" subtext
  final bool completed; // 100% AR narration heard → VIEWED badge
  final bool
      comingSoon; // Rule 3: scheduled teaser — "Coming soon", not openable
  final String audioLabel; // #8b: '' | 'Your language' | 'Hindi/English'
  // Highest % of this module's narration heard so far (3D view + AR room
  // combined — both save to the same value), and the % the quiz needs.
  final int watchedPct;
  final int watchThreshold;
  final String subjectEmoji; // the module's subject icon
  final bool isNew; // unlocked, not started yet → glow + NEW badge
  // Life-size walk-in model: the open space it needs ('' if not given);
  // null for an ordinary (tabletop) model.
  final String? walkInSpace;

  const _ArTile({
    required this.lesson,
    required this.onTap,
    this.unlocked = true,
    this.bestPct = 0,
    this.questionCount = 0,
    this.completed = false,
    this.comingSoon = false,
    this.audioLabel = '',
    this.watchedPct = 0,
    this.watchThreshold = 85,
    this.subjectEmoji = '📖',
    this.isNew = false,
    this.walkInSpace,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    // Quiz % that unlocks the next module (dashboard setting, cached).
    final masteryPct = ref.watch(moduleProgressStoreProvider).masteryPct;

    final subtext = questionCount > 0
        ? '${lesson.topic.isNotEmpty ? '${lesson.topic} · ' : ''}${questionCount == 1 ? context.tr(ref, 'student_1_question', '1 question') : context.trp(ref, 'student_n_questions', '{count} questions', {
                'count': '$questionCount'
              })}'
        : lesson.topic;
    final audioNote = audioLabel.isEmpty ? '' : ' · 🔊 $audioLabel';

    final card = Container(
      // A NEW tile gets its gap from _NewGlow, so the glow hugs the card.
      margin: isNew ? null : const EdgeInsets.only(bottom: MitraSpacing.sm),
      padding: const EdgeInsets.all(MitraSpacing.lg),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            MitraColors.sky.withValues(alpha: unlocked ? 0.15 : 0.05),
            onSurface.withValues(alpha: 0.03),
          ],
        ),
        borderRadius: BorderRadius.circular(MitraRadius.md),
        border: Border.all(
          color: MitraColors.sky.withValues(alpha: unlocked ? 0.3 : 0.12),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color:
                      MitraColors.sky.withValues(alpha: unlocked ? 0.2 : 0.08),
                  borderRadius: BorderRadius.circular(MitraRadius.sm),
                  border:
                      Border.all(color: MitraColors.sky.withValues(alpha: 0.3)),
                ),
                alignment: Alignment.center,
                child: Text(
                  unlocked ? subjectEmoji : '🔒',
                  style: const TextStyle(fontSize: 24),
                ),
              ),
              const SizedBox(width: MitraSpacing.md),
              Expanded(
                child: _QuizInfo(
                  title: lesson.title,
                  topic: comingSoon
                      ? context.tr(ref, 'student_coming_soon', 'Coming soon')
                      : unlocked
                          ? subtext + audioNote
                          : context.trp(
                              ref,
                              'student_score_pct_on_the_previous_module',
                              'Score {need}% on the previous module to unlock',
                              {'need': '$masteryPct'}),
                ),
              ),
              const SizedBox(width: 8),
              // "NEW" badge: unlocked and not started yet.
              if (isNew) ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: MitraColors.saffron,
                    borderRadius: BorderRadius.circular(MitraRadius.pill),
                  ),
                  child: Text(
                    context.tr(ref, 'student_new_badge', 'NEW'),
                    style: const TextStyle(
                        fontFamily: 'SpaceMono',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: Colors.white),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              // "VIEWED" badge once 100% of the narration has been heard.
              if (completed) ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: MitraColors.emerald.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(MitraRadius.pill),
                    border: Border.all(
                        color: MitraColors.emerald.withValues(alpha: 0.35)),
                  ),
                  child: Text(
                    // Tick stays in code: MT read "✓" as the letter "Y".
                    '✓ ${context.tr(ref, 'student_viewed', 'VIEWED')}',
                    style: TextStyle(
                        fontFamily: 'SpaceMono',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: MitraColors.emerald),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              // Badge: 100% once mastered, otherwise best % so far (if attempted).
              if (bestPct > 0) ...[
                _ScoreBadge(pct: bestPct),
                const SizedBox(width: 8),
              ],
              if (unlocked)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: MitraColors.sky.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(MitraRadius.pill),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.view_in_ar, size: 14, color: Colors.black87),
                      SizedBox(width: 4),
                      Text(
                        context.tr(ref, 'student_view_3d', 'View 3D'),
                        style: TextStyle(
                          fontFamily: 'Baloo2',
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: Colors.black87,
                        ),
                      ),
                    ],
                  ),
                )
              else
                Icon(
                  Icons.lock_outline,
                  size: 18,
                  color: onSurface.withValues(alpha: 0.4),
                ),
            ],
          ),
          // Walk-in · life-size: tells it apart from the same topic's
          // tabletop model before the student opens it.
          if (walkInSpace != null && !comingSoon) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: MitraColors.saffron.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(MitraRadius.pill),
                  border: Border.all(
                      color: MitraColors.saffron.withValues(alpha: 0.35)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.directions_walk,
                        size: 14, color: MitraColors.saffron),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        walkInSpace!.isEmpty
                            ? context.tr(ref, 'student_walkin_badge',
                                'Walk-in · life-size')
                            : context.trp(
                                ref,
                                'student_walkin_badge_space',
                                'Walk-in · life-size · about {space}',
                                {'space': walkInSpace!}),
                        style: const TextStyle(
                            fontFamily: 'Baloo2',
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: MitraColors.saffron),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          // Viewing progress: how much of the narration has been heard and
          // whether that's enough to open the quiz.
          if (unlocked && !comingSoon) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(MitraRadius.pill),
              child: LinearProgressIndicator(
                value: watchedPct.clamp(0, 100) / 100,
                minHeight: 6,
                backgroundColor: onSurface.withValues(alpha: 0.08),
                color: watchedPct >= watchThreshold
                    ? MitraColors.emerald
                    : MitraColors.sky,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              // Two short strings, one number each, so translation can't
              // swap the watched % and the required %.
              '${context.trp(ref, 'student_watched_pct', 'Watched {pct}%', {
                    'pct': '$watchedPct'
                  })}'
              ' · '
              '${watchedPct >= watchThreshold ? context.tr(ref, 'student_quiz_unlocked', 'Quiz unlocked') : context.trp(ref, 'student_quiz_unlocks_at', 'Quiz unlocks at {need}%', {
                      'need': '$watchThreshold'
                    })}',
              style: TextStyle(
                fontFamily: 'Mukta',
                fontSize: 11,
                color: watchedPct >= watchThreshold
                    ? MitraColors.emerald
                    : onSurface.withValues(alpha: 0.6),
              ),
            ),
          ],
        ],
      ),
    );

    return Semantics(
      button: true,
      label: comingSoon
          ? context.trp(
              ref,
              'student_coming_soon_title_not_yet_available',
              'Coming soon: {title}. Not yet available.',
              {'title': lesson.title})
          : unlocked
              ? context.trp(ref, 'student_3d_lesson_title',
                  '3D Lesson: {title}', {'title': lesson.title})
              : context.trp(
                  ref,
                  'student_locked_title_score_pct_on_the',
                  'Locked: {title}. Score {need}% on the previous module to unlock.',
                  {'title': lesson.title, 'need': '$masteryPct'}),
      child: ExcludeSemantics(
        child: GestureDetector(
          // Locked tiles do nothing on tap (the hint is already visible).
          onTap: unlocked ? () => onTap(lesson.id) : null,
          child: Opacity(
              opacity: unlocked ? 1.0 : 0.6,
              child: isNew ? _NewGlow(child: card) : card),
        ),
      ),
    );
  }
}

// ── Soft pulsing saffron glow around a newly unlocked module ──────────────
class _NewGlow extends StatefulWidget {
  final Widget child;
  const _NewGlow({required this.child});

  @override
  State<_NewGlow> createState() => _NewGlowState();
}

class _NewGlowState extends State<_NewGlow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced motion → a steady glow instead of a pulse.
    if (MediaQuery.of(context).disableAnimations) {
      _c.value = 0.6;
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        child: widget.child,
        builder: (_, child) => Padding(
          padding: const EdgeInsets.only(bottom: MitraSpacing.sm),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(MitraRadius.md),
              boxShadow: [
                BoxShadow(
                  color: MitraColors.saffron
                      .withValues(alpha: 0.25 + 0.35 * _c.value),
                  blurRadius: 10 + 10 * _c.value,
                  spreadRadius: 1 + 2 * _c.value,
                  // Outside only: the tile is see-through, so a normal
                  // shadow would tint the whole card orange.
                  blurStyle: BlurStyle.outer,
                ),
              ],
            ),
            child: child,
          ),
        ),
      );
}

// ── Score badge (mastered, or best % so far) ──────────────
class _ScoreBadge extends ConsumerWidget {
  final int pct;
  const _ScoreBadge({required this.pct});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mastered = pct >= ref.watch(moduleProgressStoreProvider).masteryPct;
    final color = mastered ? MitraColors.emerald : MitraColors.saffron;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(MitraRadius.pill),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        mastered
            // Tick stays in code (MT reads "✓" as the letter "Y").
            ? '✓ ${context.trp(ref, 'student_mastered_pct', 'MASTERED {pct}%', {
                    'pct': '$pct'
                  })}'
            : '$pct%',
        style: TextStyle(
          fontFamily: 'SpaceMono',
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

// ── Extracted sub-widgets ────────────────────────────────

class _QuestionCountBadge extends ConsumerWidget {
  final int count;
  const _QuestionCountBadge({required this.count});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: MitraColors.indigoLight.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(MitraRadius.sm),
        border: Border.all(
          color: MitraColors.indigoLight.withValues(alpha: 0.25),
        ),
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$count',
            style: const TextStyle(
              fontFamily: 'Baloo2',
              fontWeight: FontWeight.w800,
              fontSize: 16,
              color: MitraColors.indigoLight,
            ),
          ),
          Text(
            context.tr(ref, 'student_qs', 'Qs'),
            style: TextStyle(
              fontFamily: 'Mukta',
              fontSize: 9,
              color: MitraColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _QuizInfo extends StatelessWidget {
  final String title;
  final String topic;
  const _QuizInfo({required this.title, required this.topic});

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(
      context,
    ).colorScheme.onSurface; // ✨ Automatically adapts

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: 'Baloo2',
            fontWeight: FontWeight.w700,
            fontSize: 15,
            color: onSurface,
          ),
        ),
        if (topic.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            topic,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'Mukta',
              fontSize: 12,
              color: onSurface.withValues(alpha: 0.6),
            ),
          ),
        ],
      ],
    );
  }
}

class _AvgScoreChip extends ConsumerWidget {
  final double score;
  const _AvgScoreChip({required this.score});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: MitraColors.emerald.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(MitraRadius.pill),
        border: Border.all(color: MitraColors.emerald.withValues(alpha: 0.25)),
      ),
      child: Text(
        context.trp(ref, 'student_avg_v1', 'avg {v1}%',
            {'v1': score.toStringAsFixed(0)}),
        style: const TextStyle(
          fontFamily: 'SpaceMono',
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: MitraColors.emerald,
        ),
      ),
    );
  }
}

// ── Error state (distinct from empty — shows ⚠️) ────────

class _ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorState({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(MitraSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('⚠️', style: TextStyle(fontSize: 48)),
            const SizedBox(height: MitraSpacing.md),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: 'Mukta',
                fontSize: 14,
                color: MitraColors.textMuted,
              ),
            ),
            const SizedBox(height: MitraSpacing.lg),
            _RetryButton(onTap: onRetry),
          ],
        ),
      ),
    );
  }
}

// ── Shared retry button ──────────────────────────────────

class _RetryButton extends ConsumerWidget {
  final VoidCallback onTap;
  const _RetryButton({required this.onTap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return GestureDetector(
      onTap: onTap,
      child: Semantics(
        button: true,
        label: context.tr(
            ref, 'student_retry_loading_quizzes', 'Retry loading quizzes'),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          decoration: BoxDecoration(
            color: MitraColors.saffron.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(MitraRadius.pill),
            border: Border.all(
              color: MitraColors.saffron.withValues(alpha: 0.35),
            ),
          ),
          child: Text(
            context.tr(ref, 'btn_retry', 'Retry'),
            style: TextStyle(
              fontFamily: 'Baloo2',
              fontWeight: FontWeight.w700,
              fontSize: 14,
              color: MitraColors.saffron,
            ),
          ),
        ),
      ),
    );
  }
}
