// Reservation detail dialog → member profile navigation:
// - the member row is tappable with a chevron only when authorized and pops
//   a sentinel so the caller closes the dialog before navigating;
// - ReservationsPage pushes MemberDetailPage for the reservation's member,
//   keeps its calendar state on return and refreshes members;
// - edit/delete/close actions are unchanged.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/models/equipment.dart';
import 'package:frontend/models/member.dart';
import 'package:frontend/models/reservation.dart';
import 'package:frontend/models/salon.dart';
import 'package:frontend/pages/member_detail_page.dart';
import 'package:frontend/pages/reservation_detail_dialog.dart';
import 'package:frontend/pages/reservations_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/equipment_provider.dart';
import 'package:frontend/providers/member_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/providers/reservation_provider.dart';
import 'package:frontend/providers/salons_provider.dart';
import 'package:frontend/theme/app_design_tokens.dart';

final today = DateTime.now();

final member = Member(
  id: 7,
  name: 'Ayşe Yılmaz',
  phone: '',
  email: '',
  memberTypeId: 1,
  memberTypeName: 'Standart',
  memberTypeColor: '#8CD6BA',
  assignedSalonIds: const [5],
  remainingLessons: 2,
  totalDebt: 0,
);

final otherMember = Member(
  id: 8,
  name: 'Mehmet',
  phone: '',
  email: '',
  memberTypeId: 1,
  memberTypeName: 'Standart',
  memberTypeColor: '#8CD6BA',
  assignedSalonIds: const [9],
  remainingLessons: 0,
  totalDebt: 0,
);

Reservation reservationFor(Member m) => Reservation(
  id: 100 + m.id,
  salonId: 5,
  equipmentId: 1,
  memberId: m.id,
  memberName: m.name,
  memberTypeId: 1,
  memberTypeName: 'Standart',
  memberTypeColor: '#8CD6BA',
  date: DateTime(today.year, today.month, today.day),
  hour: 9,
);

class _Salons extends SalonsProvider {
  _Salons(super.ref) {
    state = SalonsState(
      salons: [Salon(id: 5, name: 'Ana', type: 'Pilates')],
    );
  }
  @override
  Future<void> fetchSalons() async {}
}

class _Equipment extends EquipmentProvider {
  _Equipment(super.ref) {
    state = EquipmentState(
      equipmentList: [
        Equipment(id: 1, name: 'Reformer 1', type: 'Reformer', salonId: 5),
      ],
    );
  }
  @override
  Future<void> fetchEquipment() async {}
}

class _Members extends MemberNotifier {
  _Members(super.ref, this.list) {
    state = MemberState(members: list, status: MemberStatus.loaded);
  }
  final List<Member> list;
  int fetches = 0;
  @override
  Future<void> fetchMembers(String token) async {
    fetches++;
  }
}

class _Reservations extends ReservationsNotifier {
  _Reservations(super.ref, List<Reservation> list) {
    state = ReservationsState(reservations: list, hasLoadedOnce: true);
  }
  @override
  Future<void> fetchReservations(
    String token, {
    String? startDate,
    String? endDate,
  }) async {}
}

class Harness {
  late final ProviderContainer container;
  final http.Request? Function(http.Request)? onRequest;
  Harness({this.onRequest});

  Future<http.Response> handle(http.Request request) async {
    onRequest?.call(request);
    if (request.url.path.endsWith('/settings/members/7')) {
      return http.Response(
        jsonEncode({
          'id': 7,
          'name': 'Ayşe Yılmaz',
          'phone': '',
          'email': '',
          'memberTypeId': 1,
          'assignedSalonIds': [5],
          'remainingLessons': 2,
          'totalDebt': 0,
          'isActive': true,
          'assignedLessonPackages': <dynamic>[],
        }),
        200,
      );
    }
    return http.Response('[]', 200);
  }

  Widget build({
    required String role,
    List<int> salons = const [],
    List<String> permissions = const [],
    required List<Member> members,
    required List<Reservation> reservations,
  }) {
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(
          (ref) => AuthNotifier()
            ..setAuth(
              token: 'tok',
              role: role,
              assignedSalonIds: salons,
              permissions: permissions,
            ),
        ),
        salonsProvider.overrideWith((ref) => _Salons(ref)),
        equipmentProvider.overrideWith((ref) => _Equipment(ref)),
        memberProvider.overrideWith((ref) => _Members(ref, members)),
        reservationsProvider.overrideWith(
          (ref) => _Reservations(ref, reservations),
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
        home: ReservationsPage(
          token: 'tok',
          role: role,
          assignedSalonIds: salons,
        ),
      ),
    );
  }
}

