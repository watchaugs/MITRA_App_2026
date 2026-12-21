import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'widgets/in_app_notification_card.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:go_router/go_router.dart';

import 'services/quotes_service.dart';
import 'services/brain_spark_service.dart';
import 'theme/theme_provider.dart';
import 'constants/colors.dart';
import 'router.dart';
import 'services/api_service.dart';
import 'services/quiz_offline_service.dart';
import 'stores/ar_pack_store.dart';
import 'packs/pack_store.dart';
import 'stores/auth_store.dart';
import 'services/progress_sync_service.dart'; // progress backup checks
import 'services/geo_state_service.dart';
import 'services/territory_service.dart'; // TerritoryGate (home-state rule)
import 'services/telemetry_batch_buffer.dart';
import 'services/telemetry_service.dart';
import 'services/telemetry_enums.dart' show ConnectivityType;
import 'providers/telemetry_provider.dart';
import 'back_button_dispatcher.dart';
import 'firebase_options.dart';

// ✨ GAMIFICATION & ISAR IMPORTS
import 'package:isar_community/isar.dart';
import 'package:path_provider/path_provider.dart';
import 'models/achievement_models.dart';
import 'services/achievement_engine.dart';
import 'services/legal_policy_service.dart';
import 'providers/tr_ext.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  debugPrint('🔔 Background FCM: ${message.messageId}');
}

// The bundled fonts are SIL OFL: their licence must ship with the app. This
// lists them on Flutter's licence page (showLicensePage / About).
void _registerFontLicenses() {
  const fonts = {
    'Mukta': 'assets/fonts/OFL-Mukta.txt',
    'Baloo 2': 'assets/fonts/OFL-Baloo2.txt',
    'Space Mono': 'assets/fonts/OFL-SpaceMono.txt',
    'Courgette': 'assets/fonts/OFL-Courgette.txt',
  };
  LicenseRegistry.addLicense(() async* {
    for (final e in fonts.entries) {
      try {
        yield LicenseEntryWithLineBreaks(
            [e.key], await rootBundle.loadString(e.value));
      } catch (_) {/* missing licence file never breaks the app */}
    }
  });
}

Future<void> main() async {
  gAppLaunchedAt = DateTime.now();
  runZonedGuarded(() async {
    WidgetsBinding widgetsBinding = WidgetsFlutterBinding.ensureInitialized();
    FlutterNativeSplash.preserve(widgetsBinding: widgetsBinding);
    _registerFontLicenses();

    // Flutter framework errors → crash telemetry (best-effort).
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      TelemetryService.current?.logCrash(
        errorType: 'flutter',
        message: details.exceptionAsString(),
        stackSummary: details.stack?.toString(),
        fatal: false,
      );
    };

    try {
      await dotenv.load(fileName: '.env');
    } catch (e) {
      debugPrint('⚠️ .env: $e');
    }

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(
            options: DefaultFirebaseOptions.currentPlatform);
      }
      // Register the background handler so pushes show when the app is
      // backgrounded or closed (Android delivers them via this isolate).
      FirebaseMessaging.onBackgroundMessage(
          _firebaseMessagingBackgroundHandler);
    } catch (e) {
      debugPrint('⚠️ Firebase: $e');
    }

    try {
      ApiService.instance.init();
    } catch (e) {
      debugPrint('⚠️ API: $e');
    }

    final prefs = await SharedPreferences.getInstance();

    try {
      await Hive.initFlutter();
    } catch (e) {
      debugPrint('⚠️ Hive: $e');
    }

    // ✨ INITIALIZE THE ISAR XP DATABASE ✨
    // Nullable: on some devices (e.g. strict SELinux blocking Isar's worker)
    // Isar.open throws. We must NOT leave this unassigned, or the override below
    // reads an uninitialised `late` and throws LateInitializationError during
    // runApp — which silently kills the whole app before any screen builds.
    Isar? isar;
    try {
      final dir = await getApplicationDocumentsDirectory();
      isar = await Isar.open(
        [StudentProfileSchema, TopicProgressSchema],
        directory: dir.path,
      );
    } catch (e, st) {
      debugPrint(
          '🚨 Isar Gamification DB FAILED TO OPEN — XP/streak will NOT persist: $e\n$st');
      // Surface to crash telemetry so a silent XP wipe is never invisible again.
      TelemetryService.current?.logCrash(
          errorType: 'isar_open',
          message: e.toString(),
          stackSummary: st.toString(),
          fatal: false);
    }

    try {
      unawaited(TelemetryBatchBuffer.instance.startScheduler());
    } catch (e) {
      debugPrint('⚠️ Telemetry: $e');
    }

    try {
      await QuotesService.instance.init();
    } catch (e) {
      debugPrint('⚠️ QuotesService: $e');
    }
    try {
      // Rebuild the offline AR-pack index from whatever is cached on disk, so
      // downloaded models/audio survive an app restart.
      await ArPackStore.instance.loadIndex();
    } catch (e) {
      debugPrint('⚠️ ArPackStore.loadIndex: $e');
    }
    try {
      await BrainSparkService.instance.init();
    } catch (e) {
      debugPrint('⚠️ BrainSpark: $e');
    }
    try {
      // Content packs saved on the phone (themes, heroes, Chiku, slides,
      // wording, settings, animations) — read before the first frame.
      await PackStore.instance.init();
    } catch (e) {
      debugPrint('⚠️ PackStore: $e');
    }

    runApp(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        if (isar != null) isarProvider.overrideWithValue(isar),
      ],
      child: const MitraApp(),
    ));
    // Lift the native splash shortly after runApp, independent of what the
    // splash screen does — prevents a stuck static splash.
    Future.delayed(const Duration(milliseconds: 600), () {
      FlutterNativeSplash.remove();
    });
  }, (error, stack) {
    // Uncaught async / zone errors → crash telemetry (best-effort).
    TelemetryService.current?.logCrash(
      errorType: 'zone',
      message: error.toString(),
      stackSummary: stack.toString(),
      fatal: true,
    );
  });
}

