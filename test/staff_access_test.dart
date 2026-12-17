import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/instructor.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/utils/staff_access.dart';

String fakeJwt(Map<String, dynamic> claims) {
  String seg(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg(claims)}.sig';
}

Instructor staff(int id, String role, {bool? isOwner}) => Instructor(
  id: '$id',
  username: 'user$id',
  password: '',
  assignedSalonIds: const [],
  permissions: const [],
  role: role,
  isStudioOwner: isOwner,
);

void main() {
  group('readStaffUserIdFromToken', () {
    test('reads the id claim and rejects malformed tokens', () {
      expect(readStaffUserIdFromToken(fakeJwt({'id': 7, 'studioId': 1})), 7);
      expect(readStaffUserIdFromToken(fakeJwt({'id': '12'})), 12);
      expect(readStaffUserIdFromToken(fakeJwt({'studioId': 1})), isNull);
      expect(readStaffUserIdFromToken('not-a-jwt'), isNull);
      expect(readStaffUserIdFromToken(null), isNull);
    });
  });

  group('resolveStudioOwnerUserId', () {
    test('returns the explicitly flagged owner only', () {
      final owner = resolveStudioOwnerUserId([
        staff(9, 'instructor'),
        staff(3, 'admin'),
        staff(5, 'admin', isOwner: true),
      ]);
      expect(owner, 5);
    });

    test('never infers an owner from the admin role alone', () {
      expect(
        resolveStudioOwnerUserId([staff(3, 'admin'), staff(5, 'admin')]),
        isNull,
      );
      expect(
        resolveStudioOwnerUserId([staff(3, 'admin', isOwner: false)]),
        isNull,
      );
      expect(resolveStudioOwnerUserId(const []), isNull);
    });
  });

  group('Instructor.fromJson isStudioOwner', () {
    Instructor parse(Map<String, dynamic> extra) => Instructor.fromJson({
      'id': 1,
      'username': 'u',
      'role': 'admin',
      ...extra,
    });

    test('absent → null, explicit true/false → bool, junk → false', () {
      expect(parse({}).isStudioOwner, isNull);
      expect(parse({'isStudioOwner': true}).isStudioOwner, isTrue);
      expect(parse({'isStudioOwner': 'true'}).isStudioOwner, isTrue);
      expect(parse({'isStudioOwner': false}).isStudioOwner, isFalse);
      expect(parse({'isStudioOwner': 1}).isStudioOwner, isFalse);
      // Legacy/unknown aliases are ignored.
      expect(parse({'isOwner': true}).isStudioOwner, isNull);
    });
  });

  group('parseStudioOwnerFlag', () {
    test('only an explicit true grants ownership', () {
      expect(parseStudioOwnerFlag(true), isTrue);
      expect(parseStudioOwnerFlag('true'), isTrue);
      expect(parseStudioOwnerFlag(false), isFalse);
      expect(parseStudioOwnerFlag(null), isFalse);
      expect(parseStudioOwnerFlag('yes'), isFalse);
      expect(parseStudioOwnerFlag(1), isFalse);
    });
  });

  group('StaffAccess', () {
    final roster = [
      staff(3, 'admin', isOwner: true), // owner (flagged by backend)
      staff(5, 'admin'), // staff admin
      staff(9, 'instructor'),
    ];
    AuthState authFor(int id, String role, {bool isStudioOwner = false}) =>
        AuthState(
          token: fakeJwt({'id': id}),
          role: role,
          isStudioOwner: isStudioOwner,
        );

    test('owner may toggle admin role and manage every non-owner account', () {
      final access = StaffAccess.resolve(authFor(3, 'admin'), roster);
      expect(access.isOwner, isTrue);
      expect(access.canToggleAdminRole, isTrue);
      expect(access.canManagePaymentRecords, isTrue);
      expect(access.canEditStaff(roster[1]), isTrue);
      expect(access.canDeleteStaff(roster[1]), isTrue);
      expect(access.canEditStaff(roster[2]), isTrue);
      expect(access.canDeleteStaff(roster[2]), isTrue);
      // The owner account itself is fee-only and never deletable.
      expect(access.canEditStaff(roster[0]), isFalse);
      expect(access.canDeleteStaff(roster[0]), isFalse);
      expect(access.canEditOwnerFees(roster[0]), isTrue);
    });

    test('staff admin keeps operational access but no role/owner powers', () {
      final access = StaffAccess.resolve(authFor(5, 'admin'), roster);
      expect(access.isAdmin, isTrue);
      expect(access.isOwner, isFalse);
      expect(access.canToggleAdminRole, isFalse);
      expect(access.canManagePaymentRecords, isTrue);
      expect(access.canEditStaff(roster[2]), isTrue);
      expect(access.canDeleteStaff(roster[2]), isTrue);
      // Other admin accounts: editable, but deletion is owner-only.
      expect(access.canEditStaff(roster[1]), isTrue);
      expect(access.canDeleteStaff(roster[1]), isFalse);
      // Owner account is fully protected.
      expect(access.canEditStaff(roster[0]), isFalse);
      expect(access.canResetStaffPassword(roster[0]), isFalse);
      expect(access.canDeleteStaff(roster[0]), isFalse);
      expect(access.canEditOwnerFees(roster[0]), isFalse);
    });

    test('instructor with settings permission cannot touch admin accounts', () {
      final access = StaffAccess.resolve(
        AuthState(
          token: fakeJwt({'id': 9}),
          role: 'instructor',
          permissions: const ['settings', 'payments'],
        ),
        roster,
      );
      expect(access.canToggleAdminRole, isFalse);
      expect(access.canManagePaymentRecords, isFalse);
      expect(access.canEditStaff(roster[1]), isFalse);
      expect(access.canDeleteStaff(roster[1]), isFalse);
      expect(access.canEditStaff(roster[0]), isFalse);
      expect(access.canEditStaff(roster[2]), isTrue);
    });

    test(
      'admin without a resolvable id or owner is never treated as owner',
      () {
        expect(
          StaffAccess.resolve(const AuthState(role: 'admin'), roster).isOwner,
          isFalse,
        );
        expect(
          StaffAccess.resolve(authFor(3, 'admin'), const []).isOwner,
          isFalse,
        );
      },
    );

    test('unflagged admins are never owners even as the only/lowest admin', () {
      final unflagged = [staff(1, 'admin'), staff(2, 'admin')];
      final access = StaffAccess.resolve(authFor(1, 'admin'), unflagged);
      expect(access.isOwner, isFalse);
      expect(access.canToggleAdminRole, isFalse);
      expect(access.isOwnerAccount(unflagged[0]), isFalse);
      // Explicit false on the session profile does not help either.
      expect(
        StaffAccess.resolve(
          authFor(1, 'admin', isStudioOwner: false),
          unflagged,
        ).isOwner,
        isFalse,
      );
    });

    test('session isStudioOwner from /auth/me grants owner controls', () {
      final unflagged = [staff(1, 'admin'), staff(2, 'admin')];
      final access = StaffAccess.resolve(
        authFor(1, 'admin', isStudioOwner: true),
        unflagged,
      );
      expect(access.isOwner, isTrue);
      expect(access.canToggleAdminRole, isTrue);
      // Own row is treated as the protected owner account.
      expect(access.isOwnerAccount(unflagged[0]), isTrue);
      expect(access.canEditOwnerFees(unflagged[0]), isTrue);
      expect(access.canDeleteStaff(unflagged[1]), isTrue);
      // The flag never overrides the role requirement.
      expect(
        StaffAccess.resolve(
          authFor(1, 'instructor', isStudioOwner: true),
          unflagged,
        ).isOwner,
        isFalse,
      );
    });
  });

  group('buildStaffUserPayload', () {
    final admin = staff(5, 'admin').copyWith(password: 'secret1');

    test('create always sends password and the chosen role', () {
      final body = buildStaffUserPayload(
        admin,
        isCreate: true,
        includeRole: false,
      );
      expect(body['role'], 'admin');
      expect(body['password'], 'secret1');
    });

    test('edit omits role unless the owner is acting', () {
      final preserved = buildStaffUserPayload(
        admin,
        isCreate: false,
        includeRole: false,
      );
      expect(preserved.containsKey('role'), isFalse);
      expect(preserved.containsKey('password'), isFalse);

      final changed = buildStaffUserPayload(
        admin.copyWith(role: 'instructor'),
        isCreate: false,
        includeRole: true,
      );
      expect(changed['role'], 'instructor');
    });
  });

  group('AuthNotifier.applyRefreshedProfile', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    test('updates role and permissions for an active session', () async {
      final notifier = AuthNotifier()
        ..setAuth(
          token: fakeJwt({'id': 5}),
          role: 'admin',
          assignedSalonIds: const [1],
          permissions: const [],
        );
      await notifier.applyRefreshedProfile(
        role: 'instructor',
        assignedSalonIds: const [1, 2],
        permissions: const ['members'],
        isStudioOwner: false,
      );
      expect(notifier.state.role, 'instructor');
      expect(notifier.state.assignedSalonIds, [1, 2]);
      expect(notifier.state.permissions, ['members']);
      expect(notifier.state.token, isNotEmpty);
    });

    test('tracks the authoritative isStudioOwner flag on refresh', () async {
      final notifier = AuthNotifier()
        ..setAuth(
          token: 't',
          role: 'admin',
          assignedSalonIds: const [],
          permissions: const [],
        );
      expect(notifier.state.isStudioOwner, isFalse);

      // Only the owner flag changed: must still be applied.
      await notifier.applyRefreshedProfile(
        role: 'admin',
        assignedSalonIds: const [],
        permissions: const [],
        isStudioOwner: true,
      );
      expect(notifier.state.isStudioOwner, isTrue);

      // A later profile without the flag (parsed as false) revokes it.
      await notifier.applyRefreshedProfile(
        role: 'admin',
        assignedSalonIds: const [],
        permissions: const [],
        isStudioOwner: false,
      );
      expect(notifier.state.isStudioOwner, isFalse);
      expect(notifier.state.role, 'admin');
    });

    test('ignores refreshes without a session or with an empty role', () async {
      final signedOut = AuthNotifier();
      await signedOut.applyRefreshedProfile(
        role: 'admin',
        assignedSalonIds: const [],
        permissions: const [],
        isStudioOwner: true,
      );
      expect(signedOut.state.role, isNull);
      expect(signedOut.state.isStudioOwner, isFalse);

      final signedIn = AuthNotifier()
        ..setAuth(
          token: 't',
          role: 'admin',
          assignedSalonIds: const [],
          permissions: const [],
        );
      await signedIn.applyRefreshedProfile(
        role: '  ',
        assignedSalonIds: const [],
        permissions: const ['x'],
        isStudioOwner: true,
      );
      expect(signedIn.state.role, 'admin');
      expect(signedIn.state.permissions, isEmpty);
      expect(signedIn.state.isStudioOwner, isFalse);
    });
  });
}
