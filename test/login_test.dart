import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/appearance.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/login.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('compact login, chrome and credential-safe progress in $brightness', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 700);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final user = TextEditingController(), password = TextEditingController();
      addTearDown(user.dispose);
      addTearDown(password.dispose);
      final calls = <MethodCall>[];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(control, (call) async {
        calls.add(call);
        return call.method == 'appearance' ? true : null;
      });
      addTearDown(() {
        appearance.value = ThemeMode.system;
        messenger.setMockMethodCallHandler(control, null);
      });

      Future<void> show([LoginStep? step]) async {
        await tester.pumpWidget(MaterialApp(
          locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: desktopTheme(brightness),
          home: LoginView(username: user, password: password, busy: step != null, step: step,
              message: null, remember: false, onRemember: (_) {}, onLogin: () {}),
        ));
        await tester.pump(const Duration(milliseconds: 100));
      }

      await show();
      expect(find.text('دسترسی امن و پرسرعت به اینترنت'), findsOneWidget);
      expect(tester.getSize(find.byType(WindowHeader)), const Size(420, 56));
      expect(tester.getSize(find.byKey(const ValueKey('login'))), const Size(356, 52));
      expect(tester.getRect(find.byKey(const ValueKey('username'))).height, 48);
      final minimize = find.byKey(const ValueKey('minimizeWindow'));
      final close = find.byKey(const ValueKey('closeWindow'));
      expect(tester.getCenter(minimize).dx, lessThan(tester.getCenter(close).dx));
      await tester.tap(minimize);
      await tester.tap(close);
      await tester.tap(find.byKey(const ValueKey('appearance')));
      expect(calls.map((call) => call.method), ['minimizeWindow', 'closeWindow', 'appearance']);
      expect(calls.last.arguments, brightness == Brightness.dark ? 'light' : 'dark');
      await tester.tap(find.byTooltip('نمایش رمز عبور'));
      await tester.pump();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('password'))).obscureText, isFalse);

      for (final step in LoginStep.values) {
        await show(step);
        expect(find.byType(TextField), findsNothing);
        expect(find.byKey(const ValueKey('loginProgress')), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsNWidgets(step.index));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      }
      await show();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('password'))).obscureText, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
