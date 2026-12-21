// ═══════════════════════════════════════════════════════
// SCREEN: Quiz Screen
// Features: answer reveal, explanation, dot indicators,
//           locked options after answer, question review
// ═══════════════════════════════════════════════════════

import 'dart:async';
import 'dart:convert'; // saved progress (JSON)
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../constants/pref_keys.dart';
import 'package:flutter/services.dart'; // ✨ REQUIRED FOR HAPTIC BUZZER
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../widgets/mitra_scaffold.dart';
import '../../widgets/language_alphabet_background.dart';
import '../../constants/colors.dart';
import '../../services/quiz_offline_service.dart';
import '../../stores/module_progress_store.dart';
import '../../stores/quiz_pack_store.dart';
import '../../models/quiz_model.dart';
import '../../demo/demo_data.dart';
import '../../theme/theme_provider.dart';
import '../../providers/telemetry_provider.dart';
import '../../stores/auth_store.dart';
import '../../services/geo_state_service.dart';
import '../../services/achievement_engine.dart'; // ✨ Added Engine Import
import '../../providers/tr_ext.dart';
import '../../providers/translation_provider.dart'; // language taken
import '../../fun/fun_cards.dart'; // markEngaged (meets the subject hero)
import 'quiz_rounds.dart'; // picture + sequence rounds
import '../../widgets/math_text.dart'; // x², H₂O, fractions, roots
import '../../services/quiz_exit_lock.dart'; // ask before leaving mid-quiz
import '../../services/quiz_resume.dart'; // half-done quiz: resume, 7-day reset

class QuizScreen extends ConsumerStatefulWidget {
  final String quizId;
  const QuizScreen({super.key, required this.quizId});

  @override
  ConsumerState<QuizScreen> createState() => _QuizScreenState();
}

