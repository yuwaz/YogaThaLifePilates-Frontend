// Member history navigation and actions:
// - MemberDetailPage shows tappable Attendance/Payment History cards (gated
//   by the attendances/payments permissions), pushes the history pages and
//   refetches the detail when they pop;
// - history pages expose an "add" action with the member preselected and
//   load their own data when opened before the main tabs;
// - attendance record rows open MemberDetailPage only when the viewer may
//   access that member.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/models/attendance.dart';
import 'package:frontend/models/member.dart';
import 'package:frontend/pages/attendance_page.dart';
import 'package:frontend/pages/member_attendance_details_page.dart';
import 'package:frontend/pages/member_detail_page.dart';
import 'package:frontend/pages/member_payment_details_page.dart';
import 'package:frontend/pages/payments_page.dart';
import 'package:frontend/models/instructor.dart';
import 'package:frontend/providers/attendance_provider.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/instructors_provider.dart';
import 'package:frontend/providers/member_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/utils/staff_access.dart';

final member = Member(
  id: 7,
  name: 'Ayşe',
  phone: '',
  email: '',
  memberTypeId: 1,
  memberTypeName: '',
  memberTypeColor: '',
  assignedSalonIds: const [5],
  remainingLessons: 2,
  totalDebt: 0,
);

Map<String, dynamic> memberJson() => {
  'id': 7,
  'name': 'Ayşe',
  'phone': '',
  'email': '',
  'memberTypeId': 1,
  'assignedSalonIds': [5],
  'remainingLessons': 2,
  'totalDebt': 0,
  'isActive': true,
  'assignedLessonPackages': <dynamic>[],
};

class Harness {
  final List<http.Request> requests = [];
  late final ProviderContainer container;

  int count(String pathSuffix, {String method = 'GET'}) => requests
      .where((r) => r.method == method && r.url.path.endsWith(pathSuffix))
      .length;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final path = request.url.path;
    if (path.endsWith('/settings/members/7')) {
      return http.Response(jsonEncode(memberJson()), 200);
    }
    if (path.endsWith('/settings/attendances')) {
      return http.Response(
        jsonEncode([
          {
            'id': 1,
            'memberId': 7,
            'salonId': 5,
            'date': '2026-03-05T12:00:00.000Z',
          },
        ]),
        200,
      );
    }
    if (path.contains('/settings/members') && !path.endsWith('/7')) {
      return http.Response(jsonEncode([memberJson()]), 200);
    }
    return http.Response('[]', 200);
  }

  Widget build(
    Widget home, {
    required String role,
    List<String> permissions = const [],
    List<int> salons = const [5],
    bool attendanceLoaded = false,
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
        memberProvider.overrideWith((ref) => _Members(ref)),
        instructorsProvider.overrideWith((ref) => _Instructors(ref)),
        if (attendanceLoaded)
          attendanceProvider.overrideWith((ref) => _Attendance(ref)),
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
        home: home,
      ),
    );
  }
}

class _Members extends MemberNotifier {
  _Members(super.ref) {
    state = MemberState(members: [member], status: MemberStatus.loaded);
  }
  int fetches = 0;
  @override
  Future<void> fetchMembers(String token) async {
    fetches++;
  }

  @override
  Future<void> fetchAllMembers(String token) async {}
}

class _Instructors extends InstructorsProvider {
  _Instructors(super.ref) : super(tokenReader: () async => 'tok') {
    state = InstructorsState(
      instructors: [
        Instructor(
          id: '42',
          username: 'Coach',
          password: '',
          assignedSalonIds: const [5],
          permissions: const [],
        ),
      ],
    );
  }
  @override
  Future<void> fetchInstructors() async {}
}

class _Attendance extends AttendanceNotifier {
  _Attendance(super.ref) {
    state = AsyncValue.data([
      Attendance(id: 1, memberId: 7, salonId: 5, date: DateTime(2026, 3, 5)),
    ]);
  }
  @override
  Future<void> fetchAttendance(String token) async {}
}

