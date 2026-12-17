// Shared setup progress banner: visibility rules (owner, incomplete, not a
// legacy-wizard studio), live updates via the centralized invalidation
// signal with coalescing, session isolation, and the Continue action.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/models/equipment.dart';
import 'package:frontend/models/salon.dart';
import 'package:frontend/models/studio_setup_progress.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/equipment_provider.dart';
import 'package:frontend/providers/instructors_provider.dart';
import 'package:frontend/providers/lesson_packages_provider.dart';
import 'package:frontend/providers/member_types_provider.dart';
import 'package:frontend/providers/payment_methods_provider.dart';
import 'package:frontend/providers/salons_provider.dart';
import 'package:frontend/providers/studio_setup_progress_provider.dart';
import 'package:frontend/widgets/setup_progress_banner.dart';
import 'package:frontend/models/instructor.dart';
import 'package:frontend/models/lesson_package.dart';

String jwt({int id = 1, int studioId = 5}) {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'id': id, 'studioId': studioId})}.s';
}

Map<String, dynamic> payload({
  int studioId = 5,
  int done = 2,
  bool legacy = false,
}) {
  const keys = StudioSetupProgress.knownRequirementKeys;
  return {
    'studioId': studioId,
    'requirements': {for (var i = 0; i < keys.length; i++) keys[i]: i < done},
    'completedCount': done,
    'totalCount': keys.length,
    'progressPercent': (done * 100 / keys.length).round(),
    'reservationSetupReady': done >= 2,
    'setupCompleted': done == keys.length,
    'legacyOnboardingCompleted': legacy,
  };
}

class Server {
  int done;
  bool legacy;
  bool hold = false;
  final held = <Completer<http.Response>>[];
  int calls = 0;
  Server({this.done = 2, this.legacy = false});

  Future<http.Response> handle(http.Request r) async {
    if (r.url.path.endsWith('/settings/studio/setup-progress')) {
      calls++;
      if (hold) {
        final c = Completer<http.Response>();
        held.add(c);
        return c.future;
      }
      return http.Response(
        jsonEncode(payload(done: done, legacy: legacy)),
        200,
      );
    }
    // Resource mutations and their follow-up list fetches succeed.
    if (r.method == 'GET') return http.Response('[]', 200);
    return http.Response(
      '{"id":1}',
      r.method == 'POST' ? 201 : (r.method == 'DELETE' ? 204 : 200),
    );
  }

  void release() {
    for (final c in held) {
      c.complete(
        http.Response(jsonEncode(payload(done: done, legacy: legacy)), 200),
      );
    }
    held.clear();
  }
}

late ProviderContainer container;
final continues = <String?>[];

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
      home: Scaffold(
        body: Column(
          children: [
            SetupProgressBanner(
              onContinue: (progress, next) => continues.add(next),
            ),
            const Expanded(child: SizedBox()),
          ],
        ),
      ),
    ),
  );
}

final banner = find.byKey(const ValueKey('setupProgressBanner'));

Future<void> run(WidgetTester tester, Server s, Future<void> Function() body) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(body, () => MockClient(s.handle));
}

