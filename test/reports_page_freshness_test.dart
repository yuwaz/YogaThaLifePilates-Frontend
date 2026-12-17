// Reports page freshness: lazy first load on visibility, refresh on tab
// revisit / invalidation / app resume, invalidation coalescing while a
// request is in flight, quick-range re-anchoring across midnight, custom
// range preservation, and safe disposal mid-request.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/pages/reports_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/main_navigation_provider.dart';
import 'package:frontend/providers/notifications_provider.dart';
import 'package:frontend/providers/reports_provider.dart';

class Harness {
  final List<Uri> reportRequests = [];
  final List<Completer<http.Response>> held = [];
  bool hold = false;
  DateTime now = DateTime(2026, 3, 10, 23, 50);

  late final ProviderContainer container;

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    if (path.endsWith('/settings/reports')) {
      reportRequests.add(request.url);
      if (hold) {
        final c = Completer<http.Response>();
        held.add(c);
        return c.future;
      }
      return http.Response(jsonEncode({'receivedPayments': 1}), 200);
    }
    if (path.endsWith('/settings/members/all')) {
      return http.Response('[]', 200);
    }
    return http.Response('{}', 200);
  }

  void releaseHeld() {
    for (final c in held) {
      c.complete(http.Response(jsonEncode({'receivedPayments': 2}), 200));
    }
    held.clear();
  }

  Widget build({String? activeTab}) {
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(
          (ref) => AuthNotifier()
            ..setAuth(
              token: 'tok',
              role: 'admin',
              assignedSalonIds: const [],
              permissions: const [],
            ),
        ),
        activeMainTabProvider.overrideWith((ref) => activeTab),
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
        home: ReportsPage(clock: () => now),
      ),
    );
  }

  void setTab(String? key) =>
      container.read(activeMainTabProvider.notifier).state = key;

  void invalidate() => markReportsStale(container.read);
}

Future<void> withClient(
  WidgetTester tester,
  Harness h,
  Future<void> Function() body,
) {
  // Summary cards need a phone-sized viewport; the 800x600 default with the
  // test font overflows by a pixel (pre-existing layout, unrelated here).
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  return http.runWithClient(body, () => MockClient(h.handle));
}

void main() {
  group('resolveReportDateRange', () {
    test('quick ranges re-anchor to now; custom ranges are preserved', () {
      final custom = DateTimeRange(
        start: DateTime(2026, 1, 5),
        end: DateTime(2026, 1, 9),
      );
      final today = resolveReportDateRange(
        quickRange: 'today',
        customRange: custom,
        now: DateTime(2026, 3, 11, 0, 5),
      );
      expect(today!.start, DateTime(2026, 3, 11));
      expect(today.end, DateTime(2026, 3, 11));

      final kept = resolveReportDateRange(
        quickRange: null,
        customRange: custom,
        now: DateTime(2026, 3, 11, 0, 5),
      );
      expect(kept, custom);
    });
  });

  testWidgets('does not fetch at startup while another tab is active', (
    tester,
  ) async {
    final h = Harness();
    await withClient(tester, h, () async {
      await tester.pumpWidget(h.build(activeTab: 'members'));
      await tester.pumpAndSettle();
      expect(h.reportRequests, isEmpty);

      // Becoming visible triggers exactly one fetch.
      h.setTab(ReportsPage.navKey);
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(1));

      // Revisiting without any mutation does not refetch.
      h.setTab('members');
      await tester.pumpAndSettle();
      h.setTab(ReportsPage.navKey);
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(1));
    });
  });

  testWidgets('fetches immediately when already the active tab', (
    tester,
  ) async {
    final h = Harness();
    await withClient(tester, h, () async {
      await tester.pumpWidget(h.build(activeTab: ReportsPage.navKey));
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(1));
    });
  });

  testWidgets('mutation while hidden is deferred to the next visit', (
    tester,
  ) async {
    final h = Harness();
    await withClient(tester, h, () async {
      await tester.pumpWidget(h.build(activeTab: ReportsPage.navKey));
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(1));

      h.setTab('payments');
      await tester.pumpAndSettle();
      h.invalidate();
      h.invalidate();
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(1), reason: 'hidden: no request');

      h.setTab(ReportsPage.navKey);
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(2), reason: 'one fetch on revisit');
    });
  });

  testWidgets('mutation while visible refetches once per settled request', (
    tester,
  ) async {
    final h = Harness();
    await withClient(tester, h, () async {
      await tester.pumpWidget(h.build(activeTab: ReportsPage.navKey));
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(1));

      h.invalidate();
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(2));
    });
  });

  testWidgets('overlapping invalidations coalesce without losing the last', (
    tester,
  ) async {
    final h = Harness();
    await withClient(tester, h, () async {
      await tester.pumpWidget(h.build(activeTab: ReportsPage.navKey));
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(1));

      h.hold = true;
      h.invalidate(); // starts request #2 (held)
      await tester.pump();
      expect(h.reportRequests, hasLength(2));

      h.invalidate(); // arrives mid-flight
      h.invalidate(); // arrives mid-flight
      await tester.pump();
      expect(h.reportRequests, hasLength(2), reason: 'queued, not fired');

      h.hold = false;
      h.releaseHeld();
      await tester.pumpAndSettle();
      // Exactly one follow-up fetch covers both mid-flight mutations.
      expect(h.reportRequests, hasLength(3));
      expect(h.container.read(reportsProvider).data['receivedPayments'], 1);
    });
  });

  testWidgets('quick range re-anchors after midnight on refresh', (
    tester,
  ) async {
    final h = Harness();
    await withClient(tester, h, () async {
      await tester.pumpWidget(h.build(activeTab: ReportsPage.navKey));
      await tester.pumpAndSettle();
      expect(
        h.reportRequests.single.queryParameters['startDate'],
        '2026-03-01',
      );
      expect(h.reportRequests.single.queryParameters['endDate'], '2026-03-10');

      h.now = DateTime(2026, 3, 11, 0, 10); // crossed midnight
      h.invalidate();
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(2));
      expect(h.reportRequests.last.queryParameters['endDate'], '2026-03-11');
      expect(h.reportRequests.last.queryParameters['mode'], 'monthly');
    });
  });

  testWidgets('app resume refreshes while visible', (tester) async {
    final h = Harness();
    await withClient(tester, h, () async {
      await tester.pumpWidget(h.build(activeTab: ReportsPage.navKey));
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(1));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(h.reportRequests, hasLength(2));
    });
  });

  testWidgets('disposal mid-request does not throw', (tester) async {
    final h = Harness();
    await withClient(tester, h, () async {
      h.hold = true;
      await tester.pumpWidget(h.build(activeTab: ReportsPage.navKey));
      await tester.pump();
      expect(h.reportRequests, hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
      h.releaseHeld();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
