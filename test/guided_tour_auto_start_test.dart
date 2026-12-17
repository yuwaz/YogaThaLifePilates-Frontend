// First-launch auto-start and persistent dismissal of the guided tour:
// starts exactly once after registration when owner/progress/targets are
// ready, persists per studio+user, never restarts after skip/restart,
// manual Continue still resumes from current progress, banner stays.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/models/studio_setup_progress.dart';
import 'package:frontend/pages/main_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/guided_tour_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/providers/studio_setup_progress_provider.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

String jwt({int id = 1, int studioId = 5}) {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'id': id, 'studioId': studioId})}.s';
}

/// In-memory flutter_secure_storage shared across "app restarts" in a test.
class FakeStorage {
  final Map<String, String> values = {};
  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          switch (call.method) {
            case 'read':
              return values[args['key']];
            case 'write':
              values[args['key'] as String] = args['value'] as String;
              return null;
            case 'delete':
              values.remove(args['key']);
              return null;
            case 'deleteAll':
              values.clear();
              return null;
          }
          return null;
        });
  }
}

class Api {
  int studioId;
  int done;
  bool legacy;
  bool progressUnavailable = false;
  bool meIsOwner;
  Api({
    this.studioId = 5,
    this.done = 1,
    this.legacy = false,
    this.meIsOwner = true,
  });

  Future<http.Response> handle(http.Request r) async {
    final p = r.url.path;
    if (p.endsWith('/settings/studio/setup-progress')) {
      if (progressUnavailable) return http.Response('', 503);
      const keys = StudioSetupProgress.knownRequirementKeys;
      return http.Response(
        jsonEncode({
          'studioId': studioId,
          'requirements': {
            for (var i = 0; i < keys.length; i++) keys[i]: i < done,
          },
          'completedCount': done,
          'totalCount': 6,
          'progressPercent': (done * 100 / 6).round(),
          'reservationSetupReady': false,
          'setupCompleted': done == 6,
          'legacyOnboardingCompleted': legacy,
        }),
        200,
      );
    }
    if (p.endsWith('/auth/me')) {
      return http.Response(
        jsonEncode({
          'id': 1,
          'username': 'o',
          'role': 'admin',
          'assignedSalonIds': [],
          'permissions': [],
          'studioId': studioId,
          'isStudioOwner': meIsOwner,
        }),
        200,
      );
    }
    if (p.contains('subscription')) {
      return http.Response(jsonEncode({'subscriptionStatus': 'active'}), 200);
    }
    return http.Response('[]', 200);
  }
}

late ProviderContainer container;

/// Fresh container = fresh app process (login / restart).
Widget app({bool owner = true, int userId = 1, int studioId = 5}) {
  container = ProviderContainer(
    overrides: [
      authProvider.overrideWith(
        (ref) => AuthNotifier()
          ..setAuth(
            token: jwt(id: userId, studioId: studioId),
            role: 'admin',
            assignedSalonIds: const [],
            permissions: const [],
            isStudioOwner: owner,
          ),
      ),
      notificationsProvider.overrideWith(
        (ref) => NotificationsNotifier(
          ref,
          client: MockClient(
            (_) async => http.Response('{"unreadCount":0}', 200),
          ),
        ),
      ),
    ],
  );
  // Unique key per "process": a restart must rebuild MainPage from scratch
  // instead of reusing the previous element with the old container.
  return UncontrolledProviderScope(
    key: UniqueKey(),
    container: container,
    child: MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en'), Locale('tr')],
      navigatorObservers: [container.read(guidedTourNavigatorObserverProvider)],
      home: const MainPage(),
    ),
  );
}

Future<void> run(WidgetTester tester, Api api, Future<void> Function() body) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(body, () => MockClient(api.handle));
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

GuidedTourState get tour => container.read(guidedTourControllerProvider);
final overlay = find.byKey(const ValueKey('guidedTourOverlay'));
final banner = find.byKey(const ValueKey('setupProgressBanner'));
final cta = find.byKey(const ValueKey('setupProgressContinue'));
const dismissedKey = 'guided_tour_dismissed:5:1';

