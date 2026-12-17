// Payment edit/delete are admin-role endpoints on the backend; the UI must
// expose them to the owner and staff admins alike, and hide them from
// instructors even when they hold the `payments` permission.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/models/payment.dart';
import 'package:frontend/pages/member_payment_details_page.dart';
import 'package:frontend/providers/auth_provider.dart';
import 'package:frontend/providers/payment_provider.dart';
import 'package:frontend/theme/app_design_tokens.dart';

class _StaticPayments extends PaymentNotifier {
  _StaticPayments(super.ref) {
    state = AsyncValue.data([
      Payment(
        id: 11,
        memberId: 7,
        amount: 500,
        method: 'Cash',
        date: DateTime(2026, 1, 5),
      ),
    ]);
  }

  @override
  Future<void> fetchPayments(String token) async {}
}

Widget harness({required String role, List<String> permissions = const []}) {
  return ProviderScope(
    overrides: [
      paymentProvider.overrideWith((ref) => _StaticPayments(ref)),
      authProvider.overrideWith(
        (ref) => AuthNotifier()
          ..setAuth(
            token: 'tok',
            role: role,
            assignedSalonIds: const [1],
            permissions: permissions,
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
      home: const MemberPaymentDetailsPage(
        memberId: 7,
        memberName: 'Ayşe',
        token: 'tok',
      ),
    ),
  );
}

void main() {
  testWidgets('admin role (owner or staff admin) sees edit and delete', (
    tester,
  ) async {
    await tester.pumpWidget(harness(role: 'admin'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('editPayment-11')), findsOneWidget);
    expect(find.byKey(const ValueKey('deletePayment-11')), findsOneWidget);
    expect(find.byIcon(AppIcons.edit), findsOneWidget);
  });

  testWidgets('instructor with payments permission only sees the record', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(role: 'instructor', permissions: const ['payments']),
    );
    await tester.pumpAndSettle();
    expect(find.text('₺500.00'), findsOneWidget);
    expect(find.byKey(const ValueKey('editPayment-11')), findsNothing);
    expect(find.byKey(const ValueKey('deletePayment-11')), findsNothing);
    expect(find.byIcon(AppIcons.delete), findsNothing);
  });
}
