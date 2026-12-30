import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/appearance.dart';
import 'package:irspeedy_mac/connected.dart';
import 'package:irspeedy_mac/connection.dart';

class _Session extends Connection {
  int stops = 0;
  @override
  bool get automatic => false;

  @override
  Future<void> stop() async {
    stops++;
    phase = Phase.idle;
  }
}

const _pool = ServerPool(id: 'de', title: 'Germany 1', country: 'DE', links: ['link']);

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('connection state and controls fit a compact $brightness window', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 610);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final link = _Session()..phase = Phase.starting;
      addTearDown(link.dispose);
      final actions = <String>[];
      final account = AccountSession(username: '', plan: '', pools: const [_pool],
          serverTime: DateTime.utc(2030), expiresAt: DateTime.utc(2030, 1, 10), clock: Stopwatch());
      Future<void> render() => tester.pumpWidget(MaterialApp(
        theme: desktopTheme(brightness),
        home: MediaQuery(data: const MediaQueryData(disableAnimations: true),
          child: Directionality(textDirection: TextDirection.rtl, child: Scaffold(
            body: Padding(padding: const EdgeInsets.only(top: 56),
              child: ConnectedView(link: link, account: account, busy: false, notice: null,
                onTimeZone: () => actions.add('time'),
                onServices: () => actions.add('test'),
                onSharing: () => actions.add('share'),
                onUsage: () => actions.add('usage'),
              )),
          ))),
      ));
      await render();
      expect(find.text('در حال اتصال…'), findsOneWidget);
      expect(find.text('قطع اتصال'), findsNothing);
      await tester.tap(find.text('لغو اتصال'));
      expect(link.stops, 1);
      link..phase = Phase.reconnecting..online = false;
      await render();
      expect(find.text('در انتظار اینترنت'), findsOneWidget);
      link..online = true..active = _pool..phase = Phase.connected;
      link.exit.zone = 'Europe/Berlin';
      await render();
      expect(find.textContaining('میلی‌ثانیه'), findsNothing);
      await link.catalog.check(const [_pool], (_) async => 147);
      await render();
      await tester.pumpAndSettle();
      expect(find.textContaining('۱۴۷ میلی‌ثانیه'), findsOneWidget);
      expect(find.text('۹ روز'), findsOneWidget);
      expect(find.text(jalaliTehran(account.expiresAt!)), findsOneWidget);
      await tester.tap(find.byTooltip('هماهنگی ساعت با Europe/Berlin'));
      await tester.tap(find.byTooltip('آمار مصرف برنامه‌ها'));
      await tester.tap(find.byKey(const ValueKey('connection-tools')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('بررسی دسترسی'));
      await tester.pumpAndSettle();
      expect(actions, ['time', 'usage', 'test']);
      await tester.tap(find.text('قطع اتصال'));
      expect(link.stops, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
