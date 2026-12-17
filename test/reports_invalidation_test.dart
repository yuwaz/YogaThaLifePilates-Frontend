// Every successful report-affecting mutation must bump the centralized
// reportsInvalidationProvider exactly once; failed mutations must not.
// Also covers the ReportsNotifier stale-response guard.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/models/attendance.dart';
import 'package:frontend/models/manual_card_usage.dart';
import 'package:frontend/models/member.dart';
import 'package:frontend/providers/attendance_provider.dart';
import 'package:frontend/providers/expense_provider.dart';
import 'package:frontend/providers/manual_card_usage_provider.dart';
import 'package:frontend/providers/member_provider.dart';
import 'package:frontend/providers/payment_provider.dart';
import 'package:frontend/providers/reports_provider.dart';

const token = 'tok';

Future<T> withHttp<T>(
  Future<T> Function() body, {
  required bool succeed,
  String successBody = '{}',
}) {
  return http.runWithClient(body, () {
    return MockClient((request) async {
      // Follow-up list refetches after a mutation always succeed.
      if (request.method == 'GET') {
        return http.Response(
          request.url.path.contains('/all') ||
                  request.url.path.endsWith('members') ||
                  request.url.path.endsWith('payments') ||
                  request.url.path.endsWith('expenses') ||
                  request.url.path.endsWith('attendances') ||
                  request.url.path.endsWith('manual-card-usages')
              ? '[]'
              : '{}',
          200,
        );
      }
      if (!succeed) {
        return http.Response(jsonEncode({'error': 'nope'}), 400);
      }
      // Mirror backend status codes: creates return 201, deletes 204, and
      // POST-based actions (restore, package assign) return 200.
      final path = request.url.path;
      final isPostAction =
          path.endsWith('/restore') || path.endsWith('/lessonPackage');
      final code = switch (request.method) {
        'POST' when !isPostAction => 201,
        'DELETE' => 204,
        _ => 200,
      };
      return http.Response(
        successBody,
        code,
        headers: {'content-type': 'application/json'},
      );
    });
  });
}

Attendance attendance() =>
    Attendance(id: 1, memberId: 1, salonId: 1, date: DateTime(2026, 1, 1));

ManualCardUsage usage() => ManualCardUsage(
  id: 1,
  memberTypeId: 1,
  usageDate: DateTime(2026, 1, 1),
  usageCount: 1,
);

Member member() => Member(
  id: 1,
  name: 'A',
  phone: '+905000000000',
  email: '',
  memberTypeId: 1,
  memberTypeName: 'T',
  memberTypeColor: '#FFFFFF',
  assignedSalonIds: const [1],
  remainingLessons: 0,
  totalDebt: 0,
);

