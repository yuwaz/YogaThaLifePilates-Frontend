// Regression: an owner whose setup is unfinished (and who skipped the tour)
// must see the setup progress banner after login, after logout + re-login
// and after an app restart that restores the session. Also covers the
// banner's recovery from a transient progress failure at MainPage entry.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/main.dart' show AuthInit;
import 'package:frontend/models/subscription_pending_purchase_correlation.dart';
import 'package:frontend/pages/login_page.dart';
import 'package:frontend/pages/main_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/guided_tour_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/providers/secure_storage_service.dart';
import 'package:frontend/providers/studio_onboarding_provider.dart';
import 'package:frontend/providers/studio_setup_progress_provider.dart';
import 'package:frontend/providers/subscription_native_purchase_runtime_provider.dart';
import 'package:frontend/services/subscription_native_purchase_runtime_service.dart';

String jwt({int studioId = 5, int userId = 1}) {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  final exp =
      DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch ~/
      1000;
  return '${seg({'alg': 'HS256'})}.${seg({'id': userId, 'studioId': studioId, 'role': 'admin', 'exp': exp})}.s';
}

Map<String, dynamic> progress() => {
  'studioId': 5,
  'requirements': {
    'salons': true,
    'equipment': false,
    'memberTypes': false,
    'paymentMethods': false,
    'lessonPackages': false,
    'teachingUsers': true,
  },
  'completedCount': 2,
  'totalCount': 6,
  'progressPercent': 33,
  'reservationSetupReady': false,
  'setupCompleted': false,
  'legacyOnboardingCompleted': false,
};

final requests = <String>[];
final store = <String, String>{};

/// Setup-progress responses to serve, in order; the last one repeats.
final progressResponses = <http.Response>[];

class _NoopCorrelator implements SubscriptionNativePurchaseCorrelator {
  @override
  Future<SubscriptionPendingPurchaseCorrelationResult> correlateApple({
    required String appAccountToken,
    String? productId,
  }) async => const SubscriptionPendingPurchaseCorrelationResult.noMatch();

  @override
  Future<SubscriptionPendingPurchaseCorrelationResult> correlateGooglePlay({
    required String obfuscatedAccountId,
    String? productId,
  }) async => const SubscriptionPendingPurchaseCorrelationResult.noMatch();
}

