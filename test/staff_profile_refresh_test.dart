// Session restoration / login refresh against the `/auth/me` contract:
// role, permissions, salons and the authoritative `isStudioOwner` flag are
// applied to the in-memory session; ownership fails closed; offline and
// auth failures leave the restored session untouched.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/providers/auth_provider.dart';

/// Mirrors the backend `/auth/me` body (validateStaffAuthorization.js):
/// assignedSalonIds, id, isStudioOwner, permissions, role, studioId, username.
Map<String, dynamic> meBody({
  String role = 'admin',
  List<String> permissions = const [],
  List<int> salons = const [],
  bool? isStudioOwner = false,
}) => {
  'id': 7,
  'username': 'owner',
  'role': role,
  'assignedSalonIds': salons,
  'permissions': permissions,
  'studioId': 1,
  'isStudioOwner': ?isStudioOwner,
};

AuthNotifier restoredSession({
  String role = 'admin',
  List<String> permissions = const [],
}) => AuthNotifier()
  ..setAuth(
    token: 'stored-token',
    role: role,
    assignedSalonIds: const [1],
    permissions: permissions,
  );

Future<StaffProfileRefreshResult> refreshWith(
  AuthNotifier auth,
  Future<http.Response> Function(http.Request request) handler, {
  void Function(http.Request request)? onRequest,
}) {
  return http.runWithClient(
    () => auth.refreshProfileFromServer(timeout: const Duration(seconds: 2)),
    () => MockClient((request) {
      onRequest?.call(request);
      return handler(request);
    }),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AuthNotifier.refreshProfileFromServer', () {
    test('restored session gains ownership and fresh permissions', () async {
      final auth = restoredSession();
      expect(auth.state.isStudioOwner, isFalse);
      http.Request? seen;

      final result = await refreshWith(
        auth,
        (_) async => http.Response(
          jsonEncode(
            meBody(
              permissions: ['members', 'payments'],
              salons: [1, 2],
              isStudioOwner: true,
            ),
          ),
          200,
        ),
        onRequest: (r) => seen = r,
      );

      expect(result, StaffProfileRefreshResult.applied);
      expect(seen!.method, 'GET');
      expect(seen!.url.path, '/auth/me');
      expect(seen!.headers['Authorization'], 'Bearer stored-token');
      expect(auth.state.isStudioOwner, isTrue);
      expect(auth.state.role, 'admin');
      expect(auth.state.permissions, ['members', 'payments']);
      expect(auth.state.assignedSalonIds, [1, 2]);
      expect(auth.state.token, 'stored-token');
    });

    test('role change: stored admin is demoted to instructor', () async {
      final auth = restoredSession();
      final result = await refreshWith(
        auth,
        (_) async => http.Response(
          jsonEncode(meBody(role: 'instructor', permissions: ['members'])),
          200,
        ),
      );
      expect(result, StaffProfileRefreshResult.applied);
      expect(auth.state.role, 'instructor');
      expect(auth.state.permissions, ['members']);
      expect(auth.state.isStudioOwner, isFalse);
    });

    test('role change: stored instructor is promoted to admin', () async {
      final auth = restoredSession(
        role: 'instructor',
        permissions: const ['members'],
      );
      await refreshWith(
        auth,
        (_) async => http.Response(jsonEncode(meBody(role: 'admin')), 200),
      );
      expect(auth.state.role, 'admin');
      // Staff admin, not owner: backend said isStudioOwner=false.
      expect(auth.state.isStudioOwner, isFalse);
    });

    test('fails closed when isStudioOwner is missing or not true', () async {
      final auth = restoredSession();
      await refreshWith(
        auth,
        (_) async =>
            http.Response(jsonEncode(meBody(isStudioOwner: true)), 200),
      );
      expect(auth.state.isStudioOwner, isTrue);

      // A later profile without the field revokes ownership.
      await refreshWith(
        auth,
        (_) async =>
            http.Response(jsonEncode(meBody(isStudioOwner: null)), 200),
      );
      expect(auth.state.isStudioOwner, isFalse);

      // Non-boolean junk never grants it.
      final body = meBody()..['isStudioOwner'] = 'yes';
      await refreshWith(
        auth,
        (_) async => http.Response(jsonEncode(body), 200),
      );
      expect(auth.state.isStudioOwner, isFalse);
    });

    test('offline keeps the restored session intact', () async {
      final auth = restoredSession(permissions: const ['settings']);
      final before = auth.state;
      final result = await refreshWith(
        auth,
        (_) async => throw http.ClientException('Connection refused'),
      );
      expect(result, StaffProfileRefreshResult.unavailable);
      expect(auth.state.token, before.token);
      expect(auth.state.role, before.role);
      expect(auth.state.permissions, before.permissions);
      expect(auth.state.isStudioOwner, isFalse);
    });

    test('server errors and malformed bodies are non-destructive', () async {
      final auth = restoredSession();
      expect(
        await refreshWith(auth, (_) async => http.Response('oops', 500)),
        StaffProfileRefreshResult.unavailable,
      );
      expect(
        await refreshWith(auth, (_) async => http.Response('[]', 200)),
        StaffProfileRefreshResult.unavailable,
      );
      expect(
        await refreshWith(
          auth,
          (_) async => http.Response(jsonEncode({'id': 7}), 200),
        ),
        StaffProfileRefreshResult.unavailable,
      );
      expect(auth.state.role, 'admin');
      expect(auth.state.token, 'stored-token');
    });

    test('401 is reported but does not sign the user out here', () async {
      final auth = restoredSession();
      final result = await refreshWith(
        auth,
        (_) async => http.Response('', 401),
      );
      expect(result, StaffProfileRefreshResult.unauthorized);
      expect(auth.state.token, 'stored-token');
      expect(auth.state.role, 'admin');
    });

    test('skips without a session and never calls the network', () async {
      var calls = 0;
      final result = await refreshWith(
        AuthNotifier(),
        (_) async => http.Response('{}', 200),
        onRequest: (_) => calls++,
      );
      expect(result, StaffProfileRefreshResult.skipped);
      expect(calls, 0);
    });

    test('a logout racing the request discards the stale profile', () async {
      final auth = restoredSession();
      final result = await refreshWith(auth, (_) async {
        // SessionLifecycleController.logout starts with this transition.
        auth.beginSessionTransition();
        return http.Response(jsonEncode(meBody(isStudioOwner: true)), 200);
      });
      expect(result, StaffProfileRefreshResult.skipped);
      expect(auth.state.isStudioOwner, isFalse);
      expect(auth.state.isSessionTransitioning, isTrue);
    });
  });
}