Future<void> run(WidgetTester tester, Harness h, Future<void> Function() body) {
  tester.view.physicalSize = const Size(1400, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(body, () => MockClient(h.handle));
}

final memberRow = find.byKey(const ValueKey('reservationMemberRow'));
// The page has its own date-navigation chevron; scope to the member row.
final memberChevron = find.descendant(
  of: memberRow,
  matching: find.byIcon(Icons.chevron_right),
);

Widget dialogHost(Widget dialog, void Function(Object?) onResult) {
  return MaterialApp(
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          onResult(
            await showDialog<String>(context: context, builder: (_) => dialog),
          );
        },
        child: const Text('open'),
      ),
    ),
  );
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });

  group('ReservationDetailDialog member row', () {
    testWidgets('authorized: shows chevron and pops the open-member result', (
      tester,
    ) async {
      Object? result;
      await tester.pumpWidget(
        dialogHost(
          ReservationDetailDialog(
            reservation: reservationFor(member),
            canOpenMember: true,
          ),
          (r) => result = r,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      expect(find.textContaining('Ayşe Yılmaz'), findsOneWidget);

      await tester.tap(memberRow);
      await tester.pumpAndSettle();
      expect(result, ReservationDetailDialog.openMemberResult);
      expect(find.byType(ReservationDetailDialog), findsNothing);
    });

    testWidgets('unauthorized: no chevron, row is inert, actions intact', (
      tester,
    ) async {
      Object? result = 'untouched';
      await tester.pumpWidget(
        dialogHost(
          ReservationDetailDialog(reservation: reservationFor(member)),
          (r) => result = r,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.chevron_right), findsNothing);
      expect(tester.widget<InkWell>(memberRow).onTap, isNull);

      await tester.tap(memberRow);
      await tester.pumpAndSettle();
      expect(find.byType(ReservationDetailDialog), findsOneWidget);
      expect(result, 'untouched');

      // Edit / delete / close still present.
      expect(find.byIcon(AppIcons.edit), findsOneWidget);
      expect(find.byIcon(AppIcons.delete), findsOneWidget);
      await tester.tap(find.byIcon(AppIcons.close));
      await tester.pumpAndSettle();
      expect(result, isNull);
    });
  });

  group('ReservationsPage → MemberDetailPage', () {
    testWidgets('admin opens the profile and the calendar state survives', (
      tester,
    ) async {
      final h = Harness();
      await run(tester, h, () async {
        await tester.pumpWidget(
          h.build(
            role: 'admin',
            members: [member],
            reservations: [reservationFor(member)],
          ),
        );
        await tester.pumpAndSettle();

        final card = find.text('Ayşe');
        expect(card, findsOneWidget);
        await tester.ensureVisible(card);
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(find.byType(ReservationDetailDialog), findsOneWidget);
        expect(memberChevron, findsOneWidget);

        final members = h.container.read(memberProvider.notifier) as _Members;
        final fetchesBefore = members.fetches;
        await tester.tap(memberRow);
        await tester.pumpAndSettle();
        expect(find.byType(ReservationDetailDialog), findsNothing);
        expect(find.byType(MemberDetailPage), findsOneWidget);
        expect(find.text('Ayşe Yılmaz'), findsWidgets);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(ReservationsPage), findsOneWidget);
        expect(find.byType(MemberDetailPage), findsNothing);
        // Same day/salon still rendered: the card is still on screen.
        expect(find.text('Ayşe'), findsOneWidget);
        expect(members.fetches, fetchesBefore + 1);
      });
    });

    testWidgets('instructor without access sees no member affordance', (
      tester,
    ) async {
      final h = Harness();
      await run(tester, h, () async {
        await tester.pumpWidget(
          h.build(
            role: 'instructor',
            salons: const [5],
            permissions: const ['reservations'], // no `members`
            members: [member],
            reservations: [reservationFor(member)],
          ),
        );
        await tester.pumpAndSettle();
        final card = find.text('Ayşe');
        await tester.ensureVisible(card);
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(find.byType(ReservationDetailDialog), findsOneWidget);
        expect(memberChevron, findsNothing);
        await tester.tap(memberRow);
        await tester.pumpAndSettle();
        expect(find.byType(ReservationDetailDialog), findsOneWidget);
        expect(find.byType(MemberDetailPage), findsNothing);
      });
    });

    testWidgets('navigation targets the reservation\'s own member', (
      tester,
    ) async {
      final requested = <String>[];
      final h2 = Harness(
        onRequest: (r) {
          requested.add(r.url.path);
          return null;
        },
      );
      await run(tester, h2, () async {
        await tester.pumpWidget(
          h2.build(
            role: 'admin',
            members: [otherMember, member],
            reservations: [reservationFor(member)],
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Ayşe'));
        await tester.tap(find.text('Ayşe'));
        await tester.pumpAndSettle();
        await tester.tap(memberRow);
        await tester.pumpAndSettle();
        final page = tester.widget<MemberDetailPage>(
          find.byType(MemberDetailPage),
        );
        expect(page.member.id, 7);
        expect(
          requested.where((p) => p.endsWith('/settings/members/7')),
          isNotEmpty,
        );
        expect(
          requested.where((p) => p.endsWith('/settings/members/8')),
          isEmpty,
        );
      });
    });
  });
}
