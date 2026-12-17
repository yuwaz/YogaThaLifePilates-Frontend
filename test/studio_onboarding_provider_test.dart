// StudioOnboardingProvider contract: gate resolution for resume/login and
// advanceToStep outcomes (success, stale step, requirement not met, and the
// owner-only 403 introduced by the backend).
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/providers/studio_onboarding_provider.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

Map<String, dynamic> status(String step) => {
  'studioId': 5,
  'onboardingCompleted': step == 'completed',
  'onboardingStep': step,
};

Future<T> withServer<T>(
  Future<T> Function(StudioOnboardingProvider notifier) body,
  Future<http.Response> Function(http.Request request) handler,
) {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return http.runWithClient(
    () => body(container.read(studioOnboardingProvider.notifier)),
    () => MockClient(handler),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'read') return 'tok';
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  group('resolveOnboardingGate', () {
    test('incomplete step routes to onboarding with step info', () async {
      final res = await withServer(
        (n) => n.resolveOnboardingGate(),
        (_) async => http.Response(jsonEncode(status('member_types')), 200),
      );
      expect(res.decision, OnboardingGateDecision.incomplete);
      expect(res.onboardingStep, 'member_types');
      expect(res.studioId, 5);
    });

    test('completed studio routes to the dashboard', () async {
      final res = await withServer(
        (n) => n.resolveOnboardingGate(),
        (_) async => http.Response(jsonEncode(status('completed')), 200),
      );
      expect(res.decision, OnboardingGateDecision.completed);
    });

    test(
      '401 is unauthorized; 5xx, malformed and offline are unavailable',
      () async {
        expect(
          (await withServer(
            (n) => n.resolveOnboardingGate(),
            (_) async => http.Response('', 401),
          )).decision,
          OnboardingGateDecision.unauthorized,
        );
        expect(
          (await withServer(
            (n) => n.resolveOnboardingGate(),
            (_) async => http.Response('boom', 500),
          )).decision,
          OnboardingGateDecision.unavailable,
        );
        expect(
          (await withServer(
            (n) => n.resolveOnboardingGate(),
            (_) async => http.Response('{"onboardingStep":"nope"}', 200),
          )).decision,
          OnboardingGateDecision.unavailable,
        );
        expect(
          (await withServer(
            (n) => n.resolveOnboardingGate(),
            (_) async => throw http.ClientException('offline'),
          )).decision,
          OnboardingGateDecision.unavailable,
        );
      },
    );
  });

  group('advanceToStep', () {
    test(
      'success applies the server state and sends the bearer token',
      () async {
        http.Request? seen;
        await withServer(
          (n) async {
            final res = await n.advanceToStep('salon');
            expect(res.success, isTrue);
            expect(n.state.onboardingStep, 'salon');
            expect(n.state.advancing, isFalse);
          },
          (request) async {
            seen = request;
            return http.Response(jsonEncode(status('salon')), 200);
          },
        );
        expect(seen!.method, 'PATCH');
        expect(seen!.headers['Authorization'], 'Bearer tok');
        expect(jsonDecode(seen!.body), {'onboardingStep': 'salon'});
      },
    );

    test('requirement not met is reported without refetch', () async {
      await withServer(
        (n) async {
          final res = await n.advanceToStep('member_types');
          expect(res.success, isFalse);
          expect(res.requirementNotMet, isTrue);
          expect(res.ownerRequired, isFalse);
          expect(res.shouldRefetch, isFalse);
        },
        (_) async => http.Response(
          jsonEncode({
            'error': 'Onboarding requirement not met',
            'requiredStep': 'studio',
            'missingRequirement': 'salon_required',
          }),
          400,
        ),
      );
    });

    test('a stale/invalid transition asks the caller to refetch', () async {
      await withServer(
        (n) async {
          final res = await n.advanceToStep('equipment');
          expect(res.success, isFalse);
          expect(res.shouldRefetch, isTrue);
          expect(res.requiredStep, 'salon');
        },
        (_) async => http.Response(
          jsonEncode({
            'error': 'Invalid onboarding step',
            'requiredStep': 'salon',
          }),
          400,
        ),
      );
    });

    test('403 STUDIO_OWNER_REQUIRED is surfaced as ownerRequired', () async {
      await withServer(
        (n) async {
          final res = await n.advanceToStep('salon');
          expect(res.success, isFalse);
          expect(res.ownerRequired, isTrue);
          expect(res.requirementNotMet, isFalse);
          expect(res.shouldRefetch, isFalse);
          expect(res.userMessage, contains('STUDIO_OWNER_REQUIRED'));
          // No inline error banner: the page shows the owner-required view.
          expect(n.state.error, isNull);
          expect(n.state.advancing, isFalse);
          expect(n.state.onboardingStep, 'studio');
        },
        (_) async =>
            http.Response(jsonEncode({'error': 'STUDIO_OWNER_REQUIRED'}), 403),
      );
    });

    test('a plain 403 is not mistaken for the owner rule', () async {
      await withServer((n) async {
        final res = await n.advanceToStep('salon');
        expect(res.ownerRequired, isFalse);
        expect(n.state.error, isNotNull);
      }, (_) async => http.Response('', 403));
    });
  });
}
