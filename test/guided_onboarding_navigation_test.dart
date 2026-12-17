// Guided Onboarding V2 navigation: registration, login and session restore
// land on MainPage even when legacy onboarding is incomplete, the wizard is
// never pushed, and MainPage fetches setup progress on entry.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/main.dart';
import 'package:frontend/pages/login_page.dart';
import 'package:frontend/pages/main_page.dart';
import 'package:frontend/pages/studio_onboarding_page.dart';
import 'package:frontend/pages/studio_registration_page.dart';
import 'package:frontend/providers/guided_tour_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/providers/studio_setup_progress_provider.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

String jwt({int id = 1, int studioId = 5}) {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  final exp =
      DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch ~/
      1000;
  return '${seg({'alg': 'HS256'})}.${seg({'id': id, 'studioId': studioId, 'exp': exp})}.s';
}

/// In-memory flutter_secure_storage so login/registration/restore can
/// persist and read the session like the real app.
class FakeSecureStorage {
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
            case 'readAll':
              return Map<String, String>.from(values);
            case 'containsKey':
              return values.containsKey(args['key']);
          }
          return null;
        });
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  }
}

class Api {
  final List<String> paths = [];
  String onboardingStep = 'salon'; // legacy wizard incomplete

  Future<http.Response> handle(http.Request r) async {
    paths.add('${r.method} ${r.url.path}');
    final p = r.url.path;
    if (p.endsWith('/register')) {
      return http.Response(
        jsonEncode({
          'token': jwt(),
          'user': {
            'id': 1,
            'role': 'admin',
            'assignedSalonIds': [],
            'permissions': [],
          },
          'studio': {
            'id': 5,
            'name': 'New Studio',
            'studioCode': 'NS-1',
            'trialEndsAt': '2027-01-01T00:00:00Z',
          },
        }),
        201,
      );
    }
    if (p.endsWith('/auth/login')) {
      return http.Response(
        jsonEncode({
          'token': jwt(),
          'role': 'admin',
          'assignedSalonIds': [],
          'permissions': [],
          'studioId': 5,
          'studioCode': 'NS-1',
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
          'studioId': 5,
          'isStudioOwner': true,
        }),
        200,
      );
    }
    if (p.endsWith('/settings/studio/onboarding')) {
      return http.Response(
        jsonEncode({
          'studioId': 5,
          'onboardingCompleted': false,
          'onboardingStep': onboardingStep,
        }),
        200,
      );
    }
    if (p.endsWith('/settings/studio/setup-progress')) {
      return http.Response(
        jsonEncode({
          'studioId': 5,
          'requirements': {
            'salons': false,
            'equipment': false,
            'memberTypes': false,
            'paymentMethods': false,
            'lessonPackages': false,
            'teachingUsers': true,
          },
          'completedCount': 1,
          'totalCount': 6,
          'progressPercent': 17,
          'reservationSetupReady': false,
          'setupCompleted': false,
          'legacyOnboardingCompleted': false,
        }),
        200,
      );
    }
    if (p.endsWith('/settings/subscription') || p.contains('/subscription/')) {
      return http.Response(jsonEncode({'subscriptionStatus': 'active'}), 200);
    }
    return http.Response('[]', 200);
  }
}

Widget app(Widget home) => ProviderScope(
  overrides: [
    notificationsProvider.overrideWith(
      (ref) => NotificationsNotifier(
        ref,
        client: MockClient(
          (_) async => http.Response('{"unreadCount":0}', 200),
        ),
      ),
    ),
  ],
  child: MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: const [Locale('en'), Locale('tr')],
    home: home,
  ),
);

Future<void> run(WidgetTester tester, Api api, Future<void> Function() body) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(body, () => MockClient(api.handle));
}

