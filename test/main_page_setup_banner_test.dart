// MainPage integration of the shared setup banner: rendered above the tab
// content for an owner with incomplete setup, hidden for legacy/complete
// studios, Continue falls back to the Settings tab when no guided-tour
// action is registered, and a registered action takes precedence.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/pages/main_page.dart';
import 'package:frontend/pages/settings_page.dart';
import 'package:frontend/pages/members_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/guided_tour_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/providers/studio_setup_progress_provider.dart';

String jwt({int studioId = 5}) {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'id': 1, 'studioId': studioId})}.s';
}

Map<String, dynamic> progress({int done = 1, bool legacy = false}) => {
  'studioId': 5,
  'requirements': {
    'salons': done > 0,
    'equipment': done > 1,
    'memberTypes': done > 2,
    'paymentMethods': done > 3,
    'lessonPackages': done > 4,
    'teachingUsers': done > 5,
  },
  'completedCount': done,
  'totalCount': 6,
  'progressPercent': (done * 100 / 6).round(),
  'reservationSetupReady': false,
  'setupCompleted': done == 6,
  'legacyOnboardingCompleted': legacy,
};

Future<http.Response> api(
  http.Request r,
  Map<String, dynamic> body, {
  bool meIsOwner = true,
}) async {
  if (r.url.path.endsWith('/settings/studio/setup-progress')) {
    return http.Response(jsonEncode(body), 200);
  }
  if (r.url.path.endsWith('/auth/me')) {
    return http.Response(
      jsonEncode({
        'id': 1,
        'username': 'o',
        'role': 'admin',
        'assignedSalonIds': [],
        'permissions': [],
        'studioId': 5,
        'isStudioOwner': meIsOwner,
      }),
      200,
    );
  }
  if (r.url.path.contains('subscription')) {
    return http.Response(jsonEncode({'subscriptionStatus': 'active'}), 200);
  }
  return http.Response('[]', 200);
}

late ProviderContainer container;

