// Regression tests for the staff role contract between the settings form and
// `/settings/users`: the stored role must never be silently rewritten to
// `instructor`, owner-only failures must surface as actionable feedback, and
// password resets for admin accounts must use the generic user endpoint.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/models/instructor.dart';
import 'package:frontend/providers/instructors_provider.dart';
import 'package:frontend/utils/action_feedback.dart';

class CapturedRequest {
  final String method;
  final String path;
  final Map<String, dynamic>? body;
  CapturedRequest(this.method, this.path, this.body);
}

Future<T> withProvider<T>(
  Future<T> Function(InstructorsProvider notifier, List<CapturedRequest> log)
  run, {
  http.Response Function(http.Request request)? respond,
}) {
  final log = <CapturedRequest>[];
  return http.runWithClient(
    () async {
      final container = ProviderContainer(
        overrides: [
          instructorsProvider.overrideWith(
            (ref) => InstructorsProvider(ref, tokenReader: () async => 'tok'),
          ),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(instructorsProvider.notifier);
      return run(notifier, log);
    },
    () => MockClient((request) async {
      if (request.method != 'GET') {
        log.add(
          CapturedRequest(
            request.method,
            request.url.path,
            request.body.isEmpty
                ? null
                : jsonDecode(request.body) as Map<String, dynamic>,
          ),
        );
      }
      if (respond != null) return respond(request);
      if (request.method == 'GET') return http.Response('[]', 200);
      if (request.method == 'POST') {
        return http.Response(jsonEncode({'id': 1, 'role': 'admin'}), 201);
      }
      return http.Response('{}', 200);
    }),
  );
}

Instructor sample({String role = 'admin'}) => Instructor(
  id: '5',
  username: 'coach',
  password: 'secret1',
  assignedSalonIds: const [1],
  permissions: const ['members'],
  groupSessionFee: 100,
  individualSessionFee: 200,
  role: role,
);

void main() {
  group('InstructorsProvider role contract', () {
    test('update without role permission omits role from the body', () async {
      await withProvider((notifier, log) async {
        await notifier.updateInstructor(sample(), includeRole: false);
        final put = log.singleWhere((c) => c.method == 'PUT');
        expect(put.path, '/settings/users/5');
        expect(put.body!.containsKey('role'), isFalse);
        expect(put.body!.containsKey('password'), isFalse);
        expect(put.body!['username'], 'coach');
        expect(put.body!['groupSessionFee'], 100);
      });
    });

    test('owner update sends the actual role instead of instructor', () async {
      await withProvider((notifier, log) async {
        await notifier.updateInstructor(sample(), includeRole: true);
        final put = log.singleWhere((c) => c.method == 'PUT');
        expect(put.body!['role'], 'admin');
      });
    });

    test('create sends the selected role with the password', () async {
      await withProvider((notifier, log) async {
        await notifier.addInstructor(sample());
        final post = log.singleWhere((c) => c.method == 'POST');
        expect(post.path, '/settings/users');
        expect(post.body!['role'], 'admin');
        expect(post.body!['password'], 'secret1');
        expect(post.body!['assignedSalonIds'], [1]);
      });
    });

    test('admin password reset uses PUT /settings/users/:id', () async {
      await withProvider((notifier, log) async {
        await notifier.resetInstructorPassword(
          instructorId: '5',
          newPassword: 'newpass1',
          role: 'admin',
        );
        final put = log.singleWhere((c) => c.method == 'PUT');
        expect(put.path, '/settings/users/5');
        expect(put.body, {'newPassword': 'newpass1'});
        expect(notifier.state.error, isNull);
      });
    });

    test('instructor password reset keeps the instructor endpoint', () async {
      await withProvider((notifier, log) async {
        await notifier.resetInstructorPassword(
          instructorId: '9',
          newPassword: 'newpass1',
        );
        final patch = log.singleWhere((c) => c.method == 'PATCH');
        expect(patch.path, '/settings/users/instructors/9/password');
      });
    });

    test('403 STUDIO_OWNER_REQUIRED surfaces the backend code', () async {
      await withProvider(
        (notifier, log) async {
          await notifier.updateInstructor(sample(), includeRole: true);
          expect(notifier.state.isLoading, isFalse);
          expect(notifier.state.error, contains('STUDIO_OWNER_REQUIRED'));
          expect(notifier.state.error, contains('status code: 403'));
        },
        respond: (request) => request.method == 'GET'
            ? http.Response('[]', 200)
            : http.Response(
                jsonEncode({'error': 'STUDIO_OWNER_REQUIRED'}),
                403,
              ),
      );
    });

    test('bare 401 without a body is still reported', () async {
      await withProvider(
        (notifier, log) async {
          await notifier.addInstructor(sample());
          expect(notifier.state.error, contains('status code: 401'));
        },
        respond: (request) => request.method == 'GET'
            ? http.Response('[]', 200)
            : http.Response('', 401),
      );
    });
  });

  group('describeFailure', () {
    test('reads message, error and validation details', () {
      expect(
        InstructorsProvider.describeFailure(
          http.Response(jsonEncode({'message': 'Taken'}), 400),
        ),
        'Taken',
      );
      expect(
        InstructorsProvider.describeFailure(
          http.Response(
            jsonEncode({
              'error': 'Validation error',
              'details': [
                {'message': 'Username already exists in this studio'},
              ],
            }),
            400,
          ),
        ),
        'Validation error',
      );
      expect(
        InstructorsProvider.describeFailure(http.Response('', 403)),
        'Forbidden (status code: 403)',
      );
    });
  });

  group('actionFailureMessage staff reasons', () {
    testWidgets('maps owner/admin/forbidden/session codes distinctly', (
      tester,
    ) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      String reason(String error) => actionFailureMessage(
        ctx,
        ActionFeedback.instructorUpdate,
        error,
      ).split(' ').last;

      expect(
        reason('Forbidden (status code: 403): STUDIO_OWNER_REQUIRED'),
        'feedbackReasonOwnerRequired',
      );
      expect(
        reason('Forbidden (status code: 403): ADMIN_REQUIRED'),
        'feedbackReasonAdminRequired',
      );
      expect(
        reason('Studio owner cannot be deleted'),
        'feedbackReasonOwnerProtected',
      );
      expect(reason('Forbidden (status code: 403)'), 'feedbackReasonForbidden');
      expect(
        reason('Unauthorized (status code: 401)'),
        'feedbackReasonSessionExpired',
      );
    });
  });
}
