import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/models/attendance.dart';
import 'package:frontend/models/instructor.dart';
import 'package:frontend/models/member.dart';
import 'package:frontend/models/member_self_models.dart';
import 'package:frontend/pages/attendance_page.dart';
import 'package:frontend/pages/member/member_secondary_pages.dart';
import 'package:frontend/pages/member_attendance_details_page.dart';
import 'package:frontend/providers/attendance_provider.dart';
import 'package:frontend/providers/instructors_provider.dart';
import 'package:frontend/providers/member_provider.dart';
import 'package:frontend/providers/member_self_provider.dart';
import 'package:frontend/providers/member_types_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/theme/app_design_tokens.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _member = Member(
  id: 1,
  name: 'Test Member',
  phone: '',
  email: '',
  memberTypeId: 1,
  memberTypeName: '',
  memberTypeColor: '',
  assignedSalonIds: [8, 5],
  remainingLessons: 2,
  totalDebt: 0,
);

Attendance _record({int id = 1, String kind = 'no_show'}) => Attendance(
  id: id,
  memberId: 1,
  salonId: 5,
  date: DateTime(2026, 3, 5, 12),
  kind: kind,
  noShowLocalDate: kind == 'no_show' ? '2026-03-05' : null,
);

class _AttendanceNotifier extends AttendanceNotifier {
  _AttendanceNotifier(super.ref, List<Attendance> records) {
    state = AsyncValue.data(records);
  }

  Attendance? submitted;
  String? addError;
  String? deleteError;
  final deletedIds = <int>[];

  @override
  Future<void> fetchAttendance(String token) async {}

  @override
  Future<String?> addAttendance(Attendance attendance, String token) async {
    submitted = attendance;
    return addError;
  }

  @override
  Future<String?> deleteAttendance(int attendanceId, String token) async {
    deletedIds.add(attendanceId);
    if (deleteError == null) {
      state = AsyncValue.data(
        state.value!.where((item) => item.id != attendanceId).toList(),
      );
    }
    return deleteError;
  }
}

class _MemberNotifier extends MemberNotifier {
  _MemberNotifier(super.ref) {
    state = MemberState(members: [_member], status: MemberStatus.loaded);
  }

  int refreshes = 0;
  @override
  Future<void> fetchMembers(String token) async {
    refreshes++;
  }
}

class _InstructorsNotifier extends InstructorsProvider {
  _InstructorsNotifier(super.ref, {bool available = false}) {
    state = available
        ? InstructorsState(
            instructors: [
              Instructor(
                id: '42',
                username: 'Coach',
                password: '',
                assignedSalonIds: [5],
                permissions: [],
              ),
            ],
          )
        : InstructorsState(instructors: [], error: 'unavailable');
  }

  @override
  Future<void> fetchInstructors() async {}
}

class _MemberSelfNotifier extends MemberSelfNotifier {
  _MemberSelfNotifier(super.ref) {
    state = MemberSelfState(
      attendances: MemberResource(
        data: [
          MemberAttendance.fromJson({
            'id': 1,
            'date': '2026-03-05T12:00:00Z',
            'kind': 'no_show',
            'salon': {'name': 'Studio'},
          }),
          MemberAttendance.fromJson({
            'id': 2,
            'date': '2026-03-04T12:00:00Z',
            'salon': {'name': 'Studio'},
          }),
        ],
      ),
    );
  }

