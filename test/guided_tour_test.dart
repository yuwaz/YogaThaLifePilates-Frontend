// Guided tour foundation: overlay rendering (dim + cutout + arrow + tooltip),
// interaction blocking outside the target, preserved target behaviour,
// skip, missing targets, layout recalculation, scroll-into-view, safe
// tooltip bounds, route suspension and session cleanup.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/guided_tour_provider.dart';
import 'package:frontend/widgets/guided_tour_overlay.dart';
import 'package:frontend/widgets/guided_tour_target.dart';

String jwt({int id = 1}) {
  String seg(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  return '${seg({'alg': 'HS256'})}.${seg({'id': id, 'studioId': 5})}.s';
}

GuidedTourStep step(String target) => GuidedTourStep(
  targetId: target,
  title: (_) => 'Tour title',
  body: (_) => 'Tour body',
);

late ProviderContainer container;
int outsideTaps = 0;
int targetTaps = 0;

/// Demo page: an "outside" button at the top, a tour target lower down (or
/// inside a long list when [scrollable]), overlay on top.
Widget harness({
  bool scrollable = false,
  double spacerAbove = 200,
  bool targetAtBottom = false,
  bool reuseContainer = false,
}) {
  if (!reuseContainer) {
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(
          (ref) => AuthNotifier()
            ..setAuth(
              token: jwt(),
              role: 'admin',
              assignedSalonIds: const [],
              permissions: const [],
              isStudioOwner: true,
            ),
        ),
      ],
    );
  }
  final target = GuidedTourTarget(
    id: 'demo',
    child: ElevatedButton(
      key: const ValueKey('targetButton'),
      onPressed: () {
        targetTaps++;
        container
            .read(guidedTourControllerProvider.notifier)
            .notifyTargetActivated('demo');
      },
      child: const Text('Target'),
    ),
  );
  final outside = ElevatedButton(
    key: const ValueKey('outsideButton'),
    onPressed: () => outsideTaps++,
    child: const Text('Outside'),
  );
  final Widget body;
  if (scrollable) {
    body = ListView(
      key: const ValueKey('list'),
      children: [
        outside,
        for (var i = 0; i < 30; i++) const SizedBox(height: 80),
        target,
        const SizedBox(height: 400),
      ],
    );
  } else {
    body = Column(
      mainAxisAlignment: targetAtBottom
          ? MainAxisAlignment.end
          : MainAxisAlignment.start,
      children: [
        if (!targetAtBottom) outside,
        if (!targetAtBottom) SizedBox(height: spacerAbove),
        target,
        if (targetAtBottom) const SizedBox(height: 8),
      ],
    );
  }
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      navigatorObservers: [container.read(guidedTourNavigatorObserverProvider)],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en'), Locale('tr')],
      home: Stack(
        children: [
          Scaffold(body: body),
          const GuidedTourOverlay(),
        ],
      ),
    ),
  );
}

GuidedTourController get tour =>
    container.read(guidedTourControllerProvider.notifier);
GuidedTourState get tourState => container.read(guidedTourControllerProvider);

final overlay = find.byKey(const ValueKey('guidedTourOverlay'));
final tooltip = find.byKey(const ValueKey('guidedTourTooltip'));
final skip = find.byKey(const ValueKey('guidedTourSkip'));
final targetButton = find.byKey(const ValueKey('targetButton'));
final outsideButton = find.byKey(const ValueKey('outsideButton'));

