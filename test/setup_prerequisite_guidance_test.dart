// Contextual setup guidance for missing prerequisites: explanations with a
// relevant setup action replace dead ends; the contextual tour starts at
// that requirement and ends once it is satisfied; permissions respected;
// configured studios see the normal forms; legacy studios get guidance
// without the onboarding banner.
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
import 'package:frontend/pages/main_page.dart';
import 'package:frontend/pages/member_edit_dialog.dart';
import 'package:frontend/pages/payments_page.dart';
import 'package:frontend/pages/reservation_form_dialog.dart';
import 'package:frontend/pages/reservations_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/equipment_provider.dart';
import 'package:frontend/providers/guided_tour_provider.dart';
import 'package:frontend/providers/member_provider.dart';
import 'package:frontend/providers/member_types_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/providers/payment_method_provider.dart';
import 'package:frontend/providers/reservation_provider.dart';
import 'package:frontend/providers/salons_provider.dart';
import 'package:frontend/providers/studio_setup_progress_provider.dart';
import 'package:frontend/widgets/setup_prerequisite_notice.dart';
import 'package:frontend/widgets/setup_progress_banner.dart';

String jwt() {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'id': 1, 'studioId': 5})}.s';
}

StudioSetupProgress progressWith({
  required bool reservationReady,
  bool legacy = false,
  Map<String, bool>? requirements,
}) => StudioSetupProgress.tryFromJson({
  'studioId': 5,
  'requirements':
      requirements ??
      {
        'salons': false,
        'equipment': false,
        'memberTypes': true,
        'paymentMethods': true,
        'lessonPackages': true,
        'teachingUsers': true,
      },
  'reservationSetupReady': reservationReady,
  'setupCompleted': false,
  'legacyOnboardingCompleted': legacy,
})!;

class _Progress extends StudioSetupProgressNotifier {
  _Progress(super.ref, StudioSetupProgress? progress) {
    state = progress == null
        ? const StudioSetupProgressState(
            status: StudioSetupProgressStatus.unavailable,
          )
        : StudioSetupProgressState(
            status: StudioSetupProgressStatus.loaded,
            progress: progress,
            studioId: 5,
          );
  }
  @override
  Future<void> fetch() async {}
}

class _Salons extends SalonsProvider {
  _Salons(super.ref, List<Salon> list) {
    state = SalonsState(salons: list);
  }
  @override
  Future<void> fetchSalons() async {}
}

class _Equipment extends EquipmentProvider {
  _Equipment(super.ref, List<Equipment> list) {
    state = EquipmentState(equipmentList: list);
  }
  @override
  Future<void> fetchEquipment() async {}
}

class _Members extends MemberNotifier {
  _Members(super.ref) {
    state = MemberState(members: const [], status: MemberStatus.loaded);
  }
  @override
  Future<void> fetchMembers(String token) async {}
}

class _Reservations extends ReservationsNotifier {
  _Reservations(super.ref) {
    state = ReservationsState(reservations: const [], hasLoadedOnce: true);
  }
  @override
  Future<void> fetchReservations(
    String token, {
    String? startDate,
    String? endDate,
  }) async {}
}

class _MemberTypes extends MemberTypesProvider {
  _MemberTypes(super.ref, List<MemberType> list) {
    state = MemberTypesState(memberTypes: list);
  }
  @override
  Future<void> fetchMemberTypes() async {}
}

late ProviderContainer container;