  @override
  Future<void> loadAttendances({bool allowRecovery = true}) async {}
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });

  test(
    'posts no-show without instructor and preserves completed payload',
    () async {
      final requests = <Map<String, dynamic>>[];
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await http.runWithClient(
        () async {
          final notifier = container.read(attendanceProvider.notifier);
          expect(
            await notifier.addAttendance(
              Attendance(
                id: 0,
                memberId: 1,
                salonId: 5,
                date: DateTime(2026, 3, 5),
                kind: 'no_show',
                instructorId: 42,
              ),
              'token',
            ),
            isNull,
          );
          expect(
            await notifier.addAttendance(
              Attendance(
                id: 0,
                memberId: 1,
                salonId: 5,
                date: DateTime(2026, 3, 6),
                instructorId: 42,
              ),
              'token',
            ),
            isNull,
          );
        },
        () => MockClient((request) async {
          if (request.method == 'POST') {
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            return http.Response('{}', 201);
          }
          return http.Response('[]', 200);
        }),
      );
      expect(requests, [
        {'memberId': 1, 'salonId': 5, 'date': '2026-03-05', 'kind': 'no_show'},
        {'memberId': 1, 'salonId': 5, 'date': '2026-03-06', 'instructorId': 42},
      ]);
    },
  );

  test('preserves JSON error and HTTP status for create and delete', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await http.runWithClient(
      () async {
        final notifier = container.read(attendanceProvider.notifier);
        expect(
          await notifier.addAttendance(_record(), 'token'),
          'No-show already recorded for this member and date (status code: 409)',
        );
        expect(
          await notifier.deleteAttendance(1, 'token'),
          'Attendance not found (status code: 404)',
        );
      },
      () => MockClient((request) async {
        if (request.method == 'POST') {
          return http.Response(
            jsonEncode({
              'error': 'No-show already recorded for this member and date',
            }),
            409,
          );
        }
        return http.Response(
          jsonEncode({'error': 'Attendance not found'}),
          404,
        );
      }),
    );
  });

  test(
    'successful delete sends the record id and refreshes attendance',
    () async {
      final requests = <String>[];
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await http.runWithClient(
        () async {
          expect(
            await container
                .read(attendanceProvider.notifier)
                .deleteAttendance(17, 'token'),
            isNull,
          );
        },
        () => MockClient((request) async {
          requests.add('${request.method} ${request.url.path}');
          return request.method == 'DELETE'
              ? http.Response('', 204)
              : http.Response('[]', 200);
        }),
      );
      expect(requests, [
        'DELETE /settings/attendances/17',
        'GET /settings/attendances',
      ]);
    },
  );

  late _AttendanceNotifier attendance;
  late _MemberNotifier members;

  Widget harness(
    Widget child, {
    Locale locale = const Locale('en'),
    List<Attendance>? records,
    bool instructorsAvailable = false,
  }) {
    return ProviderScope(
      overrides: [
        attendanceProvider.overrideWith(
          (ref) =>
              attendance = _AttendanceNotifier(ref, records ?? [_record()]),
        ),
        memberProvider.overrideWith((ref) => members = _MemberNotifier(ref)),
        instructorsProvider.overrideWith(
          (ref) => _InstructorsNotifier(ref, available: instructorsAvailable),
        ),
        memberTypesProvider.overrideWith((ref) => MemberTypesProvider(ref)),
        memberSelfProvider.overrideWith((ref) => _MemberSelfNotifier(ref)),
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
        locale: locale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en'), Locale('tr')],
        home: child,
      ),
    );
  }

  testWidgets('no-show bypasses instructor errors and handles API failures', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        const AttendancePage(
          token: 'token',
          isAdmin: false,
          instructorSalonIds: [5],
        ),
        locale: const Locale('tr'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yoklama Al'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      false,
    );
    expect(find.text('Eğitmenler yüklenemedi.'), findsOneWidget);
    expect(
      tester.widget<ElevatedButton>(find.byType(ElevatedButton).last).onPressed,
      isNull,
    );

    await tester.tap(find.text('Derse Katılmadı'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.calendar_today), findsOneWidget);
    expect(find.byIcon(Icons.access_time), findsNothing);
    expect(
      find.text('Paketinden bir ders düşülür; eğitmen ücreti oluşturulmaz.'),
      findsOneWidget,
    );

    for (final entry in {
      'duplicate (status code: 409)':
          'Bu üye için seçilen tarihte zaten katılmama kaydı var.',
      'No remaining lessons (status code: 400)':
          'Üyenin kalan paket dersi bulunmuyor.',
      'No-shows require a package membership (status code: 400)':
          'Katılmama kaydı için ders paketi gerekir; kartlı üyelikler uygun değildir.',
      'not found (status code: 404)':
          'Yoklama kaydedilemedi. Kayıt bulunamadı. Sayfayı yenileyip tekrar deneyin.',
    }.entries) {
      attendance.addError = entry.key;
      await tester.tap(find.byType(ElevatedButton).last);
      await tester.pumpAndSettle();
      expect(find.text(entry.value), findsOneWidget);
      expect(attendance.submitted!.kind, 'no_show');
      expect(attendance.submitted!.instructorId, isNull);
      expect(attendance.submitted!.salonId, 5);
    }
    attendance.addError = null;
    await tester.tap(find.byType(ElevatedButton).last);
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(members.refreshes, greaterThan(0));
  });

  testWidgets(
    'app bar form supports no-show with a selected member on mobile',
    (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        harness(
          const AttendancePage(
            token: 'token',
            isAdmin: true,
            instructorSalonIds: [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test Member').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('No-show'));
      await tester.pumpAndSettle();
      expect(
        find.text('One package lesson is deducted without instructor payout.'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Add'));
      await tester.pumpAndSettle();
      expect(attendance.submitted!.memberId, 1);
      expect(attendance.submitted!.salonId, 8);
      expect(attendance.submitted!.kind, 'no_show');
    },
  );

  testWidgets('completed attendance still requires and submits an instructor', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        const AttendancePage(
          token: 'token',
          isAdmin: true,
          instructorSalonIds: [],
        ),
        instructorsAvailable: true,
        records: [],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yoklama Al'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      false,
    );
    expect(
      tester.widget<ElevatedButton>(find.byType(ElevatedButton).last).onPressed,
      isNull,
    );
    await tester.tap(find.text('Select an instructor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Coach').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ElevatedButton, 'Add'));
    await tester.pumpAndSettle();
    expect(attendance.submitted!.kind, 'completed');
    expect(attendance.submitted!.instructorId, 42);
  });

  testWidgets('staff history tab distinguishes no-show from completed', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        const AttendancePage(
          token: 'token',
          isAdmin: true,
          instructorSalonIds: [],
        ),
        records: [
          _record(),
          _record(id: 2, kind: 'completed'),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yoklama Geçmişi'));
    await tester.pumpAndSettle();
    expect(find.text('No-show'), findsOneWidget);
    expect(find.text('Saat: 12:00'), findsOneWidget);
  });

  testWidgets('completed attendance remains editable', (tester) async {
    await tester.pumpWidget(
      harness(
        const MemberAttendanceDetailsPage(
          memberId: 1,
          memberName: 'Test',
          token: 'token',
        ),
        records: [_record(kind: 'completed')],
      ),
    );
    await tester.pumpAndSettle();
    final edit = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, AppIcons.edit),
    );
    expect(edit.onPressed, isNotNull);
    expect(find.text('No-show'), findsNothing);
  });

  testWidgets('staff history disables no-show editing and requests deletion', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        const MemberAttendanceDetailsPage(
          memberId: 1,
          memberName: 'Test',
          token: 'token',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No-show'), findsOneWidget);
    final edit = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, AppIcons.edit),
    );
    expect(edit.onPressed, isNull);
    await tester.tap(find.byIcon(AppIcons.delete));
    await tester.pumpAndSettle();
    expect(
      find.text('Delete this no-show and restore one package lesson?'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(attendance.deletedIds, [1]);
    expect(members.refreshes, 1);
    expect(find.text('No-show'), findsNothing);
  });

  testWidgets('delete JSON 404 is shown and does not report success', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        const MemberAttendanceDetailsPage(
          memberId: 1,
          memberName: 'Test',
          token: 'token',
        ),
      ),
    );
    await tester.pumpAndSettle();
    members =
        ProviderScope.containerOf(
              tester.element(find.byType(MemberAttendanceDetailsPage)),
            ).read(memberProvider.notifier)
            as _MemberNotifier;
    attendance.deleteError = 'Attendance not found (status code: 404)';
    await tester.tap(find.byIcon(AppIcons.delete));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ElevatedButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Attendance could not be deleted. The record was not found. Refresh and try again.',
      ),
      findsOneWidget,
    );
    expect(find.text('No-show'), findsOneWidget);
    expect(members.refreshes, 0);
  });

  testWidgets('no-show delete confirmation is localized in Turkish', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        const MemberAttendanceDetailsPage(
          memberId: 1,
          memberName: 'Test',
          token: 'token',
        ),
        locale: const Locale('tr'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.delete));
    await tester.pumpAndSettle();
    expect(find.text('Katılmama Kaydını Sil'), findsOneWidget);
    expect(
      find.text('Katılmama kaydı silinsin ve bir paket dersi iade edilsin mi?'),
      findsOneWidget,
    );
    expect(find.widgetWithText(ElevatedButton, 'Sil'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'İptal'), findsOneWidget);
  });

  testWidgets('member history labels only the no-show', (tester) async {
    await tester.pumpWidget(harness(const MemberAttendancesPage()));
    await tester.pumpAndSettle();
    expect(find.text('No-show - Studio'), findsOneWidget);
    expect(find.text('Studio'), findsOneWidget);
  });
}
