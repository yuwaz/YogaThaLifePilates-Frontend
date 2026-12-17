// StudioOnboardingPage: owner-only interaction (server-confirmed denial vs
// unverifiable ownership with retry), welcome step with resumed studio code,
// failed-create feedback, card fee validation and system-back prevention.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/models/salon.dart';
import 'package:frontend/pages/studio_onboarding_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/member_types_provider.dart';
import 'package:frontend/providers/salons_provider.dart';
import 'package:frontend/providers/studio_onboarding_provider.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

class _Onboarding extends StudioOnboardingProvider {
  _Onboarding(String step) {
    state = StudioOnboardingState(studioId: 5, onboardingStep: step);
  }
  @override
  Future<void> fetchOnboardingStatus() async {}
}

/// Mimics the real provider: addSalon records an error, the follow-up
/// fetchSalons clears it (the sequence that used to hide create failures).
class _Salons extends SalonsProvider {
  _Salons(super.ref, {this.failCreate = false});
  final bool failCreate;
  @override
  Future<void> fetchSalons() async {
    state = state.copyWith(isLoading: false, error: null);
  }

  @override
  Future<void> addSalon(Salon salon) async {
    state = failCreate
        ? state.copyWith(error: 'Salon name already exists')
        : state.copyWith(salons: [...state.salons, salon.copyWithId(1)]);
  }
}

extension on Salon {
  Salon copyWithId(int id) => Salon(id: id, name: name, type: type);
}

class _MemberTypes extends MemberTypesProvider {
  _MemberTypes(super.ref);
  MemberType? added;
  @override
  Future<void> fetchMemberTypes() async {}
  @override
  Future<void> addMemberType(MemberType memberType) async {
    added = memberType;
  }
}

class Harness {
  final bool meIsOwner;
  bool meFails;
  Harness({this.meIsOwner = true, this.meFails = false});
  int meCalls = 0;

  Future<http.Response> handle(http.Request request) async {
    if (request.url.path.endsWith('/auth/me')) {
      meCalls++;
      if (meFails) return http.Response('', 503);
      return http.Response(
        jsonEncode({
          'id': 1,
          'username': 'owner',
          'role': 'admin',
          'assignedSalonIds': [],
          'permissions': [],
          'studioId': 5,
          'isStudioOwner': meIsOwner,
        }),
        200,
      );
    }
    return http.Response('[]', 200);
  }

  Widget build({
    String step = 'studio',
    bool authOwnerFlag = false,
    bool failSalonCreate = false,
    String? studioCode,
  }) {
    return ProviderScope(
      overrides: [
        authProvider.overrideWith(
          (ref) => AuthNotifier()
            ..setAuth(
              token: 'tok',
              role: 'admin',
              assignedSalonIds: const [],
              permissions: const [],
              isStudioOwner: authOwnerFlag,
            ),
        ),
        studioOnboardingProvider.overrideWith((ref) => _Onboarding(step)),
        salonsProvider.overrideWith(
          (ref) => _Salons(ref, failCreate: failSalonCreate),
        ),
        memberTypesProvider.overrideWith((ref) => _MemberTypes(ref)),
      ],
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en'), Locale('tr')],
        home: StudioOnboardingPage(studioCode: studioCode),
      ),
    );
  }
}

