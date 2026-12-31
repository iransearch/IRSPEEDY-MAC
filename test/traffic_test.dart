import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, MethodCall;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/appearance.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/insights.dart';
import 'package:irspeedy_mac/traffic.dart';
import 'package:irspeedy_mac/views.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(control, null));

  test('binary units are compact and use at most two decimals', () {
    expect(trafficAmount(0), '0 B');
    expect(trafficAmount(1000), '1000 B');
    expect(trafficAmount(1024), '1 KiB');
    expect(trafficAmount(1536), '1.5 KiB');
    expect(trafficAmount(1280 * 1024), '1.25 MiB');
    expect(trafficAmount(10240 << 20), '10 GiB');
    expect(trafficAmount(1 << 60), '1 EiB');
  });

  Widget window(Widget child) => MaterialApp(
    locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: desktopTheme(Brightness.dark),
    home: Scaffold(body: Center(child: SizedBox(width: 424, height: 532, child: child))),
  );

  testWidgets('wordmark no longer opens account popup', (tester) async {
    final link = Connection();
    addTearDown(link.dispose);
    await tester.pumpWidget(window(DashboardHeader(
        link: link, busy: false, onLogout: () {}, onRefresh: () {}, onSettings: () {})));
    await tester.tap(find.text('IRSPEEDY'));
    await tester.pumpAndSettle();
    expect(find.text('حساب کاربری'), findsNothing);
    expect(find.byTooltip('حساب کاربری'), findsNothing);
    expect(find.byTooltip('خروج از حساب'), findsOneWidget);
  });

  testWidgets('drawer accepts latest counts after motion, reverses and handles Escape', (tester) async {
    const channel = MethodChannel('com.irspeedy.client.mac/usage');
    final events = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async { events.add(call.method); return null; });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tester.view.physicalSize = const Size(880, 1096);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(const TrafficWindow());
    await tester.pumpAndSettle();
    void send(String method, [Object? data]) {
      unawaited(messenger.handlePlatformMessage(channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, data)), (_) {}));
    }
    void frame(String app) => send('update', {
      'rows': '{"$app":[1,2]}', 'status': 'ثبت مصرف فعال است', 'theme': 'dark', 'since': 1800000000000,
    });
    frame('First');
    send('show');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    frame('Middle');
    frame('Last');
    await tester.pump();
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Middle'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Last'), findsOneWidget);
    await tester.tap(find.byTooltip('ریست آمار مصرف'));
    await tester.pumpAndSettle();
    send('escape');
    await tester.pumpAndSettle();
    expect(find.text('ریست آمار'), findsNothing);
    expect(events, ['ready']);
    send('escape');
    await tester.pump();
    expect(events.last, 'close');
    send('hide', false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 55));
    send('show');
    await tester.pumpAndSettle();
    expect(events, isNot(contains('hidden')));
    send('hide', true);
    await tester.pumpAndSettle();
    expect(events.last, 'hidden');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Persian and Latin names align with the app column heading', (tester) async {
    await tester.pumpWidget(window(TrafficPanel(
      totals: const {'curl': (up: 1, down: 8), 'مرورگر': (up: 3, down: 8)},
      status: 'ثبت مصرف فعال است', onReset: () async => true,
    )));
    final center = tester.getCenter(find.byKey(const ValueKey('sort-name'))).dx;
    for (final name in ['curl', 'مرورگر']) {
      final label = find.text(name);
      expect(tester.widget<Text>(label).textAlign, TextAlign.center);
      expect(tester.getCenter(label).dx, closeTo(center, .01));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('sort numeric columns by bytes, keep sorting across updates and confirm reset inline', (tester) async {
    var calls = 0;
    Widget table({int offset = 0}) => window(TrafficPanel(
      status: 'ثبت مصرف فعال است',
      totals: {'B': (up: 1000, down: 0), 'A': (up: 24, down: 1024 + offset)},
      onReset: () async { calls++; return false; },
    ));
    await tester.pumpWidget(table());
    String summary(String column) => tester.widget<Text>(
        find.byKey(ValueKey('summary-$column'))).textSpan!.toPlainText();
    expect(summary('down'), '1 KiB');
    expect(summary('up'), '1 KiB');
    expect(summary('total'), '2 KiB');
    double top(String key) => tester.getTopLeft(find.byKey(ValueKey('traffic-$key'))).dy;
    expect(top('A'), lessThan(top('B')));
    await tester.tap(find.byKey(const ValueKey('sort-up')));
    await tester.pumpAndSettle();
    expect(top('B'), lessThan(top('A')));
    await tester.tap(find.text('A'));
    await tester.pumpWidget(table(offset: 1024));
    expect(top('B'), lessThan(top('A')));
    expect(summary('total'), '3 KiB');
    await tester.tap(find.byKey(const ValueKey('sort-up')));
    await tester.pumpAndSettle();
    expect(top('A'), lessThan(top('B')));
    await tester.tap(find.byTooltip('ریست آمار مصرف'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('انصراف'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.tap(find.byTooltip('ریست آمار مصرف'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ریست آمار'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.textContaining('آمار قبلی حفظ شده است'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('scroll and selection persist through live updates and a long app name fits', (tester) async {
    final names = [for (var i = 0; i < 80; i++) 'Application ' * 4 + '$i'];
    Future<void> render(int delta) => tester.pumpWidget(window(TrafficPanel(
        totals: {for (final key in names) key: (up: 1 << 30, down: delta)},
        status: 'ثبت مصرف فعال است', onReset: () async => true)));
    await render(12);
    final list = find.byType(ListView);
    await tester.drag(list, const Offset(0, -235));
    await tester.pumpAndSettle();
    double position() => tester.widget<ListView>(list).controller!.offset;
    final y = position();
    expect(y, greaterThan(0));
    await render(24);
    expect(position(), y);
    expect(tester.takeException(), isNull);
  });

  test('invalid counter payloads cannot authorize reset', () {
    final history = AppUsage();
    expect(history.read('[]'), false);
    expect(history.read('{"Mail":[1,-2]}'), false);
    expect(history.read('{"Mail":[1,2]}'), true);
  });

  for (final success in [true, false]) {
    testWidgets('reset transaction preserves new bytes while save succeeds=$success', (tester) async {
      final result = Completer<bool>();
      final link = Connection();
      addTearDown(link.dispose);
      const server = ServerPool(id: 'a', title: 'DE', country: 'DE', links: ['de1']);
      var step = 0;
      final resets = <Object?>[];
      final actions = <String>[];
      messenger.setMockMethodCallHandler(control, (call) async {
        actions.add(call.method);
        if (call.method == 'traffic') {
          step++;
          final row = step == 2 ? '[]' : '{"Mail":[$step,${step * 10}]}';
          return 'STATS 30 30 0 0\nAPPS $row';
        }
        if (call.method == 'resetCounters') {
          resets.add(call.arguments);
          return result.future;
        }
        return true;
      });
      await link.start([server], server, Mode.tunnel);
      await tester.pump(const Duration(seconds: 1));
      expect(link.phase, Phase.connected, reason: actions.toString());
      expect(link.apps.totals['Mail']?.down, 10, reason: actions.toString());
      final reset = link.resetUsage();
      await tester.pump(const Duration(seconds: 1));
      expect(step, 2);
      expect(resets, isEmpty);
      expect(link.apps.totals['Mail']?.down, 10);
      await tester.pump(const Duration(seconds: 1));
      expect(step, 3);
      expect(resets, ['{}'], reason: '$actions ${link.usageStatus} ${link.apps.save()}');
      await tester.pump(const Duration(seconds: 1));
      result.complete(success);
      await tester.pump();
      expect(await reset, success);
      expect(link.apps.totals['Mail']?.down, success ? 10 : 40);
      expect(link.phase, Phase.connected);
      await link.stop();
      expect(link.apps.totals['Mail']?.down, success ? 20 : 50);
    });
  }
}