Widget harness({required bool owner}) {
  container = ProviderContainer(
    overrides: [
      authProvider.overrideWith(
        (ref) => AuthNotifier()
          ..setAuth(
            token: jwt(),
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
      home: const MainPage(),
    ),
  );
}

Future<void> run(
  WidgetTester tester,
  Map<String, dynamic> body,
  Future<void> Function() test, {
  bool meIsOwner = true,
}) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(
    test,
    () => MockClient((r) => api(r, body, meIsOwner: meIsOwner)),
  );
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final banner = find.byKey(const ValueKey('setupProgressBanner'));
final cta = find.byKey(const ValueKey('setupProgressContinue'));

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          // Tour already skipped for this studio/user: these tests drive the
          // tour manually, so unfinished setup must not auto-resume.
          (call) async {
            if (call.method != 'read') return null;
            final key = (call.arguments as Map?)?['key']?.toString() ?? '';
            if (key.startsWith('guided_tour_dismissed:')) return 'true';
            return jwt();
          },
        );
  });

  testWidgets('banner sits above the tabs; Continue starts the Settings tour', (
    tester,
  ) async {
    await run(tester, progress(done: 1), () async {
      await tester.pumpWidget(harness(owner: true));
      await settle(tester);

      expect(banner, findsOneWidget);
      expect(find.text('1/6 · 17%'), findsOneWidget);
      expect(find.text('Next: Add equipment'), findsOneWidget);
      // Tab shell preserved: bottom navigation and the first tab's page.
      expect(find.byType(BottomNavigationBar), findsOneWidget);
      expect(find.byType(MembersPage), findsOneWidget);
      final bannerBottom = tester.getBottomLeft(banner).dy;
      final stackTop = tester.getTopLeft(find.byType(IndexedStack)).dy;
      expect(stackTop, greaterThanOrEqualTo(bannerBottom));

      // Continue → guided tour highlighting the Settings tab (no tab switch).
      await tester.tap(cta);
      await settle(tester);
      final tour = container.read(guidedTourControllerProvider);
      expect(tour.isActive, isTrue);
      expect(tour.currentStep!.targetId, GuidedTourTargets.settingsTab);
      final overlay = find.byKey(const ValueKey('guidedTourOverlay'));
      expect(overlay, findsOneWidget);
      expect(find.text('Open Settings'), findsOneWidget);
      expect(
        find.textContaining('Tap it to continue: Add equipment.'),
        findsOneWidget,
      );
      final nav = tester.widget<BottomNavigationBar>(
        find.byType(BottomNavigationBar),
      );
      expect(nav.currentIndex, 0);

      // The cutout sits over the real Settings tab icon.
      final settingsIcon = find.byIcon(Icons.settings);
      final iconRect = tester.getRect(settingsIcon);
      final topBlock = tester.getRect(
        find.byKey(const ValueKey('guidedTourBlock-top')),
      );
      expect(topBlock.bottom, lessThanOrEqualTo(iconRect.top));

      // Other tabs are blocked while the tour points at Settings.
      await tester.tap(find.byIcon(Icons.payment), warnIfMissed: false);
      await settle(tester);
      expect(
        tester
            .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
            .currentIndex,
        0,
      );

      // Tapping the highlighted Settings tab keeps its behaviour and ends
      // the tour.
      await tester.tap(settingsIcon);
      await settle(tester);
      expect(
        tester
            .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
            .currentIndex,
        nav.items.length - 1,
      );
      expect(find.byType(SettingsPage), findsOneWidget);
      // The walkthrough continues inside Settings: next step is the
      // Equipment section tab, still for the `equipment` requirement.
      final continued = container.read(guidedTourControllerProvider);
      expect(continued.isActive, isTrue);
      expect(continued.requirement, 'equipment');
      expect(
        continued.currentStep!.targetId,
        GuidedTourTargets.settingsSection('equipment'),
      );
      expect(overlay, findsOneWidget);
    });
  });

  testWidgets('with a status bar inset the banner sits below it and flush '
      'above the tab header', (tester) async {
    const topInset = 47.0;
    tester.view.padding = FakeViewPadding(top: topInset * 3);
    addTearDown(tester.view.resetPadding);
    await run(tester, progress(done: 1), () async {
      await tester.pumpWidget(harness(owner: true));
      await settle(tester);

      final membersAppBar = find.descendant(
        of: find.byType(MembersPage),
        matching: find.byType(AppBar),
      );
      final bannerRect = tester.getRect(banner);
      final appBarRect = tester.getRect(membersAppBar);
      // Not under the status bar.
      expect(bannerRect.top, moreOrLessEquals(topInset));
      // No duplicated safe-area gap between banner and the page header.
      expect(appBarRect.top, moreOrLessEquals(bannerRect.bottom));
      final toolbarHeight = tester.widget<AppBar>(membersAppBar).toolbarHeight!;
      expect(appBarRect.height, moreOrLessEquals(toolbarHeight));
      expect(find.byType(BottomNavigationBar), findsOneWidget);
    });
  });

  testWidgets('hidden banner leaves the tab header handling the inset itself', (
    tester,
  ) async {
    const topInset = 47.0;
    tester.view.padding = FakeViewPadding(top: topInset * 3);
    addTearDown(tester.view.resetPadding);
    await run(tester, progress(done: 1, legacy: true), () async {
      await tester.pumpWidget(harness(owner: true));
      await settle(tester);
      expect(banner, findsNothing);
      final membersAppBar = find.descendant(
        of: find.byType(MembersPage),
        matching: find.byType(AppBar),
      );
      final appBarRect = tester.getRect(membersAppBar);
      final toolbarHeight = tester.widget<AppBar>(membersAppBar).toolbarHeight!;
      expect(appBarRect.top, moreOrLessEquals(0));
      expect(appBarRect.height, moreOrLessEquals(toolbarHeight + topInset));
    });
  });

  testWidgets('Skip setup ends the tour without navigating', (tester) async {
    await run(tester, progress(done: 1), () async {
      await tester.pumpWidget(harness(owner: true));
      await settle(tester);
      await tester.tap(cta);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('guidedTourSkip')));
      await settle(tester);
      expect(container.read(guidedTourControllerProvider).isActive, isFalse);
      expect(find.byKey(const ValueKey('guidedTourOverlay')), findsNothing);
      expect(
        tester
            .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
            .currentIndex,
        0,
      );
      expect(find.byType(MembersPage), findsOneWidget);
    });
  });

  testWidgets('without a registered action Continue falls back to Settings', (
    tester,
  ) async {
    await run(tester, progress(done: 1), () async {
      await tester.pumpWidget(harness(owner: true));
      await settle(tester);
      container.read(setupContinueActionProvider.notifier).state = null;
      await tester.tap(cta);
      await settle(tester);
      final nav = tester.widget<BottomNavigationBar>(
        find.byType(BottomNavigationBar),
      );
      expect(nav.currentIndex, nav.items.length - 1);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(container.read(guidedTourControllerProvider).isActive, isFalse);
    });
  });

  testWidgets('registered guided-tour action takes precedence', (tester) async {
    await run(tester, progress(done: 2), () async {
      await tester.pumpWidget(harness(owner: true));
      await settle(tester);
      String? received;
      container.read(setupContinueActionProvider.notifier).state = (p, next) =>
          received = next;
      await tester.tap(cta);
      await tester.pump();
      expect(received, 'memberTypes');
      expect(
        tester
            .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
            .currentIndex,
        0,
        reason: 'no fallback navigation when an action is registered',
      );
    });
  });

  testWidgets('existing legacy studio and completed setup show no banner', (
    tester,
  ) async {
    await run(tester, progress(done: 1, legacy: true), () async {
      await tester.pumpWidget(harness(owner: true));
      await settle(tester);
      expect(banner, findsNothing);
      expect(find.byType(MembersPage), findsOneWidget);
    });
    await run(tester, progress(done: 6), () async {
      await tester.pumpWidget(harness(owner: true));
      await settle(tester);
      expect(banner, findsNothing);
    });
  });

  testWidgets('staff admin (non-owner) never sees the banner', (tester) async {
    // Settings refreshes /auth/me on entry; the server must also say
    // "not owner" or the authoritative flag would (correctly) unlock it.
    await run(tester, progress(done: 1), meIsOwner: false, () async {
      await tester.pumpWidget(harness(owner: false));
      await settle(tester);
      expect(banner, findsNothing);
      expect(find.byType(BottomNavigationBar), findsOneWidget);
    });
  });

  testWidgets('app resume triggers a single refresh, no polling', (
    tester,
  ) async {
    var calls = 0;
    await http.runWithClient(
      () async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(harness(owner: true));
        await settle(tester);
        expect(calls, 1);
        await tester.pump(const Duration(seconds: 30));
        expect(calls, 1, reason: 'no background polling');
        // Deliver the observer callback directly (the test binding's
        // lifecycle simulation trips framework-internal transition asserts).
        final observer =
            tester.state(find.byType(MainPage)) as WidgetsBindingObserver;
        observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await settle(tester);
        expect(calls, 2);
      },
      () => MockClient((r) {
        if (r.url.path.endsWith('/setup-progress')) calls++;
        return api(r, progress(done: 1));
      }),
    );
  });
}