Future<void> run(WidgetTester tester, Harness h, Future<void> Function() body) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(body, () => MockClient(h.handle));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method != 'read') return null;
          final key = (call.arguments as Map)['key'];
          if (key == 'studio_code:5') return 'STD-5555';
          if (key == 'jwt_token') return 'tok';
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  testWidgets('owner sees the welcome step with the resumed studio code', (
    tester,
  ) async {
    final h = Harness(meIsOwner: true);
    await run(tester, h, () async {
      await tester.pumpWidget(h.build());
      await tester.pumpAndSettle();
      expect(h.meCalls, 1);
      expect(find.textContaining('Welcome!'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('onboardingStudioCode')),
        findsOneWidget,
      );
      expect(find.text('STD-5555'), findsOneWidget);
      expect(find.text('Continue Setup'), findsOneWidget);
      // Localized progress chip for the first step.
      expect(find.text('1 Studio'), findsOneWidget);
    });
  });

  testWidgets('already-confirmed owner flag skips the extra profile call', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(h.build(authOwnerFlag: true));
      await tester.pumpAndSettle();
      expect(h.meCalls, 0);
      expect(find.text('Continue Setup'), findsOneWidget);
    });
  });

  testWidgets('server-confirmed non-owner sees the owner-required card', (
    tester,
  ) async {
    final h = Harness(meIsOwner: false);
    await run(tester, h, () async {
      await tester.pumpWidget(h.build(step: 'salon'));
      await tester.pumpAndSettle();
      expect(
        find.text('Setup is reserved for the studio owner'),
        findsOneWidget,
      );
      expect(find.text('Add Salon'), findsNothing);
      expect(find.byKey(const ValueKey('ownershipRetryButton')), findsNothing);
      // Logout remains available in the app bar.
      expect(find.byIcon(Icons.logout), findsOneWidget);
    });
  });

  testWidgets('unverifiable ownership offers retry instead of denying', (
    tester,
  ) async {
    final h = Harness(meFails: true);
    await run(tester, h, () async {
      await tester.pumpWidget(h.build(step: 'salon'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('could not verify owner access'),
        findsOneWidget,
      );
      expect(find.text('Setup is reserved for the studio owner'), findsNothing);
      expect(find.text('Add Salon'), findsNothing);

      // Connectivity returns: retry confirms ownership and unlocks the step.
      h.meFails = false;
      await tester.tap(find.byKey(const ValueKey('ownershipRetryButton')));
      await tester.pumpAndSettle();
      expect(h.meCalls, 2);
      expect(find.text('Add Salon'), findsOneWidget);
      expect(find.textContaining('A salon is a room'), findsOneWidget);
      expect(
        find.textContaining('edit or add more later from Settings'),
        findsOneWidget,
      );
    });
  });

  testWidgets('failed salon creation shows a failure, not success', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(step: 'salon', authOwnerFlag: true, failSalonCreate: true),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Main Hall');
      await tester.tap(find.text('Add Salon'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Salon could not be added'), findsOneWidget);
      expect(find.text('Salon added.'), findsNothing);
    });
  });

  testWidgets('invalid card fee is rejected before creating the type', (
    tester,
  ) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(
        h.build(step: 'member_types', authOwnerFlag: true),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Drop-in');
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '-5');
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('non-negative card usage fee'),
        findsOneWidget,
      );

      final container = ProviderScope.containerOf(
        tester.element(find.byType(StudioOnboardingPage)),
      );
      final types =
          container.read(memberTypesProvider.notifier) as _MemberTypes;
      expect(types.added, isNull);

      // Locale-aware decimal comma is accepted.
      await tester.enterText(find.byType(TextField).last, '12,5');
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(types.added?.cardUsageFee, 12.5);
    });
  });

  testWidgets('system back does not pop the onboarding route', (tester) async {
    final h = Harness();
    await run(tester, h, () async {
      await tester.pumpWidget(h.build(authOwnerFlag: true));
      await tester.pumpAndSettle();
      final popped = await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(popped, isTrue, reason: 'back was consumed by the page');
      expect(find.byType(StudioOnboardingPage), findsOneWidget);
    });
  });

  test('parseCardUsageFee accepts finite non-negative values only', () {
    expect(parseCardUsageFee('0'), 0);
    expect(parseCardUsageFee('12,5'), 12.5);
    expect(parseCardUsageFee(' 7.25 '), 7.25);
    expect(parseCardUsageFee('-1'), isNull);
    expect(parseCardUsageFee('abc'), isNull);
    expect(parseCardUsageFee(''), isNull);
    expect(parseCardUsageFee('Infinity'), isNull);
    expect(parseCardUsageFee('NaN'), isNull);
  });
}
