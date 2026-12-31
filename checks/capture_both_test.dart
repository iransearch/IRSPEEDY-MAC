import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/appearance.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/traffic.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/settings_chrome.dart';
import 'package:irspeedy_mac/views.dart';

// Exercise both production widget trees in one frame. No account login, VPN,
// customer data, or connection to a remote server is used in this test.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('open the usage window from the connected dashboard at 2x', (tester) async {
    final frame = File('geometry.txt').readAsStringSync().trim().split(' ').map(double.parse).toList();
    expect(frame, [860,700,440,0,420,700,0,68,440,548]);
    final root = GlobalKey();
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = Size(2 * frame[0], 2 * frame[1]);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.runAsync(() async {
      final vazir = FontLoader('Vazirmatn');
      for (final weight in ['Regular','Medium','SemiBold','Bold','ExtraBold']) {
        final bytes = await File('branding/Vazirmatn-$weight.ttf').readAsBytes();
        vazir.addFont(Future.value(ByteData.sublistView(bytes)));
      }
      await vazir.load();
      final icons = FontLoader('MaterialIcons');
      final font = await File(Platform.environment['ICON_FONT']!).readAsBytes();
      icons.addFont(Future.value(ByteData.sublistView(font)));
      await icons.load();
    });
    const channel = MethodChannel('com.irspeedy.client.mac/usage');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> send(String name, [Object? data]) async {
      await messenger.handlePlatformMessage(channel.name,
        channel.codec.encodeMethodCall(MethodCall(name, data)), (result) {});
    }

    Widget surface(int i, Widget child) => Positioned(
      left: frame[i], top: frame[i+1], width: frame[i+2], height: frame[i+3],
      child: MediaQuery(data: MediaQueryData(
        size: Size(frame[i+2], frame[i+3]), devicePixelRatio: 2), child: child));
    Widget combined(Widget main) => RepaintBoundary(key: root,
      child: Stack(textDirection: TextDirection.ltr, children: [
        surface(2, main), surface(6, const TrafficWindow()),
      ]));

    // Use the existing connected-widget test case and the exact local macOS
    // APPS record from run 52996202591, job 164090794628.
    const pool = ServerPool(id: 'de', title: 'Germany 1', country: 'DE', links: ['link']);
    final account = AccountSession(username: '', plan: '', pools: const [pool],
        serverTime: DateTime.utc(2030), expiresAt: DateTime.utc(2030, 1, 10), clock: Stopwatch());
    const counters = r'{"Python":[87,9627],"curl":[106,895342],"perl":[63,944],"ruby":[150,181680]}';
    final link = Connection();
    var toggles = 0;
    messenger.setMockMethodCallHandler(control, (call) async {
      switch (call.method) {
        case 'traffic': return 'STATS 0 0 0 0\nAPPS $counters';
        case 'toggleUsage': toggles++; return null;
        case 'start':
        case 'stop':
        case 'saveCounters': return true;
        default: throw StateError('Unexpected platform call: ${call.method}');
      }
    });
    try {
      await link.catalog.check(const [pool], (_) async => 147);
      await link.start(const [pool], pool, Mode.tunnel);
      expect(link.phase, Phase.connected);
      link.exit..requested = true..zone = 'Europe/Berlin';
      final main = MaterialApp(
        title: 'IRSPEEDY', debugShowCheckedModeBanner: false,
        locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        themeMode: ThemeMode.dark, theme: desktopTheme(Brightness.light),
        darkTheme: desktopTheme(Brightness.dark),
        builder: (_, child) => SettingsWindow(child: child!),
        home: Dashboard(account: account, link: link, busy: false,
          notice: null, onLogout: () {}, onRefresh: () async {}));
      await tester.pumpWidget(combined(main));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(link.apps.save(), counters);
      expect(find.text('قطع اتصال'), findsOneWidget);
      await tester.tap(find.byTooltip('آمار مصرف برنامه‌ها'));
      await tester.pump();
      expect(toggles, 1);
      await send('update', {'rows': link.apps.save(), 'theme': 'dark', 'status': link.usageStatus});
      final showing = send('show');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await showing;
      await tester.pump();
      for (var i = 0; i < 100; ++i) {
        final images = tester.widgetList<RawImage>(find.byType(RawImage)).toList();
        if (images.length >= 6 && images.every((x) => x.image != null)) break;
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 35));
      }
      await tester.pump(const Duration(milliseconds: 360));
      expect(tester.takeException(), isNull);
      final images = tester.widgetList<RawImage>(find.byType(RawImage)).toList();
      print('Decoded images: ${images.where((x) => x.image != null).length} / ${images.length}');
      expect(images.length, greaterThanOrEqualTo(6));
      expect(images.every((x) => x.image != null), isTrue);
      for (final name in ['curl', 'ruby', 'Python', 'perl', 'مصرف برنامه‌ها', 'قطع اتصال', 'v1.2.16']) {
        expect(find.text(name), findsOneWidget);
      }
      expect(find.textContaining(RegExp(r'\b\d{1,3}(\.\d{1,3}){3}\b')), findsNothing);
      final dashboard = tester.getRect(find.byType(Dashboard));
      final traffic = tester.getRect(find.byType(TrafficPanel));
      expect(dashboard, const Rect.fromLTWH(440, 0, 420, 700));
      expect(traffic, const Rect.fromLTWH(8, 76, 424, 532));
      expect(dashboard.overlaps(traffic), isFalse);
      for (final label in ['قطع اتصال', 'اعتبار باقی‌مانده', 'آی‌پی دریافتی کاربر', 'IRSPEEDY']) {
        expect(dashboard.contains(tester.getCenter(find.text(label))), isTrue);
      }
      print('Measured windows: $dashboard and $traffic');
      final rootBox = root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final label = find.text('اعتبار باقی‌مانده');
      final parentCards = find.ancestor(of: label, matching: find.byType(Container));
      final card = parentCards.evaluate().map((e) {
        final box = e.findRenderObject()! as RenderBox;
        return box.localToGlobal(Offset.zero) & box.size;
      }).firstWhere((r) => (r.width - 376).abs() < .01 && r.height > 100 && r.height < 130);
      final crop = card.inflate(6);
      expect(dashboard.contains(crop.topLeft) && dashboard.contains(crop.bottomRight), isTrue);
      final layer = rootBox.debugLayer! as OffsetLayer;
      print('Connection details: $card');
      await tester.runAsync(() async {
        final details = await layer.toImage(crop, pixelRatio: 2);
        final detailPNG = (await details.toByteData(format: ui.ImageByteFormat.png))!;
        await File('captures/IRSPEEDY-1.2.16-Connection-Details-2x.png').writeAsBytes(detailPNG.buffer.asUint8List());
        details.dispose();
        final image = await rootBox.toImage(pixelRatio: 2);
        expect(image.width, 1720);
        expect(image.height, 1400);
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('captures/IRSPEEDY-1.2.16-Connection-Usage-2x.png').writeAsBytes(data.buffer.asUint8List());
        image.dispose();
      });
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await link.stop();
      link.dispose();
      messenger.setMockMethodCallHandler(control, null);
    }
  });
}