void main() {
  late ProviderContainer container;
  setUp(() {
    container = ProviderContainer();
    addTearDown(container.dispose);
  });
  int bumps() => container.read(reportsInvalidationProvider);

  final mutations = <String, Future<dynamic> Function()>{
    'payment add (incl. refund)': () => container
        .read(paymentProvider.notifier)
        .addPayment({'memberId': 1, 'amount': -50}, token),
    'payment update': () => container
        .read(paymentProvider.notifier)
        .updatePayment({'id': 3, 'amount': 10}, token),
    'payment delete': () =>
        container.read(paymentProvider.notifier).deletePayment(3, token),
    'expense add': () => container.read(expenseProvider.notifier).addExpense(
      token,
      {'title': 't', 'amount': 1},
    ),
    'expense update': () => container
        .read(expenseProvider.notifier)
        .updateExpense(token, 3, {'title': 't'}),
    'expense delete': () =>
        container.read(expenseProvider.notifier).deleteExpense(token, 3),
    'attendance add': () => container
        .read(attendanceProvider.notifier)
        .addAttendance(attendance(), token),
    'attendance update': () => container
        .read(attendanceProvider.notifier)
        .updateAttendance(attendance(), token),
    'attendance delete': () =>
        container.read(attendanceProvider.notifier).deleteAttendance(1, token),
    'attendance restore': () =>
        container.read(attendanceProvider.notifier).restoreAttendance(1, token),
    'manual usage create': () => container
        .read(manualCardUsageProvider.notifier)
        .createManualCardUsage(token, usage()),
    'manual usage update': () => container
        .read(manualCardUsageProvider.notifier)
        .updateManualCardUsage(token, usage()),
    'manual usage delete': () => container
        .read(manualCardUsageProvider.notifier)
        .deleteManualCardUsage(token, 1),
    'member add': () =>
        container.read(memberProvider.notifier).addMember(member(), token),
    'member update': () =>
        container.read(memberProvider.notifier).updateMember(member(), token),
    'member delete': () =>
        container.read(memberProvider.notifier).deleteMember(1, token),
    'member restore': () =>
        container.read(memberProvider.notifier).restoreMember(1, token),
    'package assign': () => container
        .read(memberProvider.notifier)
        .assignLessonPackage(
          memberId: 1,
          lessonPackageId: 2,
          token: token,
          originalPrice: 100,
          discountType: 'amount',
          discountValue: 0,
          finalPrice: 100,
        ),
    'package price update': () => container
        .read(memberProvider.notifier)
        .updateAssignedLessonPackage(
          memberId: 1,
          assignedPackageId: 2,
          token: token,
          originalPrice: 100,
          discountType: 'amount',
          discountValue: 0,
        ),
    'package remove': () => container
        .read(memberProvider.notifier)
        .removeAssignedLessonPackage(
          memberId: 1,
          assignmentId: 2,
          token: token,
        ),
  };

  group('reportsInvalidationProvider is bumped once per successful', () {
    for (final entry in mutations.entries) {
      test(entry.key, () async {
        final before = bumps();
        await withHttp(entry.value, succeed: true);
        expect(bumps(), before + 1, reason: '${entry.key} should invalidate');
      });
    }
  });

  group('reportsInvalidationProvider is untouched by failed', () {
    for (final entry in mutations.entries) {
      test(entry.key, () async {
        final before = bumps();
        await withHttp(entry.value, succeed: false);
        expect(bumps(), before, reason: '${entry.key} failed but invalidated');
      });
    }
  });

  group('ReportsNotifier.fetchReports', () {
    test('a slow older response never overwrites a newer one', () async {
      final first = Completer<http.Response>();
      final second = Completer<http.Response>();
      var calls = 0;

      await http.runWithClient(
        () async {
          final notifier = container.read(reportsProvider.notifier);
          final a = notifier.fetchReports(
            token: token,
            rangeType: 'monthly',
            startDate: DateTime(2026, 1, 1),
            endDate: DateTime(2026, 1, 31),
          );
          final b = notifier.fetchReports(
            token: token,
            rangeType: 'daily',
            startDate: DateTime(2026, 2, 1),
            endDate: DateTime(2026, 2, 1),
            salonId: 5,
          );
          // Newer request resolves first, older one lands last.
          second.complete(
            http.Response(jsonEncode({'receivedPayments': 200}), 200),
          );
          expect(await b, isTrue);
          expect(container.read(reportsProvider).data['receivedPayments'], 200);
          expect(container.read(reportsProvider).loading, isFalse);

          first.complete(
            http.Response(jsonEncode({'receivedPayments': 100}), 200),
          );
          expect(await a, isFalse);
          expect(container.read(reportsProvider).data['receivedPayments'], 200);
          expect(container.read(reportsProvider).error, isNull);
        },
        () => MockClient((request) {
          calls++;
          return calls == 1 ? first.future : second.future;
        }),
      );
      expect(calls, 2);
    });

    test('a stale failure does not surface an error over fresh data', () async {
      final first = Completer<http.Response>();
      var calls = 0;
      await http.runWithClient(
        () async {
          final notifier = container.read(reportsProvider.notifier);
          final a = notifier.fetchReports(
            token: token,
            rangeType: 'monthly',
            startDate: DateTime(2026, 1, 1),
            endDate: DateTime(2026, 1, 31),
          );
          await notifier.fetchReports(
            token: token,
            rangeType: 'monthly',
            startDate: DateTime(2026, 1, 1),
            endDate: DateTime(2026, 1, 31),
          );
          first.complete(http.Response('boom', 500));
          expect(await a, isFalse);
          expect(container.read(reportsProvider).error, isNull);
          expect(container.read(reportsProvider).data['ok'], true);
        },
        () => MockClient((request) async {
          calls++;
          if (calls == 1) return first.future;
          return http.Response(jsonEncode({'ok': true}), 200);
        }),
      );
    });
  });
}
