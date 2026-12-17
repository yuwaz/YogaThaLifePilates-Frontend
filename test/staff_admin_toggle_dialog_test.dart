// Widget regression tests for the staff create/edit dialog:
// - the "Yönetici (Admin)" toggle is owner-only;
// - enabling it hides granular permissions and relaxes instructor-only
//   validation while keeping fees and salon selection;
// - saving sends the real role (owner) or preserves it (non-owner).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/models/instructor.dart';
import 'package:frontend/models/salon.dart';
import 'package:frontend/pages/settings_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/instructors_provider.dart';
import 'package:frontend/utils/staff_access.dart';

class RecordingInstructors extends InstructorsProvider {
  RecordingInstructors(super.ref) : super(tokenReader: () async => null);

  Instructor? updated;
  bool? updatedIncludeRole;
  Instructor? added;

  @override
  Future<void> fetchInstructors() async {}

  @override
  Future<void> updateInstructor(
    Instructor instructor, {
    bool includeRole = false,
  }) async {
    updated = instructor;
    updatedIncludeRole = includeRole;
  }

  @override
  Future<void> addInstructor(Instructor instructor) async {
    added = instructor;
  }
}

String fakeJwt(int id) {
  String seg(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'id': id})}.sig';
}

final roster = [
  Instructor(
    id: '1',
    username: 'owner',
    password: '',
    assignedSalonIds: const [],
    permissions: const [],
    role: 'admin',
    // Authoritative backend flag; ownership is never inferred.
    isStudioOwner: true,
  ),
  Instructor(
    id: '2',
    username: 'staff-admin',
    password: '',
    assignedSalonIds: const [1],
    permissions: const [],
    role: 'admin',
  ),
  Instructor(
    id: '3',
    username: 'coach',
    password: '',
    assignedSalonIds: const [1],
    permissions: const ['members'],
    role: 'instructor',
  ),
];

final salons = [Salon(id: 1, name: 'Main', type: 'group')];

late RecordingInstructors recorder;

Widget harness({
  required int actorId,
  Instructor? target,
  List<Instructor>? staff,
}) {
  final auth = AuthState(token: fakeJwt(actorId), role: 'admin');
  final access = StaffAccess.resolve(auth, staff ?? roster);
  return ProviderScope(
    overrides: [
      instructorsProvider.overrideWith(
        (ref) => recorder = RecordingInstructors(ref),
      ),
      authProvider.overrideWith(
        (ref) => AuthNotifier()
          ..setAuth(
            token: auth.token!,
            role: 'admin',
            assignedSalonIds: const [],
            permissions: const [],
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
      home: Scaffold(
        body: Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => showStaffMemberDialog(
              context,
              ref,
              salons,
              instructor: target,
              access: access,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
}

Future<void> openDialog(WidgetTester tester) async {
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

final toggle = find.byKey(const ValueKey('staffAdminToggle'));

void main() {
  testWidgets('owner sees the admin toggle; switching hides permissions', (
    tester,
  ) async {
    await tester.pumpWidget(harness(actorId: 1, target: roster[2]));
    await openDialog(tester);

    expect(toggle, findsOneWidget);
    expect(find.text('Yetkiler'), findsOneWidget);
    expect(find.text('Üyeler'), findsOneWidget);
    // Fees and salons stay available regardless of role.
    expect(find.text('Grup Seans Ücreti'), findsOneWidget);
    expect(find.text('Atanan Salonlar'), findsOneWidget);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(find.text('Yetkiler'), findsNothing);
    expect(find.text('Üyeler'), findsNothing);
    expect(find.text('Grup Seans Ücreti'), findsOneWidget);
    expect(find.text('Atanan Salonlar'), findsOneWidget);
  });

  testWidgets('owner save promotes instructor to admin with role included', (
    tester,
  ) async {
    await tester.pumpWidget(harness(actorId: 1, target: roster[2]));
    await openDialog(tester);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kaydet'));
    await tester.pumpAndSettle();

    expect(recorder.updated?.role, 'admin');
    expect(recorder.updatedIncludeRole, isTrue);
    expect(recorder.updated?.assignedSalonIds, [1]);
    expect(find.text('Kaydet'), findsNothing); // dialog closed on success
  });

  testWidgets('owner editing a staff admin sees the toggle pre-enabled', (
    tester,
  ) async {
    await tester.pumpWidget(harness(actorId: 1, target: roster[1]));
    await openDialog(tester);
    final tile = tester.widget<SwitchListTile>(toggle);
    expect(tile.value, isTrue);
    expect(find.text('Yetkiler'), findsNothing);

    // Admins need neither a salon nor granular permissions to be saved.
    await tester.tap(find.text('Kaydet'));
    await tester.pumpAndSettle();
    expect(recorder.updated?.role, 'admin');
    expect(recorder.updated?.permissions, isEmpty);
  });

  testWidgets('staff admin never sees the toggle and preserves the role', (
    tester,
  ) async {
    await tester.pumpWidget(harness(actorId: 2, target: roster[1]));
    await openDialog(tester);
    expect(toggle, findsNothing);
    // Role-less edit path: permissions UI shows for non-admin targets only,
    // but the stored admin role is preserved and never sent.
    await tester.enterText(find.byType(TextFormField).first, 'renamed');
    await tester.tap(find.text('Kaydet'));
    await tester.pumpAndSettle();

    expect(recorder.updated?.username, 'renamed');
    expect(recorder.updated?.role, 'admin');
    expect(recorder.updatedIncludeRole, isFalse);
  });

  testWidgets('admin without the backend owner flag gets no toggle', (
    tester,
  ) async {
    // Same actor as the owner case, but the staff list omits isStudioOwner:
    // the lowest-id admin must not be promoted to owner by inference.
    final unflagged = [
      Instructor(
        id: '1',
        username: 'owner',
        password: '',
        assignedSalonIds: const [],
        permissions: const [],
        role: 'admin',
      ),
      roster[1],
      roster[2],
    ];
    await tester.pumpWidget(
      harness(actorId: 1, target: roster[2], staff: unflagged),
    );
    await openDialog(tester);
    expect(toggle, findsNothing);
    expect(find.text('Yetkiler'), findsOneWidget);
  });

  testWidgets('staff admin creating a user always creates an instructor', (
    tester,
  ) async {
    await tester.pumpWidget(harness(actorId: 2));
    await openDialog(tester);
    expect(toggle, findsNothing);

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'newcoach');
    await tester.enterText(fields.at(1), 'secret1');
    await tester.ensureVisible(find.text('Main (group)'));
    await tester.tap(find.text('Main (group)'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Üyeler'));
    await tester.tap(find.text('Üyeler'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ekle'));
    await tester.pumpAndSettle();

    expect(recorder.added?.role, 'instructor');
    expect(recorder.added?.permissions, ['members']);
  });
}
