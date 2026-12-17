// Full resource walkthrough: Settings tab → section tab → add button, with
// the real Settings forms. Steps advance only when refreshed server progress
// confirms the record; cancel/failure keep the current step; the flow runs
// to the next missing requirement and stops when complete. Skip stays
// available while a form is open without discarding input.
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
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/guided_tour_provider.dart';
import 'package:frontend/providers/main_navigation_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/providers/studio_setup_progress_provider.dart';

String jwt() {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'id': 1, 'studioId': 5})}.s';
}

/// Fake studio backend: progress derives from the records created through
/// the real Settings forms; creation can be forced to fail.
class Studio {
  final salons = <Map<String, dynamic>>[];
  final satisfied = <String>{
    'equipment',
    'memberTypes',
    'paymentMethods',
    'lessonPackages',
    'teachingUsers',
  };
  bool failCreate = false;
  bool legacy = false;
  int progressCalls = 0;
  final paths = <String>[];

  Map<String, dynamic> progress() {
    final req = {
      'salons': salons.isNotEmpty,
      'equipment': satisfied.contains('equipment'),
      'memberTypes': satisfied.contains('memberTypes'),
      'paymentMethods': satisfied.contains('paymentMethods'),
      'lessonPackages': satisfied.contains('lessonPackages'),
      'teachingUsers': satisfied.contains('teachingUsers'),
    };
    final done = req.values.where((v) => v).length;
    return {
      'studioId': 5,
      'requirements': req,
      'completedCount': done,
      'totalCount': 6,
      'progressPercent': (done * 100 / 6).round(),
      'reservationSetupReady': false,
      'setupCompleted': done == 6,
      'legacyOnboardingCompleted': legacy,
    };
  }