Future<void> fetch() =>
    container.read(studioSetupProgressProvider.notifier).fetch();

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });
  setUp(() {
    continues.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => call.method == 'read' ? jwt() : null,
        );
  });

  test('nextMissingRequirement follows setup priority', () {
    final p = StudioSetupProgress.tryFromJson({
      'studioId': 5,
      'requirements': {
        'teachingUsers': false,
        'lessonPackages': false,
        'equipment': false,
        'salons': true,
        'memberTypes': true,
        'paymentMethods': false,
      },
    })!;
    expect(p.nextMissingRequirement, 'equipment');
    expect(
      StudioSetupProgress.tryFromJson(payload(done: 6))!.nextMissingRequirement,
      isNull,
    );
  });

  testWidgets('owner with incomplete setup sees counts, bar, next and CTA', (
    tester,
  ) async {
    final s = Server(done: 2);
    await run(tester, s, () async {
      await tester.pumpWidget(harness(owner: true));
      await fetch();
      await tester.pumpAndSettle();
      expect(banner, findsOneWidget);
      expect(find.text('2/6 · 33%'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byKey(const ValueKey('setupProgressBar')),
            )
            .value,
        closeTo(0.33, 0.01),
      );
      // salons+equipment done → next priority is member types.
      expect(find.text('Next: Add a member type'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('setupProgressContinue')));
      expect(continues, ['memberTypes']);
    });
  });

  testWidgets('hidden for non-owners, completed setup, legacy studios, '
      'and while loading/unavailable', (tester) async {
    // Non-owner staff admin.
    var s = Server(done: 2);
    await run(tester, s, () async {
      await tester.pumpWidget(harness(owner: false));
      await fetch();
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
    });

    // Setup complete.
    s = Server(done: 6);
    await run(tester, s, () async {
      await tester.pumpWidget(harness(owner: true));
      await fetch();
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
    });

    // Existing studio that finished the legacy wizard: never prompted.
    s = Server(done: 1, legacy: true);
    await run(tester, s, () async {
      await tester.pumpWidget(harness(owner: true));
      await fetch();
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
    });

    // Loading / unavailable.
    s = Server(done: 2)..hold = true;
    await run(tester, s, () async {
      await tester.pumpWidget(harness(owner: true));
      final pending = fetch();
      await tester.pump();
      expect(banner, findsNothing, reason: 'loading');
      s.hold = false;
      s.release();
      await pending;
      await tester.pumpAndSettle();
      expect(banner, findsOneWidget);
    });
    await run(tester, s, () async {
      await http.runWithClient(() async {
        await fetch();
        await tester.pumpAndSettle();
        expect(banner, findsNothing, reason: 'unavailable hides banner');
      }, () => MockClient((_) async => http.Response('', 500)));
    });
  });

  testWidgets('mutations refresh progress once per burst via the signal', (
    tester,
  ) async {
    final s = Server(done: 2);
    await run(tester, s, () async {
      await tester.pumpWidget(harness(owner: true));
      await fetch();
      await tester.pumpAndSettle();
      expect(s.calls, 1);
      expect(find.text('2/6 · 33%'), findsOneWidget);

      // A real salon create goes through salonsProvider → bumps the signal.
      s.done = 3;
      await container
          .read(salonsProvider.notifier)
          .addSalon(Salon(id: 0, name: 'Main', type: 'Pilates'));
      await tester.pumpAndSettle();
      expect(s.calls, 2);
      expect(find.text('3/6 · 50%'), findsOneWidget);
      expect(find.text('Next: Add a payment method'), findsOneWidget);

      // Burst while in flight → exactly one follow-up request.
      s.hold = true;
      markSetupProgressStale(container.read);
      await tester.pump();
      expect(s.calls, 3);
      markSetupProgressStale(container.read);
      markSetupProgressStale(container.read);
      await tester.pump();
      expect(s.calls, 3);
      s.hold = false;
      s.done = 4;
      s.release();
      await tester.pumpAndSettle();
      expect(s.calls, 4);
      expect(find.text('4/6 · 67%'), findsOneWidget);
    });
  });

  testWidgets('every setup resource provider signals on success only', (
    tester,
  ) async {
    final s = Server();
    await run(tester, s, () async {
      await tester.pumpWidget(harness(owner: true));
      int bumps() => container.read(setupProgressInvalidationProvider);

      final actions = <String, Future<void> Function()>{
        'salon': () => container
            .read(salonsProvider.notifier)
            .addSalon(Salon(id: 0, name: 'A', type: 'Yoga')),
        'equipment': () => container
            .read(equipmentProvider.notifier)
            .addEquipment(Equipment(id: 0, name: 'M', type: 'Mat', salonId: 1)),
        'memberType': () => container
            .read(memberTypesProvider.notifier)
            .addMemberType(
              MemberType(
                id: '',
                name: 'G',
                color: '#FFFFFF',
                sessionType: 'group',
                isCardBased: false,
                cardUsageFee: 0,
              ),
            ),
        'paymentMethod': () => container
            .read(paymentMethodsProvider.notifier)
            .addPaymentMethod(PaymentMethod(id: '', name: 'Cash')),
        'lessonPackage': () => container
            .read(lessonPackagesProvider.notifier)
            .addLessonPackage(
              LessonPackage(id: '', name: 'P', lessonCount: 8, price: 100),
            ),
        'instructor': () => container
            .read(instructorsProvider.notifier)
            .addInstructor(
              Instructor(
                id: '',
                username: 'coach',
                password: 'secret1',
                assignedSalonIds: const [1],
                permissions: const ['members'],
              ),
            ),
      };
      for (final entry in actions.entries) {
        final before = bumps();
        await entry.value();
        expect(bumps(), before + 1, reason: '${entry.key} should signal');
      }

      // Failures never signal.
      await http.runWithClient(() async {
        final before = bumps();
        await container
            .read(salonsProvider.notifier)
            .addSalon(Salon(id: 0, name: 'B', type: 'Yoga'));
        expect(bumps(), before);
      }, () => MockClient((_) async => http.Response('{"error":"x"}', 400)));
    });
  });

  testWidgets('logout hides the banner and a new studio session reloads', (
    tester,
  ) async {
    final s = Server(done: 2);
    await run(tester, s, () async {
      await tester.pumpWidget(harness(owner: true));
      await fetch();
      await tester.pumpAndSettle();
      expect(banner, findsOneWidget);

      await container.read(authProvider.notifier).logout();
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
      expect(
        container.read(studioSetupProgressProvider).status,
        StudioSetupProgressStatus.idle,
      );

      // Different studio signs in: server now reports studio 9 at 5/6.
      container
          .read(authProvider.notifier)
          .setAuth(
            token: jwt(id: 2, studioId: 9),
            role: 'admin',
            assignedSalonIds: const [],
            permissions: const [],
            isStudioOwner: true,
          );
      await http.runWithClient(
        () async {
          await fetch();
          await tester.pumpAndSettle();
        },
        () => MockClient(
          (_) async =>
              http.Response(jsonEncode(payload(studioId: 9, done: 5)), 200),
        ),
      );
      expect(container.read(studioSetupProgressProvider).studioId, 9);
      expect(find.text('5/6 · 83%'), findsOneWidget);
    });
  });
}