Future<void> run(WidgetTester tester, Harness h, Future<void> Function() body) {
  // Wide logical viewport: the admin "Member Access" row in MemberDetailPage
  // overflows at phone width with the test font (pre-existing layout).
  tester.view.physicalSize = const Size(1400, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(body, () => MockClient(h.handle));
}

Widget detailPage() => MemberDetailPage(
  member: member,
  salons: const [],
  equipment: const [],
  token: 'tok',
);

final attendanceCard = find.byKey(const ValueKey('attendanceHistoryCard'));
final paymentCard = find.byKey(const ValueKey('paymentHistoryCard'));

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });

  group('permission helpers', () {
    const admin = AuthState(role: 'admin');
    const bare = AuthState(role: 'instructor', assignedSalonIds: [5]);
    const scoped = AuthState(
      role: 'instructor',
      assignedSalonIds: [9],
      permissions: ['members', 'attendances', 'payments'],
    );

    test('record permissions follow page permissions or admin role', () {
      expect(canRecordAttendance(admin), isTrue);
      expect(canRecordPayment(admin), isTrue);
      expect(canRecordAttendance(bare), isFalse);
      expect(canRecordPayment(bare), isFalse);
      expect(canRecordAttendance(scoped), isTrue);
      expect(canRecordPayment(scoped), isTrue);
    });

    test('member detail requires members permission and a shared salon', () {
      expect(canOpenMemberDetail(admin, member), isTrue);
      expect(canOpenMemberDetail(bare, member), isFalse);
      // Has `members` but no shared salon (member in 5, instructor in 9).
      expect(canOpenMemberDetail(scoped, member), isFalse);
      expect(
        canOpenMemberDetail(
          const AuthState(
            role: 'instructor',
            assignedSalonIds: [5],
            permissions: ['members'],
          ),
          member,
        ),
        isTrue,
      );
    });
  });

  testWidgets('detail shows history cards for admin and opens attendance', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(h.build(detailPage(), role: 'admin'));
      await tester.pumpAndSettle();
      expect(attendanceCard, findsOneWidget);
      expect(paymentCard, findsOneWidget);
      // Existing info cards are preserved.
      expect(find.text('Kalan Ders'), findsOneWidget);
      expect(find.text('Toplam Borç'), findsOneWidget);
      final detailFetches = h.count('/settings/members/7');

      await tester.ensureVisible(attendanceCard);
      await tester.tap(attendanceCard);
      await tester.pumpAndSettle();
      expect(find.byType(MemberAttendanceDetailsPage), findsOneWidget);
      // History page loaded attendance itself (Attendance tab never opened).
      expect(h.count('/settings/attendances'), 1);
      expect(
        find.byKey(const ValueKey('addMemberAttendanceFab')),
        findsOneWidget,
      );

      // Back preserves the detail page and refreshes it.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(MemberDetailPage), findsOneWidget);
      expect(h.count('/settings/members/7'), detailFetches + 1);
    });
  });

  testWidgets('detail opens payment history and refreshes on return', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(h.build(detailPage(), role: 'admin'));
      await tester.pumpAndSettle();
      final detailFetches = h.count('/settings/members/7');
      await tester.ensureVisible(paymentCard);
      await tester.tap(paymentCard);
      await tester.pumpAndSettle();
      expect(find.byType(MemberPaymentDetailsPage), findsOneWidget);
      expect(h.count('/settings/payments'), 1);
      expect(find.byKey(const ValueKey('addMemberPaymentFab')), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(h.count('/settings/members/7'), detailFetches + 1);
    });
  });

  testWidgets('history cards are hidden without the matching permission', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(
          detailPage(),
          role: 'instructor',
          permissions: const ['members', 'attendances'],
        ),
      );
      await tester.pumpAndSettle();
      expect(attendanceCard, findsOneWidget);
      expect(paymentCard, findsNothing);
    });
  });

  testWidgets('attendance history FAB preselects the member', (tester) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(
          const MemberAttendanceDetailsPage(
            memberId: 7,
            memberName: 'Ayşe',
            token: 'tok',
          ),
          role: 'admin',
          attendanceLoaded: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('addMemberAttendanceFab')));
      await tester.pumpAndSettle();
      expect(find.byType(AddAttendanceRecordDialog), findsOneWidget);
      final dropdown = tester.widget<DropdownButtonFormField<int>>(
        find.byType(DropdownButtonFormField<int>).first,
      );
      expect(dropdown.initialValue, 7);
      expect(dropdown.onChanged, isNull, reason: 'member is locked');
    });
  });

  testWidgets('attendance history empty state still offers add action', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(
          const MemberAttendanceDetailsPage(
            memberId: 99,
            memberName: 'Nobody',
            token: 'tok',
          ),
          role: 'instructor',
          permissions: const ['attendances'],
          attendanceLoaded: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No attendance records found.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('addMemberAttendanceFab')),
        findsOneWidget,
      );
    });
  });

  testWidgets('payment history FAB opens the payment form for the member', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(
          const MemberPaymentDetailsPage(
            memberId: 7,
            memberName: 'Ayşe',
            token: 'tok',
          ),
          role: 'instructor',
          permissions: const ['payments'],
        ),
      );
      await tester.pumpAndSettle();
      // Empty state (no payments) still exposes the action.
      expect(find.text('No payments found.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('addMemberPaymentFab')));
      await tester.pumpAndSettle();
      final dialog = tester.widget<PaymentFormDialog>(
        find.byType(PaymentFormDialog),
      );
      expect(dialog.memberId, 7);
      expect(dialog.initialPayment, isNull);
    });
  });

  testWidgets('payment history hides add action without payments permission', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(
          const MemberPaymentDetailsPage(
            memberId: 7,
            memberName: 'Ayşe',
            token: 'tok',
          ),
          role: 'instructor',
          permissions: const ['members'],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('addMemberPaymentFab')), findsNothing);
    });
  });

  testWidgets('attendance record row opens member detail when permitted', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(
          const AttendancePage(
            token: 'tok',
            isAdmin: true,
            instructorSalonIds: [],
          ),
          role: 'admin',
          attendanceLoaded: true,
        ),
      );
      await tester.pumpAndSettle();
      // Switch to the records tab (second tab).
      await tester.tap(find.text('Yoklama Geçmişi').first);
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('attendanceRecord-1'));
      expect(row, findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byType(MemberDetailPage), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      // Back lands on the records tab, filter state intact.
      expect(find.byKey(const ValueKey('attendanceRecord-1')), findsOneWidget);
    });
  });

  testWidgets('attendance record row is inert for an out-of-salon instructor', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(
          const AttendancePage(
            token: 'tok',
            isAdmin: false,
            instructorSalonIds: [9],
          ),
          role: 'instructor',
          salons: const [9],
          permissions: const ['members', 'attendances'],
          attendanceLoaded: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yoklama Geçmişi').first);
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('attendanceRecord-1'));
      expect(row, findsOneWidget);
      expect(tester.widget<ListTile>(row).onTap, isNull);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byType(MemberDetailPage), findsNothing);
    });
  });

  group('Members-tab avatar opens member detail', () {
    testWidgets('finance: avatar navigates, row still opens payment history', (
      tester,
    ) async {
      final h = Harness();
      await run(tester, h, () async {
        await tester.pumpWidget(
          h.build(
            const PaymentsPage(
              token: 'tok',
              isAdmin: true,
              instructorSalonIds: [],
            ),
            role: 'admin',
          ),
        );
        await tester.pumpAndSettle();
        // Search filter that must survive the round trip.
        await tester.enterText(find.byType(TextField).first, 'Ay');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        final avatar = find.byKey(const ValueKey('memberAvatar-7'));
        expect(avatar, findsOneWidget);
        await tester.tap(avatar);
        await tester.pumpAndSettle();
        expect(find.byType(MemberDetailPage), findsOneWidget);
        expect(find.byType(MemberPaymentDetailsPage), findsNothing);

        final members = h.container.read(memberProvider.notifier) as _Members;
        final fetchesBefore = members.fetches;
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(PaymentsPage), findsOneWidget);
        expect(find.text('Ay'), findsOneWidget, reason: 'search preserved');
        expect(avatar, findsOneWidget, reason: 'members tab still selected');
        expect(
          members.fetches,
          fetchesBefore + 1,
          reason: 'members refreshed on return',
        );

        // The rest of the row keeps its original payment-history navigation.
        await tester.tap(find.text('Ayşe'));
        await tester.pumpAndSettle();
        expect(find.byType(MemberPaymentDetailsPage), findsOneWidget);
      });
    });

    testWidgets('attendance: avatar navigates and refreshes on return', (
      tester,
    ) async {
      final h = Harness();
      await run(tester, h, () async {
        await tester.pumpWidget(
          h.build(
            const AttendancePage(
              token: 'tok',
              isAdmin: true,
              instructorSalonIds: [],
            ),
            role: 'admin',
            attendanceLoaded: true,
          ),
        );
        await tester.pumpAndSettle();
        final avatar = find.byKey(const ValueKey('memberAvatar-7'));
        expect(avatar, findsOneWidget);
        // Attendance action button is still present next to the avatar.
        expect(find.text('Yoklama Al'), findsOneWidget);

        final members = h.container.read(memberProvider.notifier) as _Members;
        final fetchesBefore = members.fetches;
        await tester.tap(avatar);
        await tester.pumpAndSettle();
        expect(find.byType(MemberDetailPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(avatar, findsOneWidget);
        expect(find.text('Yoklama Al'), findsOneWidget);
        expect(members.fetches, fetchesBefore + 1);
      });
    });

    testWidgets('avatar is inert for an instructor without member access', (
      tester,
    ) async {
      final h = Harness();
      await run(tester, h, () async {
        await tester.pumpWidget(
          h.build(
            const PaymentsPage(
              token: 'tok',
              isAdmin: false,
              instructorSalonIds: [9],
            ),
            role: 'instructor',
            salons: const [9],
            permissions: const ['payments'],
          ),
        );
        await tester.pumpAndSettle();
        final avatar = find.byKey(const ValueKey('memberAvatar-7'));
        expect(avatar, findsOneWidget);
        expect(tester.widget<GestureDetector>(avatar).onTap, isNull);
        await tester.tap(avatar);
        await tester.pumpAndSettle();
        expect(find.byType(MemberDetailPage), findsNothing);
      });
    });
  });
}