Widget harness(
  Widget home, {
  String role = 'admin',
  List<String> permissions = const [],
  List<Salon> salons = const [],
  List<Equipment> equipment = const [],
  List<MemberType> memberTypes = const [],
  StudioSetupProgress? progress,
  List<Map<String, dynamic>> paymentMethods = const [],
}) {
  container = ProviderContainer(
    overrides: [
      authProvider.overrideWith(
        (ref) => AuthNotifier()
          ..setAuth(
            token: jwt(),
            role: role,
            assignedSalonIds: const [5],
            permissions: permissions,
            isStudioOwner: role == 'admin',
          ),
      ),
      salonsProvider.overrideWith((ref) => _Salons(ref, salons)),
      equipmentProvider.overrideWith((ref) => _Equipment(ref, equipment)),
      memberProvider.overrideWith((ref) => _Members(ref)),
      reservationsProvider.overrideWith((ref) => _Reservations(ref)),
      memberTypesProvider.overrideWith((ref) => _MemberTypes(ref, memberTypes)),
      studioSetupProgressProvider.overrideWith(
        (ref) => _Progress(ref, progress),
      ),
      paymentMethodProvider.overrideWith(
        (ref, token) => Future.value(paymentMethods),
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
    // Fresh element per harness so a new container is never bound to a
    // reused page state.
    key: UniqueKey(),
    container: container,
    child: MaterialApp(
      navigatorObservers: [container.read(guidedTourNavigatorObserverProvider)],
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
}

Future<void> run(WidgetTester tester, Future<void> Function() body) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(
    body,
    () => MockClient((_) async => http.Response('[]', 200)),
  );
}

GuidedTourState get tour => container.read(guidedTourControllerProvider);
Finder notice(String req) => find.byKey(ValueKey('setupPrerequisite-$req'));
Finder action(String req) =>
    find.byKey(ValueKey('setupPrerequisiteAction-$req'));

const reservationsPage = ReservationsPage(
  token: 'tok',
  role: 'admin',
  assignedSalonIds: [],
);
final salon = Salon(id: 5, name: 'Ana', type: 'Pilates');
final reformer = Equipment(id: 1, name: 'R1', type: 'Reformer', salonId: 5);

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

  group('contextual tour controller', () {
    test('starts at the requirement and ends once it is satisfied', () {
      var skippedPersisted = 0;
      final c = GuidedTourController(onSkipped: () => skippedPersisted++);
      c.startContextualSetup('paymentMethods');
      expect(c.state.contextual, isTrue);
      expect(c.state.requirement, 'paymentMethods');
      expect(c.state.currentStep!.targetId, GuidedTourTargets.settingsTab);

      // Other requirements still missing: must NOT continue the full setup.
      c.syncWithProgress(
        progressWith(
          reservationReady: false,
          requirements: {
            'salons': false,
            'equipment': false,
            'memberTypes': false,
            'paymentMethods': true,
            'lessonPackages': false,
            'teachingUsers': false,
          },
        ),
      );
      expect(c.state.isActive, isFalse);

      // Dismissing contextual guidance is not a setup dismissal.
      c.startContextualSetup('salons');
      c.skip();
      expect(c.state.isActive, isFalse);
      expect(skippedPersisted, 0);
      c.startSetupTour(progress: progressWith(reservationReady: false));
      c.skip();
      expect(skippedPersisted, 1);
    });
  });

  group('reservations', () {
    testWidgets('no salon: explanation + setup action; add opens guidance', (
      tester,
    ) async {
      await run(tester, () async {
        await tester.pumpWidget(
          harness(
            reservationsPage,
            progress: progressWith(reservationReady: false),
          ),
        );
        await tester.pumpAndSettle();
        expect(notice('salons'), findsOneWidget);
        expect(find.text('A salon is required first'), findsOneWidget);
        expect(find.text('Salon bulunamadı'), findsNothing);

        // "Set up now" starts contextual guidance at `salons`.
        await tester.tap(action('salons'));
        await tester.pumpAndSettle();
        expect(tour.isActive, isTrue);
        expect(tour.contextual, isTrue);
        expect(tour.requirement, 'salons');
        container.read(guidedTourControllerProvider.notifier).stop();
        await tester.pumpAndSettle();

        // The add button no longer dead-ends: it explains in a dialog.
        await tester.tap(find.byTooltip('Add Reservation'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.byType(ReservationFormDialog), findsNothing);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
      });
    });

    testWidgets('salon without equipment: guidance only when not ready', (
      tester,
    ) async {
      await run(tester, () async {
        await tester.pumpWidget(
          harness(
            reservationsPage,
            salons: [salon],
            progress: progressWith(reservationReady: false),
          ),
        );
        await tester.pumpAndSettle();
        expect(notice('equipment'), findsOneWidget);
        expect(find.text('This salon has no equipment yet'), findsOneWidget);
        await tester.tap(find.byTooltip('Add Reservation'));
        await tester.pumpAndSettle();
        expect(find.byType(ReservationFormDialog), findsNothing);
        expect(find.byType(AlertDialog), findsOneWidget);
      });

      // Server says reservations are ready elsewhere → plain empty grid,
      // no setup prompt for a salon that simply has no equipment.
      await run(tester, () async {
        await tester.pumpWidget(
          harness(
            reservationsPage,
            salons: [salon],
            progress: progressWith(reservationReady: true),
          ),
        );
        await tester.pumpAndSettle();
        expect(notice('equipment'), findsNothing);
      });
    });

    testWidgets('configured studio: normal grid and form, no guidance', (
      tester,
    ) async {
      await run(tester, () async {
        await tester.pumpWidget(
          harness(
            reservationsPage,
            salons: [salon],
            equipment: [reformer],
            progress: progressWith(reservationReady: true),
          ),
        );
        await tester.pumpAndSettle();
        expect(notice('salons'), findsNothing);
        expect(notice('equipment'), findsNothing);
        await tester.tap(find.byTooltip('Add Reservation'));
        await tester.pumpAndSettle();
        expect(find.byType(ReservationFormDialog), findsOneWidget);
      });
    });

    testWidgets('unavailable progress never blocks; local data decides', (
      tester,
    ) async {
      await run(tester, () async {
        await tester.pumpWidget(
          harness(reservationsPage, salons: [salon], equipment: [reformer]),
        );
        await tester.pumpAndSettle();
        expect(notice('equipment'), findsNothing);
        await tester.tap(find.byTooltip('Add Reservation'));
        await tester.pumpAndSettle();
        expect(find.byType(ReservationFormDialog), findsOneWidget);
      });
    });

    testWidgets(
      'legacy studio gets guidance; instructor gets explanation only',
      (tester) async {
        await run(tester, () async {
          await tester.pumpWidget(
            harness(
              reservationsPage,
              progress: progressWith(reservationReady: false, legacy: true),
            ),
          );
          await tester.pumpAndSettle();
          expect(notice('salons'), findsOneWidget);
          expect(action('salons'), findsOneWidget);
          // Banner rule is untouched: legacy studios are never prompted there.
          expect(
            shouldShowSetupProgressBanner(
              container.read(authProvider),
              container.read(studioSetupProgressProvider),
            ),
            isFalse,
          );
        });
        await run(tester, () async {
          await tester.pumpWidget(
            harness(
              const ReservationsPage(
                token: 'tok',
                role: 'instructor',
                assignedSalonIds: [5],
              ),
              role: 'instructor',
              permissions: const ['reservations'],
              progress: progressWith(reservationReady: false),
            ),
          );
          await tester.pumpAndSettle();
          expect(notice('salons'), findsOneWidget);
          expect(action('salons'), findsNothing);
          expect(
            find.textContaining('Ask your studio administrator'),
            findsOneWidget,
          );
        });
      },
    );
  });

  group('member creation', () {
    Widget dialogHost() => Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => MemberEditDialog(
              token: 'tok',
              onSave: (_, _, _, _, _, _, _, _) async => null,
            ),
          ),
          child: const Text('open'),
        ),
      ),
    );

    testWidgets('no member type: notice replaces the dropdown, save disabled, '
        'Set up now closes the form and starts guidance', (tester) async {
      await run(tester, () async {
        await tester.pumpWidget(harness(dialogHost()));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(notice('memberTypes'), findsOneWidget);
        expect(find.byType(DropdownButtonFormField<int>), findsNothing);
        final save = tester.widget<ElevatedButton>(
          find.byType(ElevatedButton).last,
        );
        expect(save.onPressed, isNull);

        await tester.ensureVisible(action('memberTypes'));
        await tester.tap(action('memberTypes'));
        await tester.pumpAndSettle();
        expect(find.byType(MemberEditDialog), findsNothing, reason: 'closed');
        expect(tour.contextual, isTrue);
        expect(tour.requirement, 'memberTypes');
      });
    });

    testWidgets('with member types the normal form is shown', (tester) async {
      await run(tester, () async {
        await tester.pumpWidget(
          harness(
            dialogHost(),
            memberTypes: [MemberType(id: '1', name: 'Group', color: '#FFFFFF')],
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(notice('memberTypes'), findsNothing);
        expect(find.byType(DropdownButtonFormField<int>), findsOneWidget);
        expect(
          tester
              .widget<ElevatedButton>(find.byType(ElevatedButton).last)
              .onPressed,
          isNotNull,
        );
      });
    });
  });

  group('payment creation', () {
    Widget dialogHost() => Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => const PaymentFormDialog(memberId: 7, token: 'tok'),
          ),
          child: const Text('open'),
        ),
      ),
    );

    testWidgets('no payment method: notice instead of an empty dropdown', (
      tester,
    ) async {
      await run(tester, () async {
        await tester.pumpWidget(harness(dialogHost()));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(notice('paymentMethods'), findsOneWidget);
        expect(find.byType(DropdownButtonFormField<int>), findsNothing);
        await tester.tap(action('paymentMethods'));
        await tester.pumpAndSettle();
        expect(find.byType(PaymentFormDialog), findsNothing);
        expect(tour.requirement, 'paymentMethods');
        expect(tour.contextual, isTrue);
      });
    });

    testWidgets('with payment methods the dropdown is shown', (tester) async {
      await run(tester, () async {
        await tester.pumpWidget(
          harness(
            dialogHost(),
            paymentMethods: const [
              {'id': 1, 'name': 'Cash'},
            ],
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(notice('paymentMethods'), findsNothing);
        expect(find.byType(DropdownButtonFormField<int>), findsOneWidget);
      });
    });
  });

  group('package assignment', () {
    testWidgets('prerequisite dialog explains and can be dismissed', (
      tester,
    ) async {
      await run(tester, () async {
        await tester.pumpWidget(
          harness(
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () =>
                      showSetupPrerequisiteDialog(context, 'lessonPackages'),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(notice('lessonPackages'), findsOneWidget);
        expect(find.text('A lesson package is required first'), findsOneWidget);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(notice('lessonPackages'), findsNothing);
        expect(tour.isActive, isFalse, reason: 'dismissal starts nothing');
      });
    });
  });

  group('launchContextualSetup navigation', () {
    /// Entry → shell (named MainPage route) → pushed page → dialog, like the
    /// real app after login (EntryPage stays first on the stack).
    Future<NavigatorState> stackUp(WidgetTester tester) async {
      await tester.pumpWidget(
        harness(const Scaffold(body: Text('entry'), key: ValueKey('entry'))),
      );
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.push(
        MaterialPageRoute(
          settings: const RouteSettings(name: MainPage.routeName),
          builder: (_) =>
              const Scaffold(body: Text('shell'), key: ValueKey('shell')),
        ),
      );
      await tester.pumpAndSettle();
      nav.push(
        MaterialPageRoute(
          builder: (_) =>
              const Scaffold(body: Text('detail'), key: ValueKey('detail')),
        ),
      );
      await tester.pumpAndSettle();
      showDialog<void>(
        context: nav.context,
        builder: (_) => const AlertDialog(
          content: SetupPrerequisiteNotice(requirement: 'equipment'),
        ),
      );
      await tester.pumpAndSettle();
      expect(action('equipment'), findsOneWidget);
      return nav;
    }

    testWidgets(
      'Set up now returns to the authenticated shell, never past it',
      (tester) async {
        await run(tester, () async {
          await stackUp(tester);
          await tester.tap(action('equipment'));
          await tester.pumpAndSettle();

          expect(find.byKey(const ValueKey('shell')), findsOneWidget);
          expect(find.byKey(const ValueKey('detail')), findsNothing);
          expect(find.byType(AlertDialog), findsNothing);
          expect(
            find.byKey(const ValueKey('entry')),
            findsNothing,
            reason: 'popping to the first route looked like a logout',
          );
          expect(container.read(authProvider).token, isNotNull);
          expect(tour.isActive, isTrue);
          expect(tour.contextual, isTrue);
          expect(tour.requirement, 'equipment');
        });
      },
    );

    testWidgets('MainPage as home (session restore) is the first route', (
      tester,
    ) async {
      await run(tester, () async {
        await tester.pumpWidget(
          harness(const Scaffold(body: Text('shell'), key: ValueKey('shell'))),
        );
        final nav = tester.state<NavigatorState>(find.byType(Navigator));
        showDialog<void>(
          context: nav.context,
          builder: (_) => const AlertDialog(
            content: SetupPrerequisiteNotice(requirement: 'salons'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(action('salons'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byKey(const ValueKey('shell')), findsOneWidget);
        expect(tour.requirement, 'salons');
      });
    });
  });
}
