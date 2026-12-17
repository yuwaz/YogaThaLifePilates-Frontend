// StudioSetupProgress parsing and provider scoping: progress belongs to the
// authenticated studio/session, fails closed on bad payloads, never throws
// on API/offline errors, and is cleared on logout/re-login.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/models/studio_setup_progress.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/studio_setup_progress_provider.dart';

String jwt({required int id, required int studioId}) {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'id': id, 'studioId': studioId})}.s';
}

Map<String, dynamic> payload({int studioId = 5, bool complete = false}) => {
  'studioId': studioId,
  'requirements': {
    'salons': true,
    'equipment': complete,
    'memberTypes': true,
    'paymentMethods': complete,
    'lessonPackages': complete,
    'teachingUsers': true,
  },
  'completedCount': complete ? 6 : 3,
  'totalCount': 6,
  'progressPercent': complete ? 100 : 50,
  'reservationSetupReady': complete,
  'setupCompleted': complete,
  'legacyOnboardingCompleted': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // AuthNotifier.logout clears secure storage; stub the plugin channel.
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (_) async => null,
        );
  });

  group('StudioSetupProgress.tryFromJson', () {
    test('parses the backend payload', () {
      final p = StudioSetupProgress.tryFromJson(payload())!;
      expect(p.studioId, 5);
      expect(p.completedCount, 3);
      expect(p.totalCount, 6);
      expect(p.progressPercent, 50);
      expect(p.setupCompleted, isFalse);
      expect(p.reservationSetupReady, isFalse);
      expect(p.legacyOnboardingCompleted, isFalse);
      expect(p.isSatisfied('salons'), isTrue);
      expect(p.isSatisfied('equipment'), isFalse);
      expect(p.missingRequirements, [
        'equipment',
        'paymentMethods',
        'lessonPackages',
      ]);
    });

    test('derives counts when omitted and fails closed on junk', () {
      final derived = StudioSetupProgress.tryFromJson({
        'studioId': '5',
        'requirements': {'salons': true, 'equipment': false},
      })!;
      expect(derived.completedCount, 1);
      expect(derived.totalCount, 2);
      expect(derived.progressPercent, 50);
      expect(derived.setupCompleted, isFalse, reason: 'missing flag ≠ done');

      expect(StudioSetupProgress.tryFromJson(null), isNull);
      expect(StudioSetupProgress.tryFromJson([]), isNull);
      expect(StudioSetupProgress.tryFromJson({'requirements': {}}), isNull);
      expect(
        StudioSetupProgress.tryFromJson({
          'studioId': 5,
          'requirements': {'salons': 'yes'},
        }),
        isNull,
      );
      expect(
        StudioSetupProgress.tryFromJson({
          'studioId': 5,
          'requirements': {'salons': true},
          'completedCount': 4,
          'totalCount': 1,
        }),
        isNull,
      );
    });
  });

  group('studioSetupProgressProvider', () {
    late ProviderContainer container;
    late AuthNotifier auth;
    setUp(() {
      container = ProviderContainer();
      addTearDown(container.dispose);
      auth = container.read(authProvider.notifier);
      auth.setAuth(
        token: jwt(id: 1, studioId: 5),
        role: 'admin',
        assignedSalonIds: const [],
        permissions: const [],
      );
    });

    Future<void> fetchWith(
      Future<http.Response> Function(http.Request) handler, {
      List<http.Request>? log,
    }) {
      return http.runWithClient(
        () => container.read(studioSetupProgressProvider.notifier).fetch(),
        () => MockClient((r) {
          log?.add(r);
          return handler(r);
        }),
      );
    }

    test('loads progress for the token studio with the bearer token', () async {
      final log = <http.Request>[];
      await fetchWith(
        (_) async => http.Response(jsonEncode(payload()), 200),
        log: log,
      );
      final state = container.read(studioSetupProgressProvider);
      expect(log.single.url.path, '/settings/studio/setup-progress');
      expect(log.single.headers['Authorization'], 'Bearer ${auth.state.token}');
      expect(state.status, StudioSetupProgressStatus.loaded);
      expect(state.hasProgress, isTrue);
      expect(state.studioId, 5);
      expect(state.progress!.progressPercent, 50);
    });

    test('progress for another studio than the token is rejected', () async {
      await fetchWith(
        (_) async => http.Response(jsonEncode(payload(studioId: 9)), 200),
      );
      final state = container.read(studioSetupProgressProvider);
      expect(state.status, StudioSetupProgressStatus.unavailable);
      expect(state.progress, isNull);
      expect(state.error, contains('mismatch'));
    });

    test('API errors, malformed bodies and offline never throw', () async {
      await fetchWith((_) async => http.Response('nope', 500));
      expect(
        container.read(studioSetupProgressProvider).status,
        StudioSetupProgressStatus.unavailable,
      );
      await fetchWith((_) async => http.Response('[]', 200));
      expect(
        container.read(studioSetupProgressProvider).status,
        StudioSetupProgressStatus.unavailable,
      );
      await fetchWith((_) async => throw http.ClientException('offline'));
      final state = container.read(studioSetupProgressProvider);
      expect(state.status, StudioSetupProgressStatus.unavailable);
      expect(state.progress, isNull);
    });

    test('logout clears loaded progress; no token means no request', () async {
      await fetchWith((_) async => http.Response(jsonEncode(payload()), 200));
      expect(container.read(studioSetupProgressProvider).hasProgress, isTrue);

      await auth.logout();
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(studioSetupProgressProvider).status,
        StudioSetupProgressStatus.idle,
      );
      expect(container.read(studioSetupProgressProvider).progress, isNull);

      var calls = 0;
      await fetchWith((_) async {
        calls++;
        return http.Response(jsonEncode(payload()), 200);
      });
      expect(calls, 0);
      expect(
        container.read(studioSetupProgressProvider).status,
        StudioSetupProgressStatus.idle,
      );
    });

    test(
      'a response from a previous session is dropped after re-login',
      () async {
        final gate = Completer<http.Response>();
        final pending = http.runWithClient(
          () => container.read(studioSetupProgressProvider.notifier).fetch(),
          () => MockClient((_) => gate.future),
        );
        await Future<void>.delayed(Duration.zero);
        expect(container.read(studioSetupProgressProvider).isLoading, isTrue);

        // Switch to another studio's session while the request is in flight.
        auth.setAuth(
          token: jwt(id: 2, studioId: 9),
          role: 'admin',
          assignedSalonIds: const [],
          permissions: const [],
        );
        await Future<void>.delayed(Duration.zero);
        gate.complete(http.Response(jsonEncode(payload(studioId: 5)), 200));
        await pending;

        final state = container.read(studioSetupProgressProvider);
        expect(state.progress, isNull, reason: 'stale studio 5 data dropped');
        expect(state.status, StudioSetupProgressStatus.idle);

        // Fresh fetch for the new studio works and is scoped to it.
        await fetchWith(
          (_) async => http.Response(jsonEncode(payload(studioId: 9)), 200),
        );
        expect(container.read(studioSetupProgressProvider).studioId, 9);
        expect(container.read(studioSetupProgressProvider).hasProgress, isTrue);
      },
    );
  });
}