Future<http.Response> api(http.Request r) async {
  requests.add('${r.method} ${r.url.path}');
  final p = r.url.path;
  if (p.endsWith('/auth/login')) {
    return http.Response(
      jsonEncode({
        'token': jwt(),
        'role': 'admin',
        'assignedSalonIds': [],
        'permissions': [],
        'studioId': 5,
        'studioCode': 'ABC123',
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
  if (p.endsWith('/settings/studio/setup-progress')) {
    if (progressResponses.isEmpty) {
      return http.Response(jsonEncode(progress()), 200);
    }
    return progressResponses.length == 1
        ? progressResponses.first
        : progressResponses.removeAt(0);
  }
  if (p.endsWith('/settings/studio/onboarding')) {
    return http.Response(
      jsonEncode({
        'studioId': 5,
        'onboardingCompleted': false,
        'onboardingStep': 'salon',
      }),
      200,
    );
  }
  if (p.contains('subscription')) {
    return http.Response(jsonEncode({'subscriptionStatus': 'active'}), 200);
  }
  return http.Response('[]', 200);
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final banner = find.byKey(const ValueKey('setupProgressBanner'));

List<Override> overrides() => [
  // Store runtime is unsupported on web: start() is a synchronous no-op.
  subscriptionNativePurchaseRuntimeServiceProvider.overrideWith(
    (ref) => SubscriptionNativePurchaseRuntimeService(
      correlator: _NoopCorrelator(),
      isWeb: true,
    ),
  ),
  notificationsProvider.overrideWith(
    (ref) => NotificationsNotifier(
      ref,
      client: MockClient((_) async => http.Response('{"unreadCount":0}', 200)),
    ),
  ),
];

Widget materialApp(ProviderContainer container, Widget home) {
  return UncontrolledProviderScope(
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
      home: home,
    ),
  );
}

Future<void> login(WidgetTester tester) async {
  expect(find.byType(LoginPage), findsOneWidget);
  final fields = find.byType(TextFormField);
  await tester.enterText(fields.at(0), 'ABC123');
  await tester.enterText(fields.at(1), 'owner');
  await tester.enterText(fields.at(2), 'secret1');
  await tester.tap(find.widgetWithText(ElevatedButton, 'Login'));
  await settle(tester);
  expect(find.byType(MainPage), findsOneWidget);
}

/// Logout: the auth/storage/progress/tour part of
/// SessionLifecycleController.logout(). The data providers it also
/// invalidates refetch on rebuild and only tolerate disposal mid-request in
/// release builds, so they stay out of this focused test.
Future<void> logout(WidgetTester tester, ProviderContainer container) async {
  final nav = tester.state<NavigatorState>(find.byType(Navigator));
  nav.pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => const LoginPage()),
    (route) => false,
  );
  await settle(tester);
  container.read(authProvider.notifier).beginSessionTransition();
  await container.read(secureStorageServiceProvider).clearAuthData();
  await container.read(authProvider.notifier).logout();
  container.invalidate(studioOnboardingProvider);
  container.invalidate(studioSetupProgressProvider);
  container.invalidate(guidedTourControllerProvider);
  await settle(tester);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });
  setUp(() {
    requests.clear();
    store.clear();
    progressResponses.clear();
    // Setup was skipped earlier: only the banner is expected (an active tour
    // overlay would otherwise block the taps below).
    store['guided_tour_dismissed:5:1'] = 'true';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final args = (call.arguments as Map?) ?? {};
            switch (call.method) {
              case 'read':
                return store[args['key']];
              case 'write':
                store[args['key'] as String] = args['value'] as String;
                return null;
              case 'delete':
                store.remove(args['key']);
                return null;
              case 'readAll':
                return Map<String, String>.from(store);
              case 'deleteAll':
                store.clear();
                return null;
              case 'containsKey':
                return store.containsKey(args['key']);
            }
            return null;
          },
        );
  });

  void sizeView(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('banner is shown after first login and again after re-login', (
    tester,
  ) async {
    sizeView(tester);
    final container = ProviderContainer(overrides: overrides());
    addTearDown(container.dispose);

    await http.runWithClient(() async {
      await tester.pumpWidget(materialApp(container, const LoginPage()));
      await settle(tester);

      await login(tester);
      expect(banner, findsOneWidget, reason: 'first login');
      expect(container.read(guidedTourControllerProvider).isActive, isFalse);

      await logout(tester, container);
      expect(banner, findsNothing);

      requests.clear();
      await login(tester);
      expect(
        requests.where((r) => r.endsWith('setup-progress')).length,
        greaterThanOrEqualTo(1),
        reason: 'progress refetched on MainPage entry: $requests',
      );
      final state = container.read(studioSetupProgressProvider);
      expect(
        state.hasProgress,
        isTrue,
        reason: 'status=${state.status} error=${state.error}',
      );
      expect(container.read(authProvider).isStudioOwner, isTrue);
      expect(banner, findsOneWidget, reason: 're-login');
      await settle(tester);
    }, () => MockClient(api));
  });

  testWidgets('banner is shown after an app restart restores the session', (
    tester,
  ) async {
    sizeView(tester);
    store['jwt_token'] = jwt();
    store['user_role'] = 'admin';
    store['assigned_salon_ids'] = '';
    store['user_permissions'] = '[]';
    store['active_app_session_surface'] = 'staff';

    await http.runWithClient(() async {
      await tester.pumpWidget(
        ProviderScope(overrides: overrides(), child: const AuthInit()),
      );
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(find.byType(MainPage), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainPage)),
      );
      final state = container.read(studioSetupProgressProvider);
      expect(
        state.hasProgress,
        isTrue,
        reason: 'status=${state.status} error=${state.error} $requests',
      );
      expect(container.read(authProvider).isStudioOwner, isTrue);
      expect(banner, findsOneWidget, reason: 'restart');
      await settle(tester);
    }, () => MockClient(api));
  });

  testWidgets(
    'a transient progress failure at entry is retried on the next tab change',
    (tester) async {
      sizeView(tester);
      progressResponses.addAll([
        http.Response('', 503),
        http.Response(jsonEncode(progress()), 200),
      ]);
      final container = ProviderContainer(overrides: overrides());
      addTearDown(container.dispose);

      await http.runWithClient(() async {
        await tester.pumpWidget(materialApp(container, const LoginPage()));
        await settle(tester);
        await login(tester);
        expect(
          container.read(studioSetupProgressProvider).status,
          StudioSetupProgressStatus.unavailable,
        );
        expect(banner, findsNothing);
        expect(find.byType(BottomNavigationBar), findsOneWidget);

        final before = requests
            .where((r) => r.endsWith('setup-progress'))
            .length;
        await tester.tap(find.byIcon(Icons.calendar_today).last);
        await settle(tester);
        expect(
          requests.where((r) => r.endsWith('setup-progress')).length,
          before + 1,
          reason: 'exactly one retry',
        );
        expect(banner, findsOneWidget);

        // Loaded progress is not refetched on further tab changes.
        await tester.tap(find.byIcon(Icons.payment).last);
        await settle(tester);
        expect(
          requests.where((r) => r.endsWith('setup-progress')).length,
          before + 1,
        );
        await settle(tester);
      }, () => MockClient(api));
    },
  );
}
