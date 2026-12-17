// Registration form validation against the backend contract: required
// fields, email format, 6-character minimum password and confirmation.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/l10n/app_localizations.dart';
import 'package:frontend/pages/studio_registration_page.dart';

Widget harness() => ProviderScope(
  child: MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: const [Locale('en'), Locale('tr')],
    home: const StudioRegistrationPage(),
  ),
);

Finder field(int index) => find.byType(TextFormField).at(index);
const studioName = 0, email = 1, username = 3, password = 4, confirm = 5;

Future<void> submit(WidgetTester tester) async {
  final button = find.widgetWithText(ElevatedButton, 'Create Studio');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppLocalizations.loadAll();
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
  }

  testWidgets('rejects short passwords and mismatched confirmation', (
    tester,
  ) async {
    var requests = 0;
    await http.runWithClient(
      () async {
        await pump(tester);
        await tester.enterText(field(studioName), 'My Studio');
        await tester.enterText(field(username), 'owner');
        await tester.enterText(field(password), '12345');
        await tester.enterText(field(confirm), '12345');
        await submit(tester);
        expect(
          find.text('Password must be at least 6 characters'),
          findsOneWidget,
        );
        expect(requests, 0, reason: 'invalid form must not hit the network');

        await tester.enterText(field(password), '123456');
        await tester.enterText(field(confirm), '654321');
        await submit(tester);
        expect(find.text('Passwords do not match'), findsOneWidget);
        expect(
          find.text('Password must be at least 6 characters'),
          findsNothing,
        );
        expect(requests, 0);
      },
      () => MockClient((_) async {
        requests++;
        return http.Response('{}', 500);
      }),
    );
  });

  testWidgets('requires studio name/username and validates email', (
    tester,
  ) async {
    await pump(tester);
    await tester.enterText(field(email), 'not-an-email');
    await submit(tester);
    expect(find.text('Required'), findsWidgets);
    expect(find.text('Invalid email format'), findsOneWidget);
  });

  testWidgets('submits a valid form with a 6-character password', (
    tester,
  ) async {
    Map<String, dynamic>? body;
    await http.runWithClient(
      () async {
        await pump(tester);
        await tester.enterText(field(studioName), 'My Studio');
        await tester.enterText(field(username), 'owner');
        await tester.enterText(field(password), '123456');
        await tester.enterText(field(confirm), '123456');
        await submit(tester);
        expect(body, isNotNull);
        expect(body!['adminPassword'], '123456');
        expect(body!['adminUsername'], 'owner');
        expect(body!['studioName'], 'My Studio');
      },
      () => MockClient((request) async {
        if (request.url.path.endsWith('/register')) {
          body = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
          // Reject so the test stays on the registration page.
          return http.Response('{"error":"Validation error"}', 400);
        }
        return http.Response('{}', 200);
      }),
    );
  });
}