void main() {
  late FakeStorage storage;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });
  setUp(() => (storage = FakeStorage()).install());

  group('shouldAutoStartGuidedTour', () {
    final owner = AuthState(token: jwt(), role: 'admin', isStudioOwner: true);
    StudioSetupProgressState loaded({
      bool complete = false,
      bool legacy = false,
    }) => StudioSetupProgressState(
      status: StudioSetupProgressStatus.loaded,
      studioId: 5,
      progress: StudioSetupProgress.tryFromJson({
        'studioId': 5,
        'requirements': {'salons': complete, 'equipment': true},
        'setupCompleted': complete,
        'legacyOnboardingCompleted': legacy,
      }),
    );
    bool decide({
      AuthState? auth,
      StudioSetupProgressState? progress,
      bool tourActive = false,
      bool startedThisSession = false,
      bool dismissed = false,
    }) => shouldAutoStartGuidedTour(
      auth: auth ?? owner,
      progress: progress ?? loaded(),
      tourActive: tourActive,
      autoStartedThisSession: startedThisSession,
      dismissed: dismissed,
    );

    test(
      'starts only for a verified owner with incomplete, unskipped setup',
      () {
        expect(decide(), isTrue);
        expect(decide(startedThisSession: true), isFalse);
        expect(decide(dismissed: true), isFalse);
        expect(decide(tourActive: true), isFalse);
        expect(decide(auth: owner.copyWith(isStudioOwner: false)), isFalse);
        expect(decide(progress: loaded(complete: true)), isFalse);
        expect(decide(progress: loaded(legacy: true)), isFalse);
        expect(
          decide(
            progress: const StudioSetupProgressState(
              status: StudioSetupProgressStatus.unavailable,
            ),
          ),
          isFalse,
        );
        // Progress for another studio than the token never triggers.
        expect(
          decide(
            auth: AuthState(
              token: jwt(studioId: 9),
              role: 'admin',
              isStudioOwner: true,
            ),
          ),
          isFalse,
        );
      },
    );
  });

  testWidgets(
    'auto-starts after registration and resumes on every login/restart '
    'until skipped; never twice within one session',
    (tester) async {
      final api = Api(done: 1);
      await run(tester, api, () async {
        await tester.pumpWidget(app());
        await settle(tester);
        expect(tour.isActive, isTrue, reason: 'no CTA tap needed');
        expect(tour.requirement, 'equipment', reason: 'first missing');
        expect(overlay, findsOneWidget);

        // Interrupted (unrelated navigation stops it): no restart within the
        // same session, not on resume, not on a progress refresh.
        container.read(guidedTourControllerProvider.notifier).stop();
        (tester.state(find.byType(MainPage)) as WidgetsBindingObserver)
            .didChangeAppLifecycleState(AppLifecycleState.resumed);
        await settle(tester);
        await container.read(studioSetupProgressProvider.notifier).fetch();
        await settle(tester);
        expect(tour.isActive, isFalse);
        expect(banner, findsOneWidget);

        // App restart / login: unfinished and not skipped → resumes from the
        // current first missing requirement.
        api.done = 2;
        await tester.pumpWidget(app());
        await settle(tester);
        expect(tour.isActive, isTrue);
        expect(tour.requirement, 'memberTypes');
      });
    },
  );

  testWidgets(
    'skip persists dismissal, keeps banner, blocks auto-start on restart, '
    'manual Continue resumes',
    (tester) async {
      final api = Api(done: 1);
      await run(tester, api, () async {
        await tester.pumpWidget(app());
        await settle(tester);
        expect(tour.isActive, isTrue);

        await tester.tap(find.byKey(const ValueKey('guidedTourSkip')));
        await settle(tester);
        expect(tour.isActive, isFalse);
        expect(storage.values[dismissedKey], 'true');
        expect(banner, findsOneWidget, reason: 'skipping hides only the tour');
        expect(
          find.text('1/6 · 17%'),
          findsOneWidget,
          reason: 'progress intact',
        );

        // Restart: explicitly skipped → no auto-start, banner still there.
        await tester.pumpWidget(app());
        await settle(tester);
        expect(tour.isActive, isFalse);
        expect(banner, findsOneWidget);

        // Manual Continue always resumes from the current first missing step.
        api.done = 3; // server moved on (salons, equipment, memberTypes done)
        await container.read(studioSetupProgressProvider.notifier).fetch();
        await settle(tester);
        await tester.tap(cta);
        await settle(tester);
        expect(tour.isActive, isTrue);
        expect(tour.requirement, 'paymentMethods');
      });
    },
  );

  testWidgets('never auto-starts for non-owners, legacy or completed studios, '
      'and unavailable progress does not block', (tester) async {
    await run(tester, Api(done: 1, meIsOwner: false), () async {
      await tester.pumpWidget(app(owner: false));
      await settle(tester);
      expect(tour.isActive, isFalse);
      expect(banner, findsNothing);
    });
    await run(tester, Api(done: 1, legacy: true), () async {
      await tester.pumpWidget(app());
      await settle(tester);
      expect(tour.isActive, isFalse);
      expect(banner, findsNothing);
    });
    await run(tester, Api(done: 6), () async {
      await tester.pumpWidget(app());
      await settle(tester);
      expect(tour.isActive, isFalse);
    });
    await run(tester, Api(done: 1)..progressUnavailable = true, () async {
      await tester.pumpWidget(app());
      await settle(tester);
      expect(tour.isActive, isFalse);
      expect(find.byType(BottomNavigationBar), findsOneWidget);
      expect(banner, findsNothing);
      // Not evaluated yet: progress becoming available later starts it.
      expect(container.read(guidedTourAutoStartedSessionProvider), isNull);
    });
  });

  testWidgets('ownership confirmed after entry still auto-starts once', (
    tester,
  ) async {
    await run(tester, Api(done: 1, meIsOwner: false), () async {
      await tester.pumpWidget(app(owner: false));
      await settle(tester);
      expect(tour.isActive, isFalse);
      expect(banner, findsNothing);
      // Late /auth/me result (e.g. Settings profile refresh).
      await container
          .read(authProvider.notifier)
          .applyRefreshedProfile(
            role: 'admin',
            assignedSalonIds: const [],
            permissions: const [],
            isStudioOwner: true,
          );
      await settle(tester);
      expect(tour.isActive, isTrue);
      expect(banner, findsOneWidget);
    });
  });

  testWidgets('dismissal is scoped to studio + user', (tester) async {
    storage.values[dismissedKey] = 'true';

    // Same studio, different user → fresh.
    await run(tester, Api(done: 1), () async {
      await tester.pumpWidget(app(userId: 2));
      await settle(tester);
      expect(tour.isActive, isTrue);
    });
    // Same user, different studio → fresh.
    await run(tester, Api(done: 1, studioId: 9), () async {
      await tester.pumpWidget(app(studioId: 9));
      await settle(tester);
      expect(tour.isActive, isTrue);
    });
    // Original scope still blocked.
    await run(tester, Api(done: 1), () async {
      await tester.pumpWidget(app());
      await settle(tester);
      expect(tour.isActive, isFalse);
    });
  });

  testWidgets('a new session on the same device is evaluated on its own', (
    tester,
  ) async {
    await run(tester, Api(done: 1), () async {
      await tester.pumpWidget(app());
      await settle(tester);
      expect(tour.isActive, isTrue);
      final firstGeneration = container.read(authProvider).sessionGeneration;
      expect(
        container.read(guidedTourAutoStartedSessionProvider),
        firstGeneration,
      );
      // Another owner account signs in on this device: the tour is torn down
      // and the new session gets its own single evaluation.
      container
          .read(authProvider.notifier)
          .setAuth(
            token: jwt(id: 7, studioId: 5),
            role: 'admin',
            assignedSalonIds: const [],
            permissions: const [],
            isStudioOwner: true,
          );
      await settle(tester);
      expect(
        container.read(authProvider).sessionGeneration,
        isNot(firstGeneration),
      );
      expect(
        container.read(guidedTourAutoStartedSessionProvider),
        isNot(container.read(authProvider).sessionGeneration),
      );
    });
  });
}