Future<void> settle(WidgetTester tester) async {
  // Pages kick off several fetches; drain without waiting for animations.
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late FakeSecureStorage storage;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });
  setUp(() => (storage = FakeSecureStorage()).install());
  tearDown(() => storage.uninstall());

  testWidgets('registration lands on MainPage and fetches setup progress', (
    tester,
  ) async {
    final api = Api();
    await run(tester, api, () async {
      await tester.pumpWidget(app(const StudioRegistrationPage()));
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'New Studio');
      await tester.enterText(fields.at(3), 'owner');
      await tester.enterText(fields.at(4), '123456');
      await tester.enterText(fields.at(5), '123456');
      final button = find.widgetWithText(ElevatedButton, 'Create Studio');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);

      expect(find.byType(MainPage), findsOneWidget);
      expect(find.byType(StudioOnboardingPage), findsNothing);
      expect(api.paths, contains('GET /settings/studio/setup-progress'));
      expect(storage.values['jwt_token'], isNotNull);
      expect(storage.values['studio_code:5'], 'NS-1');

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainPage)),
      );
      final progress = container.read(studioSetupProgressProvider);
      expect(progress.hasProgress, isTrue);
      expect(progress.studioId, 5);
      expect(progress.progress!.setupCompleted, isFalse);

      // First launch of a brand-new studio: the guided tour auto-starts at
      // the first missing requirement.
      final tour = container.read(guidedTourControllerProvider);
      expect(tour.isActive, isTrue);
      expect(tour.requirement, 'salons');
      expect(find.byKey(const ValueKey('guidedTourOverlay')), findsOneWidget);
    });
  });

  testWidgets('login with incomplete legacy onboarding opens MainPage', (
    tester,
  ) async {
    final api = Api();
    await run(tester, api, () async {
      await tester.pumpWidget(app(const LoginPage()));
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      // Fields: studio code, username, password.
      await tester.enterText(fields.at(1), 'owner');
      await tester.enterText(fields.at(2), '123456');
      await tester.tap(find.byType(ElevatedButton).first);
      await settle(tester);

      expect(find.byType(MainPage), findsOneWidget);
      expect(find.byType(StudioOnboardingPage), findsNothing);
      expect(api.paths, contains('GET /settings/studio/onboarding'));
      expect(api.paths, contains('GET /auth/me'));
      expect(api.paths, contains('GET /settings/studio/setup-progress'));
      // Unfinished setup that was never skipped resumes on login.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainPage)),
      );
      expect(container.read(guidedTourControllerProvider).isActive, isTrue);
      expect(
        container.read(guidedTourControllerProvider).requirement,
        'salons',
      );
    });
  });

  testWidgets('login after an explicit Skip setup shows only the banner', (
    tester,
  ) async {
    final api = Api();
    storage.values['guided_tour_dismissed:5:1'] = 'true';
    await run(tester, api, () async {
      await tester.pumpWidget(app(const LoginPage()));
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(1), 'owner');
      await tester.enterText(fields.at(2), '123456');
      await tester.tap(find.byType(ElevatedButton).first);
      await settle(tester);

      expect(find.byType(MainPage), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainPage)),
      );
      expect(container.read(guidedTourControllerProvider).isActive, isFalse);
      expect(find.byKey(const ValueKey('setupProgressBanner')), findsOneWidget);
    });
  });

  testWidgets(
    'session restore with incomplete legacy onboarding opens MainPage',
    (tester) async {
      final api = Api();
      storage.values['jwt_token'] = jwt();
      storage.values['user_role'] = 'admin';
      storage.values['assigned_salon_ids'] = '';
      storage.values['user_permissions'] = '[]';
      storage.values['active_app_session_surface'] = 'staff';
      await run(tester, api, () async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              notificationsProvider.overrideWith(
                (ref) => NotificationsNotifier(
                  ref,
                  client: MockClient(
                    (_) async => http.Response('{"unreadCount":0}', 200),
                  ),
                ),
              ),
            ],
            child: const AuthInit(),
          ),
        );
        // Minimum splash duration plus restore work.
        await tester.pump(const Duration(seconds: 3));
        await settle(tester);

        expect(find.byType(MainPage), findsOneWidget);
        expect(find.byType(StudioOnboardingPage), findsNothing);
        expect(find.byType(LoginPage), findsNothing);
        expect(api.paths, contains('GET /settings/studio/onboarding'));
        expect(api.paths, contains('GET /settings/studio/setup-progress'));
      });
    },
  );

  testWidgets('setup-progress failure never blocks MainPage', (tester) async {
    final api = Api();
    await run(tester, api, () async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(app(const LoginPage()));
          await tester.pumpAndSettle();
          final fields = find.byType(TextFormField);
          await tester.enterText(fields.at(1), 'owner');
          await tester.enterText(fields.at(2), '123456');
          await tester.tap(find.byType(ElevatedButton).first);
          await settle(tester);
          expect(find.byType(MainPage), findsOneWidget);
          final container = ProviderScope.containerOf(
            tester.element(find.byType(MainPage)),
          );
          final state = container.read(studioSetupProgressProvider);
          expect(state.status, StudioSetupProgressStatus.unavailable);
          expect(state.progress, isNull);
        },
        () => MockClient((r) async {
          if (r.url.path.endsWith('/setup-progress')) {
            return http.Response('', 500);
          }
          return api.handle(r);
        }),
      );
    });
  });
}