class _QuizScreenState extends ConsumerState<QuizScreen>
    with SingleTickerProviderStateMixin {
  List<QuizQuestion> _questions = [];
  int _current = 0;
  int? _selected;
  bool _loading = true;
  int _score = 0;
  bool _answered = false;
  bool _canAdvance = false; // ✨ NEW: Locks the next button to enforce reading
  bool _locked =
      false; // true from the first question until the last is answered
  bool _askingLeave = false; // the "Leave the quiz?" check is open
  DateTime _quizStartTime = DateTime.now();
  DateTime _questionStartTime = DateTime.now();

  final List<int?> _studentAnswers = [];
  final List<Map<String, dynamic>> _mcqResponses = [];
  List<int>?
      _seqOrder; // sequence round: the order tapped so far (complete) or null

  // ✨ Flash Animation Controllers
  late AnimationController _flashCtrl;
  late Animation<Color?> _flashColor;

  @override
  void initState() {
    super.initState();
    _loadQuiz();

    _flashCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 150));
    _flashColor = ColorTween(
      begin: Colors.transparent,
      end: Colors.red.withValues(alpha: 0.65),
    ).animate(_flashCtrl);
  }

  @override
  void dispose() {
    _setLock(false);
    _flashCtrl.dispose();
    super.dispose();
  }

  // ── Leaving midway: ask first, then save and go ─────────────────────────
  // While the quiz runs, back / back gesture / ✕ ask "Leave the quiz?". The
  // answers given so far are saved; opening the quiz again continues at the
  // first unanswered question (answered ones stay as given — one try each).
  void _setLock(bool on) {
    _locked = on;
    QuizExitLock.active = on;
    QuizExitLock.onBlocked = on ? _confirmLeave : null;
  }

  /// The question the student will continue from (1-based).
  int get _resumeAt {
    final i = _studentAnswers.indexWhere((a) => a == null);
    return (i < 0 ? _questions.length - 1 : i) + 1;
  }

  Future<void> _confirmLeave() async {
    if (!mounted) return;
    // Back pressed while the check is open: same as "Stay".
    if (_askingLeave) {
      Navigator.of(context, rootNavigator: true).maybePop();
      return;
    }
    _askingLeave = true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ref.trNow('quiz_leave_title', 'Leave the quiz?')),
        content: Text(ref.trpNow(
            'quiz_leave_body',
            "Your answers are saved. Open this quiz again within 7 days to continue from question {n}.",
            {'n': '$_resumeAt'})),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ref.trNow('quiz_leave_stay', 'Stay')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ref.trNow('quiz_leave_go', 'Leave')),
          ),
        ],
      ),
    );
    _askingLeave = false;
    if (leave != true || !mounted) return;
    // Answers are saved after each one; save again so the 7 days count
    // from leaving.
    if (_studentAnswers.any((a) => a != null)) await _saveProgress();
    if (!mounted) return;
    setState(() => _setLock(false));
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/student/learn');
    }
  }

  void _showRule({bool resumed = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 3),
      backgroundColor: Colors.black.withValues(alpha: 0.85),
      content: Row(children: [
        const Icon(Icons.info_outline, color: Colors.white, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            resumed
                ? ref.trNow('quiz_resumed_rule',
                    'Resuming your quiz — answers already given stay as they are.')
                : ref.trNow('quiz_start_rule',
                    "One try per question. If you leave, you'll continue from here next time."),
            style: const TextStyle(
                color: Colors.white, fontFamily: 'Mukta', fontSize: 13),
          ),
        ),
      ]),
    ));
  }

  Future<void> _playEmergencyFlash() async {
    for (int i = 0; i < 3; i++) {
      HapticFeedback.heavyImpact();
      await _flashCtrl.forward();
      await _flashCtrl.reverse();
    }
  }

  // ── Leaving or closing the app mid-quiz resumes it (no second try) ──────
  // The answers given so far are saved after every answer. Reopening the quiz
  // continues at the first unanswered question; answered ones stay as given.
  // A save older than 7 days is dropped (QuizResume.maxAge): a fresh start.
  // One quiz, many languages: results, resume and analytics use the set key.
  String get _qid => QuizSets.keyOf(widget.quizId);

  String get _progressKey => QuizResume.keyFor(_qid);
  // Saved before this update (under the language copy's own id).
  String get _oldProgressKey =>
      '${PrefKeys.quizInProgressPrefix}${widget.quizId}';

  Future<void> _saveProgress() async {
    if (kPresentationMode || _questions.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _progressKey,
          jsonEncode({
            'student': ref.read(currentUserProvider)?.id ?? '',
            'n': _questions.length,
            'answers': _studentAnswers,
            'score': _score,
            'responses': _mcqResponses,
            // Time spent answering so far (not wall-clock), so a resumed
            // quiz doesn't count the time the app was closed.
            'elapsed_s': DateTime.now().difference(_quizStartTime).inSeconds,
            'saved_at': DateTime.now().millisecondsSinceEpoch, // 7-day reset
          }));
    } catch (_) {/* not saved: the quiz simply runs on */}
  }

  Future<void> _clearProgress() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_progressKey);
      await prefs.remove(_oldProgressKey);
    } catch (_) {}
  }

  /// Puts back the answers saved before the app closed. Returns how many
  /// questions were already answered (0 = a fresh start).
  Future<int> _restoreProgress() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw =
          prefs.getString(_progressKey) ?? prefs.getString(_oldProgressKey);
      if (raw == null) return 0;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final answers = (m['answers'] as List?) ?? const [];
      final me = ref.read(currentUserProvider)?.id ?? '';
      // Another student, the quiz changed since, or left over 7 days ago:
      // start fresh.
      if (m['student'] != me ||
          QuizResume.expired(m) ||
          m['n'] != _questions.length ||
          answers.length != _questions.length) {
        await _clearProgress();
        return 0;
      }
      var done = 0;
      while (done < answers.length && answers[done] is int) {
        _studentAnswers[done] = answers[done] as int;
        done++;
      }
      _score = (m['score'] as num?)?.toInt() ?? 0;
      _mcqResponses.addAll(((m['responses'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e)));
      final spent = (m['elapsed_s'] as num?)?.toInt();
      final started = (m['started'] as num?)?.toInt(); // saved before update
      if (spent != null && spent >= 0) {
        _quizStartTime = DateTime.now().subtract(Duration(seconds: spent));
      } else if (started != null) {
        _quizStartTime = DateTime.fromMillisecondsSinceEpoch(started);
      }
      return done;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _loadQuiz() async {
    // Presentation mode: play seeded questions for THIS quiz id, no network.
    if (kPresentationMode) {
      final demo = kDemoQuestions[widget.quizId];
      setState(() {
        _questions = List.from(demo ?? _mockQuestions);
        _studentAnswers.addAll(List.filled(_questions.length, null));
        _loading = false;
        _quizStartTime = DateTime.now();
      });
      return;
    }
    // Read questions from the on-device quiz pack. The pack is downloaded ONCE
    // per state (questions are fixed for the year) and cached on the device, so
    // taking a quiz makes NO network call. Only results sync back (batched).
    try {
      // GPS-detected licensed state (same source as content), not just profile.
      final state = ref.read(effectiveStateProvider);
      final store = ref.read(quizPackStoreProvider);
      await store.ensurePack(state); // no-op if already on the device
      var loaded = await store.questionsFor(widget.quizId);
      // Stale-pack guard: a pack cached BEFORE this quiz was published won't
      // contain it. If the quiz is missing, force one fresh download and retry
      // so newly-published quizzes appear without a reinstall.
      if (loaded.isEmpty) {
        await store.refresh(state);
        loaded = await store.questionsFor(widget.quizId);
      }
      if (!mounted) return; // left the quiz while it was loading
      setState(() {
        _questions = List.from(loaded); // may be empty → clean empty state
        _studentAnswers.addAll(List.filled(_questions.length, null));
        _loading = false;
        _quizStartTime = DateTime.now();
      });
      // A real quiz: leaving midway asks first (answers are kept).
      if (_questions.isNotEmpty) {
        final done = await _restoreProgress();
        if (!mounted) return;
        final all = done >= _questions.length;
        setState(() {
          _setLock(true);
          if (done > 0) {
            // Answered questions stay as given; continue after them.
            _current = all ? _questions.length - 1 : done;
            _answered = all;
            _selected = all ? _studentAnswers[_current] : null;
            _questionStartTime = DateTime.now();
          }
        });
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _showRule(resumed: done > 0));
        // Closed after the last answer but before the result: submit now.
        if (all) WidgetsBinding.instance.addPostFrameCallback((_) => _next());
      }
    } catch (_) {
      // Pack missing/unreadable → show the clean empty state, not demo content.
      if (!mounted) return;
      setState(() {
        _questions = const [];
        _loading = false;
        _quizStartTime = DateTime.now();
      });
    }
  }

  static final _mockQuestions = [
    const QuizQuestion(
      questionText: 'Which organelle is called the powerhouse of the cell?',
      options: ['Nucleus', 'Mitochondria', 'Ribosome', 'Chloroplast'],
      correctAnswerIndex: 1,
      explanation:
          'The mitochondria produces ATP energy for the cell through cellular respiration.',
    ),
    const QuizQuestion(
      questionText: 'What is the chemical formula for water?',
      options: ['CO₂', 'H₂O₂', 'H₂O', 'NaCl'],
      correctAnswerIndex: 2,
      explanation: 'Water is made of 2 hydrogen atoms and 1 oxygen atom — H₂O.',
    ),
    const QuizQuestion(
      questionText: 'How many planets are in our solar system?',
      options: ['7', '8', '9', '10'],
      correctAnswerIndex: 1,
      explanation:
          'There are 8 planets. Pluto was reclassified as a dwarf planet in 2006.',
    ),
  ];

  // Called when student taps an option — locks in the answer and reveals result
  void _selectAnswer(int idx) {
    if (_answered) return;
    final timeMs = DateTime.now().difference(_questionStartTime).inMilliseconds;
    final q = _questions[_current];
    final isCorrect = idx == q.correctAnswerIndex;
    if (_current == 0) markEngaged(ref, _qid);
    setState(() {
      _selected = idx;
      _answered = true;
      _canAdvance =
          !isCorrect; // ✨ Instantly advance on wrong, lock on correct!
      _studentAnswers[_current] = idx;
      if (isCorrect) _score++;
      _mcqResponses.add({
        'question_id': 'q${_current + 1}',
        // A–D for normal and picture questions; for a sequence, the steps in
        // the order chosen (1 = first right step), e.g. "2-1-3-4".
        'answer': q.isSequence
            ? decodeOrder(idx, q.options.length).map((i) => i + 1).join('-')
            : String.fromCharCode(65 + idx),
        if (q.kind != QuizKind.mcq) 'type': q.kind.name,
        'correct': isCorrect,
        'time_ms': timeMs,
      });
    });
    unawaited(_saveProgress()); // closing the app now resumes here

    if (isCorrect) {
      // ✨ Forces the student to read the dynamic explanation before advancing
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) {
          setState(() {
            _canAdvance = true;
          });
        }
      });
    } else {
      // ✨ Trigger flash & haptic feedback on wrong answer
      _playEmergencyFlash();
    }
  }

  void _next() {
    if (!_answered) return;

    if (_current < _questions.length - 1) {
      setState(() {
        _current++;
        _selected = null;
        _seqOrder = null;
        _answered = false;
        _questionStartTime = DateTime.now();
      });
    } else {
      // Submit
      final durationSeconds =
          DateTime.now().difference(_quizStartTime).inSeconds;
      final xpEarned = _score * 50;

      // Recorded locally only — no network call here. A background
      // scheduler (quiz_offline_service.dart) batches this with other
      // attempts and sends them together, once a day.
      final user = ref.read(currentUserProvider);
      unawaited(QuizOfflineDb.instance.recordAttempt(
        quizId: _qid, // one quiz across languages
        studentId: user?.id ?? 'anonymous',
        state: user?.assignedState ?? '',
        district: user?.assignedDistrict ?? '',
        classGrade: user?.classGrade ?? '',
        score: _score,
        maxScore: _questions.length,
        questionsAttempted: _questions.length,
        correctAnswers: _score,
        timeTakenSecs: durationSeconds,
        appLanguage: QuizSets.languageOf(widget.quizId) ??
            ref.read(translationProvider).langCode,
      ));

      // Gating: keep the BEST percentage for this module (quizId == module id).
      // 100% unlocks the next module in the Learn list. This is device-local;
      // the raw attempt above already syncs to the cloud via the batch service.
      final mps = ref.read(moduleProgressStoreProvider);
      unawaited(mps.recordQuiz(_qid, _score, _questions.length));

      // Analytics-grade telemetry → quiz_attempts + sessions (Excel + PPT).
      final telemetry = ref.read(telemetryServiceProvider);
      unawaited(telemetry?.logQuizSubmit(
            quizId: _qid, // one quiz across languages
            quizTitle: _qid, // title not held on screen; id is the stable key
            quizLanguage: QuizSets.languageOf(widget.quizId),
            correctAnswers: _score,
            totalQuestions: _questions.length,
            durationSeconds: durationSeconds,
            completed: true,
            mcqResponses: _mcqResponses,
          ) ??
          Future.value());
      // Persist the attempt so a passed quiz re-opens in review (no re-answering).
      unawaited(mps.saveQuizAttempt(
        id: _qid,
        answers: _studentAnswers,
        correct: _questions.map((q) => q.correctAnswerIndex).toList(),
        questionTexts: _questions.map((q) => q.questionText).toList(),
        options: _questions.map((q) => q.options).toList(),
        explanations: _questions.map((q) => q.explanation).toList(),
        meta: _questions.map((q) => q.meta()).toList(),
      ));
      ref.read(moduleProgressTickProvider.notifier).state++;

      // ✨ 2. Evaluate Quiz Achievements locally!
      final percentageScore = (_score / _questions.length) * 100;
      final isPerfect = _score == _questions.length;

      if (percentageScore >= 60.0) {
        unawaited(ref.read(achievementEngineProvider).recordQuizPass(
              _qid,
              perfectScore: isPerfect,
            ));
      }

      // Every question answered: unlock. The result REPLACES the quiz, so
      // back from the result never returns into the finished quiz.
      _setLock(false);
      unawaited(_clearProgress());
      context.pushReplacement('/quiz-result', extra: {
        'score': _score,
        'total': _questions.length,
        'xpEarned': xpEarned,
        'quizId': widget.quizId,
        'questions': _questions,
        'studentAnswers': _studentAnswers,
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeTheme = ref.watch(themeProvider);
    final themeHighlight = ThemeHelper.getActiveHighlight(activeTheme);
    final isDark = !ThemeHelper.isLightTheme(activeTheme);

    if (_loading) {
      // Use a Stack so the background animation shows during loading too.
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            const Positioned.fill(child: LanguageAlphabetBackground()),
            Center(
              child: CircularProgressIndicator(color: themeHighlight),
            ),
          ],
        ),
      );
    }

    // Clean empty state: the dashboard has not published a quiz for this module
    // yet (or the pack hasn't reached this device). Never show demo questions.
    if (_questions.isEmpty) {
      return Stack(
        children: [
          const Positioned.fill(child: LanguageAlphabetBackground()),
          MitraScaffold(
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              leading: IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => context.pop(),
              ),
            ),
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('📝', style: TextStyle(fontSize: 56)),
                    const SizedBox(height: 16),
                    Text(
                      context.tr(ref, 'learn_no_quiz', 'No quiz yet'),
                      style: const TextStyle(
                          fontFamily: 'Baloo2',
                          fontWeight: FontWeight.w800,
                          fontSize: 20,
                          color: MitraColors.textPrimary),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      context.tr(ref, 'quiz_no_quiz_body',
                          "This module's quiz will appear here once it is released."),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontFamily: 'Mukta',
                          fontSize: 14,
                          color: MitraColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    final q = _questions[_current];
    final progress = (_current + 1) / _questions.length;

    final isCorrect = _selected == q.correctAnswerIndex;

    // Quiz screens live outside StudentShell so they don't inherit its
    // LanguageAlphabetBackground. We add it here as the first Stack layer
    // so the background animation is consistent with the rest of the app.
    return Stack(
      children: [
        // Back gesture / system back while the quiz runs → "Leave the quiz?".
        PopScope(
          canPop: !_locked,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_confirmLeave());
          },
          child: const SizedBox.shrink(),
        ),
        const Positioned.fill(child: LanguageAlphabetBackground()),
        MitraScaffold(
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            title: Text(
              context.trp(
                  ref, 'quiz_question_of', 'Question {current}/{total}', {
                'current': '${_current + 1}',
                'total': '${_questions.length}'
              }),
              style: const TextStyle(
                  fontFamily: 'Baloo2',
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                  color: Colors.white),
            ),
            // ✕ while the quiz runs asks "Leave the quiz?" (answers kept).
            leading: IconButton(
                tooltip: ref.trNow('quiz_leave_tip', 'Leave the quiz'),
                icon: const Icon(Icons.close, color: Colors.white70),
                onPressed: () => _locked ? _confirmLeave() : context.pop()),
          ),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(
                MitraSpacing.lg, 0, MitraSpacing.lg, MitraSpacing.lg),
            child: Column(
              children: [
                // ── Progress bar ──────────────────────────
                ClipRRect(
                  borderRadius: BorderRadius.circular(MitraRadius.pill),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    backgroundColor:
                        MitraColors.bgSurface.withValues(alpha: 0.5),
                    valueColor: AlwaysStoppedAnimation<Color>(themeHighlight),
                  ),
                ),

                const SizedBox(height: 12),

                // ── Question dot indicators ───────────────
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(_questions.length, (i) {
                    Color dotColor;
                    if (i < _current) {
                      // Already answered
                      final wasCorrect = _studentAnswers[i] ==
                          _questions[i].correctAnswerIndex;
                      dotColor = wasCorrect
                          ? MitraColors.emerald
                          : MitraColors.crimson;
                    } else if (i == _current) {
                      dotColor = themeHighlight;
                    } else {
                      dotColor = Colors.white.withValues(alpha: 0.2);
                    }
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: i == _current ? 20 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: dotColor,
                        borderRadius: BorderRadius.circular(MitraRadius.pill),
                      ),
                    );
                  }),
                ),

                const SizedBox(height: MitraSpacing.lg),

                // ── Scrollable content ────────────────────
                Expanded(
                  child: CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          children: [
                            // Question card
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(MitraSpacing.xl),
                              decoration: BoxDecoration(
                                color:
                                    MitraColors.bgCard.withValues(alpha: 0.8),
                                borderRadius:
                                    BorderRadius.circular(MitraRadius.lg),
                                border: Border.all(
                                    color: MitraColors.border
                                        .withValues(alpha: 0.2)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (q.questionImage != null)
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(bottom: 12),
                                      child: GestureDetector(
                                        onTap: () => showQuizImageZoom(
                                            context, q.questionImage!),
                                        child: Stack(children: [
                                          ClipRRect(
                                            borderRadius: BorderRadius.circular(
                                                MitraRadius.sm),
                                            child: Container(
                                              width: double.infinity,
                                              color: Colors.white,
                                              child: QuizImage(
                                                  url: q.questionImage!,
                                                  height: 170),
                                            ),
                                          ),
                                          Positioned(
                                            right: 0,
                                            bottom: 0,
                                            child: QuizZoomButton(
                                                url: q.questionImage!),
                                          ),
                                        ]),
                                      ),
                                    ),
                                  MathText(
                                    q.questionText,
                                    style: const TextStyle(
                                        fontFamily: 'Baloo2',
                                        fontWeight: FontWeight.w600,
                                        fontSize: 18,
                                        color: Colors.white,
                                        height: 1.4),
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: MitraSpacing.lg),

                            // ── Options ───────────────────────
                            if (q.isPicture)
                              PictureOptions(
                                question: q,
                                selected: _selected,
                                answered: _answered,
                                onTap: _selectAnswer,
                                highlight: themeHighlight,
                                isDark: isDark,
                              )
                            else if (q.isSequence)
                              SequenceBoard(
                                key: ValueKey('seq_$_current'),
                                question: q,
                                result: _answered && _selected != null
                                    ? decodeOrder(_selected!, q.options.length)
                                    : null,
                                onOrder: (o) => setState(() => _seqOrder = o),
                                highlight: themeHighlight,
                                isDark: isDark,
                              )
                            else
                              ...List.generate(q.options.length, (i) {
                                final isSelected = _selected == i;
                                final isCorrect = i == q.correctAnswerIndex;
                                final showResult = _answered;

                                Color borderColor;
                                Color bgColor;
                                Color textColor;
                                Color letterBg;
                                Color letterText;

                                if (!showResult) {
                                  borderColor = isSelected
                                      ? themeHighlight
                                      : MitraColors.border
                                          .withValues(alpha: 0.2);
                                  bgColor = isSelected
                                      ? themeHighlight.withValues(alpha: 0.15)
                                      : MitraColors.bgCard
                                          .withValues(alpha: 0.5);
                                  textColor = isSelected
                                      ? themeHighlight
                                      : (isDark
                                          ? Colors.white
                                          : const Color(0xFF1A1A2E));
                                  letterBg = isSelected
                                      ? themeHighlight
                                      : MitraColors.bgSurface;
                                  letterText = isSelected
                                      ? Colors.black
                                      : (isDark
                                          ? Colors.white70
                                          : const Color(0xB31A1A2E));
                                } else if (isSelected && isCorrect) {
                                  borderColor = MitraColors.emerald;
                                  bgColor = MitraColors.emerald
                                      .withValues(alpha: 0.15);
                                  textColor = MitraColors.emerald;
                                  letterBg = MitraColors.emerald;
                                  letterText = Colors.white;
                                } else if (isSelected && !isCorrect) {
                                  borderColor = MitraColors.crimson;
                                  bgColor = MitraColors.crimson
                                      .withValues(alpha: 0.12);
                                  textColor = MitraColors.crimson;
                                  letterBg = MitraColors.crimson;
                                  letterText = Colors.white;
                                } else {
                                  borderColor =
                                      MitraColors.border.withValues(alpha: 0.1);
                                  bgColor =
                                      MitraColors.bgCard.withValues(alpha: 0.2);
                                  textColor =
                                      Colors.white.withValues(alpha: 0.3);
                                  letterBg =
                                      Colors.white.withValues(alpha: 0.05);
                                  letterText =
                                      Colors.white.withValues(alpha: 0.3);
                                }

                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: GestureDetector(
                                    onTap: () => _selectAnswer(i),
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 250),
                                      width: double.infinity,
                                      padding:
                                          const EdgeInsets.all(MitraSpacing.lg),
                                      decoration: BoxDecoration(
                                        color: bgColor,
                                        borderRadius: BorderRadius.circular(
                                            MitraRadius.md),
                                        border: Border.all(
                                            color: borderColor,
                                            width: showResult &&
                                                    (isCorrect || isSelected)
                                                ? 1.5
                                                : 1),
                                      ),
                                      child: Row(children: [
                                        AnimatedContainer(
                                          duration:
                                              const Duration(milliseconds: 250),
                                          width: 28,
                                          height: 28,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: letterBg,
                                            border: Border.all(
                                                color: borderColor.withValues(
                                                    alpha: 0.5)),
                                          ),
                                          alignment: Alignment.center,
                                          child: showResult &&
                                                  isSelected &&
                                                  isCorrect
                                              ? const Icon(Icons.check,
                                                  size: 14, color: Colors.white)
                                              : showResult &&
                                                      isSelected &&
                                                      !isCorrect
                                                  ? const Icon(Icons.close,
                                                      size: 14,
                                                      color: Colors.white)
                                                  : Text(
                                                      ['A', 'B', 'C', 'D'][i],
                                                      style: TextStyle(
                                                          fontFamily:
                                                              'SpaceMono',
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          fontSize: 12,
                                                          color: letterText),
                                                    ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: MathText(
                                            q.options[i],
                                            style: TextStyle(
                                              fontFamily: 'Mukta',
                                              fontWeight: FontWeight.w500,
                                              fontSize: 15,
                                              color: textColor,
                                            ),
                                          ),
                                        ),
                                      ]),
                                    ),
                                  ),
                                );
                              }),
                          ],
                        ),
                      ),

                      // ✨ NEW: Dynamic Centered Pop-up Area
                      if (_answered)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Padding(
                            padding:
                                const EdgeInsets.only(top: 8.0, bottom: 8.0),
                            child: isCorrect
                                ? Container(
                                    width: double.infinity,
                                    padding:
                                        const EdgeInsets.all(MitraSpacing.xl),
                                    decoration: BoxDecoration(
                                      color: MitraColors.emerald
                                          .withValues(alpha: 0.10),
                                      borderRadius:
                                          BorderRadius.circular(MitraRadius.lg),
                                      border: Border.all(
                                          color: MitraColors.emerald
                                              .withValues(alpha: 0.30),
                                          width: 2),
                                    ),
                                    // FittedBox scales the huge font down beautifully if space is tight!
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.center,
                                      child: SizedBox(
                                        width: 350,
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            const Icon(Icons.check_circle,
                                                color: MitraColors.emerald,
                                                size: 64),
                                            const SizedBox(height: 16),
                                            if (q.explanation != null)
                                              MathText(
                                                q.explanation!,
                                                textAlign: TextAlign.center,
                                                style: const TextStyle(
                                                  fontFamily: 'Mukta',
                                                  fontSize: 28,
                                                  fontWeight: FontWeight.w600,
                                                  color: MitraColors.emerald,
                                                  height: 1.3,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  )
                                : Container(
                                    width: double.infinity,
                                    padding:
                                        const EdgeInsets.all(MitraSpacing.xl),
                                    decoration: BoxDecoration(
                                      color: MitraColors.crimson
                                          .withValues(alpha: 0.10),
                                      borderRadius:
                                          BorderRadius.circular(MitraRadius.lg),
                                      border: Border.all(
                                          color: MitraColors.crimson
                                              .withValues(alpha: 0.30),
                                          width: 2),
                                    ),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.center,
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Text('⚠️',
                                              style: TextStyle(fontSize: 80)),
                                          SizedBox(height: 16),
                                          Text(
                                            context.tr(ref, 'quiz_wrong_answer',
                                                'WRONG ANSWER!'),
                                            style: TextStyle(
                                              fontFamily: 'Baloo2',
                                              fontSize: 42,
                                              fontWeight: FontWeight.w900,
                                              color: MitraColors.crimson,
                                              letterSpacing: 1.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                    ],
                  ),
                ),

                const SizedBox(height: MitraSpacing.md),

                // ── Next / Submit button ──────────────────
                if (_answered)
                  GestureDetector(
                    onTap: _canAdvance ? _next : null,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      width: double.infinity,
                      height: 52,
                      decoration: BoxDecoration(
                        color: _canAdvance
                            ? themeHighlight
                            : MitraColors.bgSurface.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(MitraRadius.pill),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        _canAdvance
                            ? (_current < _questions.length - 1
                                ? context.tr(ref, 'quiz_next_question',
                                    'Next Question →')
                                : context.tr(
                                    ref, 'quiz_see_results', 'See Results →'))
                            : context.tr(
                                ref,
                                'quiz_read_explanation_to_continue',
                                'Read explanation to continue...'),
                        style: TextStyle(
                            fontFamily: 'Baloo2',
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            color: _canAdvance
                                ? Colors.black
                                : (isDark
                                    ? Colors.white54
                                    : const Color(0x8A1A1A2E))),
                      ),
                    ),
                  )
                else if (q.isSequence)
                  // Sequence round: check once every step has a number.
                  GestureDetector(
                    onTap: _seqOrder == null
                        ? null
                        : () => _selectAnswer(encodeOrder(_seqOrder!)),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      width: double.infinity,
                      height: 52,
                      decoration: BoxDecoration(
                        color: _seqOrder != null
                            ? themeHighlight
                            : MitraColors.bgSurface.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(MitraRadius.pill),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        context.tr(ref, 'quiz_seq_check', 'Check my order'),
                        style: TextStyle(
                            fontFamily: 'Baloo2',
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            color: _seqOrder != null
                                ? Colors.black
                                : (isDark
                                    ? Colors.white38
                                    : const Color(0x991A1A2E))),
                      ),
                    ),
                  )
                else
                  Container(
                    width: double.infinity,
                    height: 52,
                    decoration: BoxDecoration(
                      color: MitraColors.bgSurface.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(MitraRadius.pill),
                      border: Border.all(
                          color: Colors.white.withValues(alpha: 0.1)),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      context.tr(
                          ref, 'quiz_select_an_answer', 'Select an answer'),
                      style: TextStyle(
                          fontFamily: 'Baloo2',
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                          color: isDark
                              ? Colors.white38
                              : const Color(0x991A1A2E)),
                    ),
                  ),
              ], // ✨ FIX: Closes the Column children
            ), // ✨ FIX: Closes the Column
          ), // ✨ FIX: Closes the Padding
        ), // ✨ FIX: Closes the MitraScaffold

        // ✨ Emergency Flash Overlay
        IgnorePointer(
          child: AnimatedBuilder(
            animation: _flashCtrl,
            builder: (context, child) {
              return Container(
                color: _flashColor.value,
              );
            },
          ),
        ),
      ],
    );
  }
}