class MitraApp extends ConsumerStatefulWidget {
  const MitraApp({super.key});
  @override
  ConsumerState<MitraApp> createState() => _MitraAppState();
}

class _MitraAppState extends ConsumerState<MitraApp>
    with WidgetsBindingObserver {
  MitraBackButtonHandler? _backHandler;

  DateTime? _sessionStart; // for session-duration telemetry

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _setupFCM();
    // Session start — logged once the telemetry service is ready (post-auth).
    WidgetsBinding.instance.addPostFrameCallback((_) => _beginSession());
    // Content packs: check for new / removed ones in the background.
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshPacks());
  }

  void _beginSession() {
    _sessionStart = DateTime.now();
    TelemetryService.current?.logSessionStart(
      connectivityType: ConnectivityType.unknown,
    );
  }

  @override
  void didHaveMemoryPressure() {
    // OS reported low memory → device-health telemetry (Table A, "RAM").
    TelemetryService.current?.logDeviceHealth(lowMemory: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // When the student leaves/closes the app, push the CRITICAL tier
    // (compliance/consent + sessions) right away so legal + session data is
    // never left sitting on the device for up to 12h. Bulk behavioural events
    // (AR/screen views) stay on the 10-day + month-end cadence.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // Close the session with its duration before flushing.
      if (_sessionStart != null) {
        final secs = DateTime.now().difference(_sessionStart!).inSeconds;
        TelemetryService.current?.logSessionEnd(
          durationSeconds: secs,
          wasOffline: false,
          connectivityType: ConnectivityType.unknown,
        );
        _sessionStart = null;
      }
      TelemetryBatchBuffer.instance.flushCriticalNow();
    } else if (state == AppLifecycleState.resumed && _sessionStart == null) {
      _beginSession(); // returning to foreground starts a fresh session
    }
    // Home-state rule: back in the foreground → re-check location if the
    // daily check is due (or the student isn't confirmed at home).
    if (state == AppLifecycleState.resumed && TerritoryGate.checkDue) {
      ref.invalidate(geoStateProvider);
    }
    if (state == AppLifecycleState.resumed) {
      _refreshPacks(); // at most every 30 min
      _checkPolicies(); // at most every 30 min
    }
    // Progress backup: back on screen or sent to the background → upload if
    // progress changed and the dashboard's cadence (default 1 day) has passed.
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.paused) {
      _checkProgressBackup();
    }
    super.didChangeAppLifecycleState(state);
  }

  void _checkProgressBackup() {
    if (!mounted) return;
    try {
      final user = ref.read(authProvider).user;
      if (user == null) return;
      unawaited(ref.read(progressSyncServiceProvider).pushIfDue(user.id));
    } catch (_) {/* Isar unavailable → no progress sync */}
  }

  // Packs for the student's state (all-India packs until it is known).
  void _refreshPacks() {
    if (!mounted) return;
    String st = '';
    try {
      st = ref.read(effectiveStateProvider);
    } catch (_) {}
    unawaited(PackStore.instance.refresh(st));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Register the back-handler AFTER the first frame, so building the router
    // (which instantiates the auth graph, incl. FirebaseAuth.instance) never
    // blocks the first paint. On a device where Firebase/Play Services is slow,
    // doing this synchronously here froze the UI before any screen rendered.
    if (_backHandler == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final router = ref.read(routerProvider);
        _backHandler = MitraBackButtonHandler(
          router: router,
          ref: ref,
          rootNavKey: rootNavigatorKey,
        );
        _backHandler!.register();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _backHandler?.unregister();
    super.dispose();
  }

  final FlutterLocalNotificationsPlugin _localNotif =
      FlutterLocalNotificationsPlugin();

  Future<void> _initLocalNotifications() async {
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosInit = DarwinInitializationSettings();
    await _localNotif.initialize(
      const InitializationSettings(android: androidInit, iOS: iosInit),
      onDidReceiveNotificationResponse: (resp) {
        // Tapping a shown notification deep-links the same way FCM does.
        final data = resp.payload;
        if (data != null && data.contains('|')) {
          final parts = data.split('|');
          final ctx = rootNavigatorKey.currentContext;
          if (ctx != null && parts.length == 2 && parts[1].isNotEmpty) {
            // Quizzes open via Learn so the AR-watch gate still applies.
            // Lessons open through Learn: a bare /student/ar/<id> link has
            // none of the lesson's media (model / video / narration).
            if (parts[0] == 'quiz' || parts[0] == 'ar_topic') {
              GoRouter.of(ctx).go('/student/learn');
            }
          }
        }
      },
    );
    // The channel the dashboard targets (channelId: 'mitra_content'). The
    // accent colour per-message is applied in _showLocalNotification.
    const channel = AndroidNotificationChannel(
      'mitra_content',
      'MITRA Announcements',
      description: 'Lessons, quizzes and announcements from MITRA',
      importance: Importance.high,
    );
    await _localNotif
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  void _setupFCM() {
    // Fully non-blocking + guarded: notification init must never affect launch
    // or the UI, especially on devices where Google Play Services / FCM is
    // unavailable (SERVICE_NOT_AVAILABLE).
    Future(() async {
      try {
        await _initLocalNotifications();
      } catch (e) {
        debugPrint('⚠️ local notif init: $e');
      }
    });
    // Android 13+ (and iOS) require explicit runtime notification permission.
    // Without this request the OS silently drops every push, so no tray
    // notification ever appears even though the topic subscription succeeded.
    Future(() async {
      try {
        await FirebaseMessaging.instance.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        await FirebaseMessaging.instance
            .setForegroundNotificationPresentationOptions(
          alert: true,
          badge: true,
          sound: true,
        );
      } catch (e) {
        debugPrint('⚠️ notif permission: $e');
      }
    });
    try {
      FirebaseMessaging.onMessage.listen((msg) {
        // Home-state rule: nothing shows while the student is locked out.
        if (!TerritoryGate.contentAllowed) return;
        // Foreground: show BOTH the in-app card (rich, styled) and a tray
        // notification, so the student sees it whether or not they're looking.
        _showInAppCard(msg);
        _showLocalNotification(msg);
      });
      FirebaseMessaging.onMessageOpenedApp.listen(_handleDeepLink);
      FirebaseMessaging.instance.getInitialMessage().then((msg) {
        if (msg != null) _handleDeepLink(msg);
      });
    } catch (e) {
      debugPrint('⚠️ FCM setup: $e');
    }
  }

  // Tray notification with the dashboard's accent colour + banner image.
  Future<void> _showLocalNotification(RemoteMessage msg) async {
    final n = msg.notification;
    if (n == null) return;
    final data = msg.data;
    final colorHex = (data['color'] ?? '').toString();
    final imageUrl = (data['image_url'] ?? '').toString();
    Color? accent;
    if (colorHex.startsWith('#') && colorHex.length == 7) {
      final v = int.tryParse('FF${colorHex.substring(1)}', radix: 16);
      if (v != null) accent = Color(v); // a bad colour must not drop the alert
    }
    final payload =
        '${data['deep_link_type'] ?? ''}|${data['deep_link_id'] ?? ''}';

    StyleInformation? style;
    if (imageUrl.isNotEmpty) {
      try {
        // BigPicture needs a local/asset path; for a URL we fall back to
        // BigText so the notification still expands nicely. (Downloading the
        // image for BigPicture can be added later via a file provider.)
        style = BigTextStyleInformation(n.body ?? '');
      } catch (_) {}
    }

    final android = AndroidNotificationDetails(
      'mitra_content',
      'MITRA Announcements',
      channelDescription: 'Lessons, quizzes and announcements from MITRA',
      importance: Importance.high,
      priority: Priority.high,
      color: accent,
      colorized: accent != null,
      styleInformation: style,
    );
    await _localNotif.show(
      msg.hashCode,
      n.title,
      n.body,
      NotificationDetails(
          android: android, iOS: const DarwinNotificationDetails()),
      payload: payload,
    );
  }

  // Published policies (Legal & Compliance → Policies): a newer Privacy Policy
  // sends the student to the consent screen; a newer Terms version shows a
  // one-time notice. Students only; at most every 30 min unless [force].
  DateTime? _policiesCheckedAt;
  Future<void> _checkPolicies({bool force = false}) async {
    final user = ref.read(authProvider).user;
    if (user == null || !user.isStudent) return;
    final now = DateTime.now();
    if (!force &&
        _policiesCheckedAt != null &&
        now.difference(_policiesCheckedAt!) < const Duration(minutes: 30)) {
      return;
    }
    _policiesCheckedAt = now;
    final PolicyCheck r;
    try {
      r = await LegalPolicyService.check(ref.read(sharedPreferencesProvider));
    } catch (_) {
      return; // unreadable now → next resume
    }
    if (!mounted) return;
    if (r.renewConsent) {
      ref.read(routerProvider).refresh(); // redirect → /consent
      return;
    }
    if (r.termsNoticeVersion > 0) {
      final ctx = rootNavigatorKey.currentContext;
      if (ctx == null) return;
      await LegalPolicyService.markTermsSeen(
          ref.read(sharedPreferencesProvider), r.termsNoticeVersion);
      if (!ctx.mounted) return;
      await showDialog<void>(
        context: ctx,
        builder: (d) => AlertDialog(
          title: Text(
              ref.trNow('legal_terms_updated_title', 'Terms of Use updated')),
          content: Text(ref.trNow('legal_terms_updated_body',
              'We have updated our Terms of Use. Please take a moment to read them.')),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(d).pop();
                GoRouter.of(ctx).push('/legal/terms');
              },
              child: Text(ref.trNow('legal_read_now', 'Read')),
            ),
            TextButton(
              onPressed: () => Navigator.of(d).pop(),
              child: Text(ref.trNow('ok', 'OK')),
            ),
          ],
        ),
      );
    }
  }

  // Rich in-app card (full design control) when the app is open.
  void _showInAppCard(RemoteMessage msg) {
    final ctx = rootNavigatorKey.currentContext;
    if (ctx == null) return;
    showInAppNotificationCard(ctx, msg);
  }

  void _handleDeepLink(RemoteMessage msg) {
    // Opened/tapped a push → log an 'open' tied to the campaign id the
    // dashboard put in the payload, so the report's NT1-4 opens populate.
    TelemetryService.current?.logNotificationEvent(
      notificationType: 'push',
      action: 'open',
      campaignId: msg.data['campaign_id'] as String?,
      deepLinkTarget: msg.data['deep_link_id'] as String?,
    );
    final type = msg.data['deep_link_type'] as String?;
    final id = msg.data['deep_link_id'] as String?;
    if (type == null || id == null || id.isEmpty) return;
    final ctx = rootNavigatorKey.currentContext;
    if (ctx == null) return;
    // Quizzes open via Learn so the AR-watch gate still applies.
    // Lessons open through Learn (a bare /student/ar/<id> has no media).
    if (type == 'quiz' || type == 'ar_topic') {
      GoRouter.of(ctx).go('/student/learn');
    }
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final activeTheme = ref.watch(themeProvider);
    ref.watch(quizSyncProvider);
    // Signed in (or restored) → check for newer published policies.
    ref.listen<String?>(authProvider.select((s) => s.user?.id), (prev, next) {
      if (next != null && next != prev) _checkPolicies(force: true);
    });
    // Home-state rule: notification topics follow the location check
    // (unsubscribed while locked out, back on return home).
    ref.listen(geoStateProvider, (prev, next) {
      if (next.hasValue) {
        ref.read(authProvider.notifier).syncTopicsWithTerritory();
        ref.read(authProvider.notifier).onTerritoryResolved();
        _refreshPacks(); // state known now → that state's packs
      }
    });

    return MaterialApp.router(
      title: 'MITRA',
      debugShowCheckedModeBanner: false,
      color: MitraColors.saffron,
      theme: ThemeHelper.getThemeData(activeTheme),
      routerConfig: router,

      // ✨ FIX: THIS STOPS EVERY SCREEN FROM HIDING BEHIND THE STATUS BAR ✨
      builder: (context, child) {
        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          body: SafeArea(
            bottom: false, // Keeps the bottom nav bar edge-to-edge
            child: child!,
          ),
        );
      },
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('as'),
        Locale('bn'),
        Locale('brx'),
        Locale('doi'),
        Locale('gu'),
        Locale('hi'),
        Locale('kn'),
        Locale('ks'),
        Locale('kok'),
        Locale('mai'),
        Locale('ml'),
        Locale('mni'),
        Locale('mr'),
        Locale('ne'),
        Locale('or'),
        Locale('pa'),
        Locale('sa'),
        Locale('sat'),
        Locale('sd'),
        Locale('ta'),
        Locale('te'),
        Locale('ur'),
        Locale('en'),
      ],
    );
  }
}