Future<void> startDemoTour(
  WidgetTester tester, [
  String target = 'demo',
]) async {
  tour.start([step(target)]);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });
  setUp(() {
    outsideTaps = 0;
    targetTaps = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          // Tour already skipped: tests here start it manually.
          (call) async {
            if (call.method != 'read') return null;
            final key = (call.arguments as Map?)?['key']?.toString() ?? '';
            return key.startsWith('guided_tour_dismissed:') ? 'true' : null;
          },
        );
  });

  testWidgets('renders dim, cutout over the target, arrow, tooltip and skip', (
    tester,
  ) async {
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    expect(overlay, findsNothing, reason: 'inactive tour renders nothing');

    await startDemoTour(tester);
    expect(overlay, findsOneWidget);
    expect(find.byKey(const ValueKey('guidedTourDim')), findsOneWidget);
    expect(find.text('Tour title'), findsOneWidget);
    expect(find.text('Tour body'), findsOneWidget);
    expect(skip, findsOneWidget);
    expect(find.text('Skip setup'), findsOneWidget);

    // Blockers leave exactly the (padded) target rect uncovered.
    final target = tester.getRect(targetButton);
    final top = tester.getRect(
      find.byKey(const ValueKey('guidedTourBlock-top')),
    );
    final bottom = tester.getRect(
      find.byKey(const ValueKey('guidedTourBlock-bottom')),
    );
    expect(
      top.bottom,
      closeTo(target.top - GuidedTourOverlay.cutoutPadding, 0.5),
    );
    expect(
      bottom.top,
      closeTo(target.bottom + GuidedTourOverlay.cutoutPadding, 0.5),
    );
    // Tooltip sits below the (top-positioned) target, within the screen.
    final card = tester.getRect(tooltip);
    final screen = tester.getRect(find.byType(MaterialApp));
    expect(card.top, greaterThan(target.bottom));
    expect(screen.contains(card.topLeft), isTrue);
    expect(screen.contains(card.bottomRight), isTrue);
  });

  testWidgets('blocks taps outside; target keeps its behaviour and ends tour', (
    tester,
  ) async {
    await tester.pumpWidget(harness());
    await startDemoTour(tester);

    await tester.tap(outsideButton, warnIfMissed: false);
    await tester.pump();
    expect(outsideTaps, 0, reason: 'outside the cutout is inert');
    expect(tourState.isActive, isTrue);

    await tester.tap(targetButton);
    await tester.pumpAndSettle();
    expect(targetTaps, 1, reason: 'original onPressed ran');
    expect(tourState.isActive, isFalse, reason: 'activation advanced/ended');
    expect(overlay, findsNothing);

    // App fully usable afterwards.
    await tester.tap(outsideButton);
    expect(outsideTaps, 1);
  });

  testWidgets('skip ends the tour', (tester) async {
    await tester.pumpWidget(harness());
    await startDemoTour(tester);
    await tester.tap(skip);
    await tester.pumpAndSettle();
    expect(tourState.isActive, isFalse);
    expect(overlay, findsNothing);
    await tester.tap(outsideButton);
    expect(outsideTaps, 1);
  });

  testWidgets('missing target never blocks and ends the tour', (tester) async {
    await tester.pumpWidget(harness());
    await startDemoTour(tester, 'does-not-exist');
    expect(overlay, findsNothing);
    await tester.tap(outsideButton);
    expect(outsideTaps, 1, reason: 'no barrier for an unresolvable target');
    for (var i = 0; i < GuidedTourOverlay.maxMissingTargetFrames + 2; i++) {
      await tester.pump();
    }
    expect(tourState.isActive, isFalse);
  });

  testWidgets('target bounds are recalculated after layout changes', (
    tester,
  ) async {
    await tester.pumpWidget(harness(spacerAbove: 100));
    await startDemoTour(tester);
    final before = tester.getRect(
      find.byKey(const ValueKey('guidedTourBlock-top')),
    );

    await tester.pumpWidget(harness(spacerAbove: 260, reuseContainer: true));
    await tester.pumpAndSettle();
    final after = tester.getRect(
      find.byKey(const ValueKey('guidedTourBlock-top')),
    );
    expect(after.bottom - before.bottom, closeTo(160, 1));
    expect(
      after.bottom,
      closeTo(
        tester.getRect(targetButton).top - GuidedTourOverlay.cutoutPadding,
        0.5,
      ),
    );
  });

  testWidgets('off-screen target is scrolled into view', (tester) async {
    await tester.pumpWidget(harness(scrollable: true));
    await tester.pumpAndSettle();
    expect(targetButton, findsNothing, reason: 'not built while off-screen');

    tour.start([step('demo')]);
    // Give the list a nudge so the lazily built target registers, then let
    // the overlay's ensureVisible bring it fully into view.
    await tester.drag(
      find.byKey(const ValueKey('list')),
      const Offset(0, -2300),
    );
    await tester.pumpAndSettle();
    expect(targetButton, findsOneWidget);
    expect(overlay, findsOneWidget);
    final screen = tester.getRect(find.byType(MaterialApp));
    expect(screen.contains(tester.getRect(targetButton).center), isTrue);
  });

  testWidgets('tooltip flips above a bottom target and stays on screen', (
    tester,
  ) async {
    await tester.pumpWidget(harness(targetAtBottom: true));
    await startDemoTour(tester);
    final card = tester.getRect(tooltip);
    final target = tester.getRect(targetButton);
    final screen = tester.getRect(find.byType(MaterialApp));
    expect(card.bottom, lessThan(target.top));
    expect(card.top, greaterThanOrEqualTo(0));
    expect(card.left, greaterThanOrEqualTo(0));
    expect(card.right, lessThanOrEqualTo(screen.right));
  });

  testWidgets('dialogs suspend the overlay, popping resumes it, '
      'page navigation stops the tour', (tester) async {
    await tester.pumpWidget(harness());
    await startDemoTour(tester);
    final context = tester.element(targetButton);

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Form'),
        actions: [
          TextButton(
            key: const ValueKey('closeForm'),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(tourState.suspended, isTrue);
    expect(overlay, findsNothing, reason: 'form on top → overlay hidden');

    await tester.tap(find.byKey(const ValueKey('closeForm')));
    await tester.pumpAndSettle();
    expect(tourState.suspended, isFalse);
    expect(tourState.isActive, isTrue);
    expect(overlay, findsOneWidget);

    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('P'))),
    );
    await tester.pumpAndSettle();
    expect(tourState.isActive, isFalse, reason: 'navigation cleans up');
  });

  testWidgets('logout and session change stop the tour', (tester) async {
    await tester.pumpWidget(harness());
    await startDemoTour(tester);
    await container.read(authProvider.notifier).logout();
    await tester.pumpAndSettle();
    expect(tourState.isActive, isFalse);
    expect(overlay, findsNothing);

    container
        .read(authProvider.notifier)
        .setAuth(
          token: jwt(id: 2),
          role: 'admin',
          assignedSalonIds: const [],
          permissions: const [],
        );
    await startDemoTour(tester);
    expect(tourState.isActive, isTrue);
    container
        .read(authProvider.notifier)
        .setAuth(
          token: jwt(id: 3),
          role: 'admin',
          assignedSalonIds: const [],
          permissions: const [],
        );
    await tester.pumpAndSettle();
    expect(tourState.isActive, isFalse, reason: 'new session, no stale tour');
  });

  test('controller: activation of a non-current target is ignored', () {
    final c = GuidedTourController();
    c.start([step('a'), step('b')]);
    c.notifyTargetActivated('b');
    expect(c.state.index, 0);
    c.notifyTargetActivated('a');
    expect(c.state.index, 1);
    c.notifyTargetActivated('b');
    expect(c.state.isActive, isFalse);
    c.start(const []);
    expect(c.state.isActive, isFalse);
  });
}