  Future<http.Response> handle(http.Request r) async {
    paths.add('${r.method} ${r.url.path}');
    final p = r.url.path;
    if (p.endsWith('/settings/studio/setup-progress')) {
      progressCalls++;
      return http.Response(jsonEncode(progress()), 200);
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
    if (p.endsWith('/settings/salons')) {
      if (r.method == 'POST') {
        if (failCreate) {
          return http.Response(jsonEncode({'message': 'Salon exists'}), 400);
        }
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        salons.add({
          'id': salons.length + 1,
          'name': body['name'],
          'type': body['type'],
        });
        return http.Response(jsonEncode(salons.last), 201);
      }
      return http.Response(jsonEncode(salons), 200);
    }
    if (p.contains('subscription')) {
      return http.Response(jsonEncode({'subscriptionStatus': 'active'}), 200);
    }
    return http.Response('[]', 200);
  }
}

late ProviderContainer container;

Widget harness() {
  container = ProviderContainer(
    overrides: [
      authProvider.overrideWith(
        (ref) => AuthNotifier()
          ..setAuth(
            token: jwt(),
            role: 'admin',
            assignedSalonIds: const [],
            permissions: const [],
            isStudioOwner: true,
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

Future<void> run(WidgetTester tester, Studio s, Future<void> Function() body) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(body, () => MockClient(s.handle));
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

GuidedTourState get tour => container.read(guidedTourControllerProvider);
final overlay = find.byKey(const ValueKey('guidedTourOverlay'));
final cta = find.byKey(const ValueKey('setupProgressContinue'));
final floatingSkip = find.byKey(const ValueKey('guidedTourFloatingSkip'));
final salonFab = find.byKey(const ValueKey('addSalonFab'));

Future<void> openTourToSalonAddStep(WidgetTester tester) async {
  await tester.tap(cta);
  await settle(tester);
  expect(tour.requirement, 'salons');
  expect(tour.currentStep!.targetId, GuidedTourTargets.settingsTab);

  await tester.tap(find.byIcon(Icons.settings));
  await settle(tester);
  expect(
    tour.currentStep!.targetId,
    GuidedTourTargets.settingsSection('salons'),
  );
  expect(find.text('Open Salon'), findsOneWidget);

  await tester.tap(find.text('Salon'));
  await settle(tester);
  expect(tour.currentStep!.targetId, GuidedTourTargets.settingsAdd('salons'));
  expect(find.text('Add a salon'), findsWidgets);
  expect(container.read(settingsActiveSectionProvider), 'salons');
}

Future<void> fillSalonForm(WidgetTester tester, String name) async {
  await tester.enterText(find.byType(TextFormField).first, name);
  await tester.tap(find.byType(DropdownButtonFormField<String>));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Pilates').last);
  await tester.pumpAndSettle();
}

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

  testWidgets('walkthrough: tab → section → add; cancel keeps the step; '
      'save advances only after server progress confirms; completes', (
    tester,
  ) async {
    final s = Studio();
    await run(tester, s, () async {
      await tester.pumpWidget(harness());
      await settle(tester);
      expect(find.text('5/6 · 83%'), findsOneWidget);
      await openTourToSalonAddStep(tester);

      // Add button opens the real form → overlay suspended, floating skip.
      await tester.tap(salonFab);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tour.suspended, isTrue);
      expect(overlay, findsNothing);
      expect(floatingSkip, findsOneWidget);

      // Cancel → back on the same add step, nothing created.
      await tester.tap(find.text('İptal'));
      await settle(tester);
      expect(tour.suspended, isFalse);
      expect(
        tour.currentStep!.targetId,
        GuidedTourTargets.settingsAdd('salons'),
      );
      expect(overlay, findsOneWidget);
      expect(floatingSkip, findsNothing);
      expect(s.salons, isEmpty);

      // Failed save → form stays open, step unchanged, no progress refetch.
      final progressBefore = s.progressCalls;
      s.failCreate = true;
      await tester.tap(salonFab);
      await settle(tester);
      await fillSalonForm(tester, 'Main Hall');
      await tester.tap(find.text('Ekle'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(s.progressCalls, progressBefore);
      expect(tour.requirement, 'salons');
      await tester.tap(find.text('İptal'));
      await settle(tester);
      // Let the failure snackbar (which overlaps the FAB) go away.
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);

      // Successful save → mutation signal → progress refetch → advance.
      s.failCreate = false;
      await tester.tap(salonFab);
      await settle(tester);
      await fillSalonForm(tester, 'Main Hall');
      await tester.tap(find.text('Ekle'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(s.salons, hasLength(1));
      expect(s.progressCalls, greaterThan(progressBefore));
      // All other requirements were already satisfied → setup complete.
      expect(tour.isActive, isFalse);
      expect(overlay, findsNothing);
      expect(find.byKey(const ValueKey('setupProgressBanner')), findsNothing);
      // User stays where they were (Settings › Salons), app unblocked.
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.text('Main Hall'), findsWidgets);
    });
  });

  testWidgets('continues to the next missing requirement in priority order', (
    tester,
  ) async {
    final s = Studio()..satisfied.remove('paymentMethods');
    await run(tester, s, () async {
      await tester.pumpWidget(harness());
      await settle(tester);
      await openTourToSalonAddStep(tester);
      await tester.tap(salonFab);
      await settle(tester);
      await fillSalonForm(tester, 'Hall');
      await tester.tap(find.text('Ekle'));
      await settle(tester);

      // Salons satisfied → next missing is paymentMethods; already in
      // Settings so the tab step is skipped and the section step shows.
      expect(tour.isActive, isTrue);
      expect(tour.requirement, 'paymentMethods');
      expect(
        tour.currentStep!.targetId,
        GuidedTourTargets.settingsSection('paymentMethods'),
      );
      expect(find.text('Open Payment Methods'), findsOneWidget);

      await tester.tap(find.text('Payment Methods'));
      await settle(tester);
      expect(
        tour.currentStep!.targetId,
        GuidedTourTargets.settingsAdd('paymentMethods'),
      );
      expect(find.byKey(const ValueKey('addPaymentMethodFab')), findsOneWidget);
    });
  });

  testWidgets('already-open Settings section starts at the add button', (
    tester,
  ) async {
    final s = Studio();
    await run(tester, s, () async {
      await tester.pumpWidget(harness());
      await settle(tester);
      await tester.tap(find.byIcon(Icons.settings));
      await settle(tester);
      // The scrollable TabBar keeps "Salon" off-screen until scrolled.
      await tester.ensureVisible(find.text('Salon'));
      await tester.tap(find.text('Salon'));
      await settle(tester);
      expect(tour.isActive, isFalse);
      expect(container.read(settingsActiveSectionProvider), 'salons');

      await tester.tap(cta);
      await settle(tester);
      expect(tour.requirement, 'salons');
      expect(
        tour.currentStep!.targetId,
        GuidedTourTargets.settingsAdd('salons'),
      );
      expect(overlay, findsOneWidget);
      expect(
        find.byType(AlertDialog),
        findsNothing,
        reason: 'never auto-opens',
      );
    });
  });

  testWidgets('navigating to the right section by hand skips that step', (
    tester,
  ) async {
    final s = Studio();
    await run(tester, s, () async {
      await tester.pumpWidget(harness());
      await settle(tester);
      await tester.tap(cta);
      await settle(tester);
      expect(tour.currentStep!.targetId, GuidedTourTargets.settingsTab);

      // Other tabs are blocked, but the Settings tab is the target.
      await tester.tap(find.byIcon(Icons.settings));
      await settle(tester);
      expect(
        tour.currentStep!.targetId,
        GuidedTourTargets.settingsSection('salons'),
      );

      // Swipe the TabBarView instead of tapping the tab: still recognised.
      final controller = DefaultTabController.of(
        tester.element(find.byType(TabBar)),
      );
      controller.animateTo(controller.length - 2); // Salons index
      await settle(tester);
      expect(container.read(settingsActiveSectionProvider), 'salons');
      expect(
        tour.currentStep!.targetId,
        GuidedTourTargets.settingsAdd('salons'),
      );
    });
  });

  testWidgets('floating Skip while the form is open keeps the typed input', (
    tester,
  ) async {
    final s = Studio();
    await run(tester, s, () async {
      await tester.pumpWidget(harness());
      await settle(tester);
      await openTourToSalonAddStep(tester);
      await tester.tap(salonFab);
      await settle(tester);
      await tester.enterText(find.byType(TextFormField).first, 'Draft Hall');
      expect(floatingSkip, findsOneWidget);

      await tester.tap(floatingSkip);
      await settle(tester);
      expect(tour.isActive, isFalse);
      expect(floatingSkip, findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget, reason: 'form kept');
      expect(find.text('Draft Hall'), findsOneWidget, reason: 'input kept');

      await tester.tap(find.text('İptal'));
      await settle(tester);
      expect(overlay, findsNothing);
      expect(s.salons, isEmpty);
    });
  });

  testWidgets('unrelated page navigation stops the tour', (tester) async {
    final s = Studio();
    await run(tester, s, () async {
      await tester.pumpWidget(harness());
      await settle(tester);
      await tester.tap(cta);
      await settle(tester);
      expect(tour.isActive, isTrue);
      Navigator.of(tester.element(find.byType(MainPage))).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('X')),
        ),
      );
      await settle(tester);
      expect(tour.isActive, isFalse);
    });
  });

  testWidgets('add steps never complete on tap alone', (tester) async {
    final s = Studio();
    await run(tester, s, () async {
      await tester.pumpWidget(harness());
      await settle(tester);
      await openTourToSalonAddStep(tester);
      container
          .read(guidedTourControllerProvider.notifier)
          .notifyTargetActivated(GuidedTourTargets.settingsAdd('salons'));
      expect(
        tour.currentStep!.targetId,
        GuidedTourTargets.settingsAdd('salons'),
      );
      // A progress refresh that does not satisfy the requirement is ignored.
      await container.read(studioSetupProgressProvider.notifier).fetch();
      await settle(tester);
      expect(tour.requirement, 'salons');
      expect(
        tour.currentStep!.targetId,
        GuidedTourTargets.settingsAdd('salons'),
      );
    });
  });
}
