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
import 'package:irspeedy_mac/settings.dart';
import 'package:irspeedy_mac/views.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('capture production controls and recorded native app totals', (tester) async {
    final link = Connection();
    addTearDown(link.dispose);
    final root = GlobalKey();
    tester.view.devicePixelRatio = 2;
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
    Widget wrap(Widget child) => RepaintBoundary(key: root, child: child);
    Widget window(Widget child) => wrap(MaterialApp(
      debugShowCheckedModeBanner: false, locale: const Locale('fa'),
      supportedLocales: const [Locale('fa')], localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: desktopTheme(Brightness.dark), home: child));
    Future<void> record(String name) async {
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final boundary = root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('captures/$name.png').writeAsBytes(data.buffer.asUint8List());
        image.dispose();
      });
    }
    tester.view.physicalSize = const Size(840,112);
    await tester.pumpWidget(window(Scaffold(body: WindowBackground(child: DashboardHeader(
        link: link, busy: false, onLogout: () {}, onRefresh: () {}, onSettings: () {})))));
    await tester.runAsync(() => precacheImage(const AssetImage('branding/AppIcon.png'), tester.element(find.byType(WindowHeader))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('IRSPEEDY'));
    await tester.pumpAndSettle();
    expect(find.text('حساب کاربری'),findsNothing);
    await record('IRSPEEDY-Header');
    tester.view.physicalSize = const Size(840,1400);
    await tester.pumpWidget(window(NetworkSettings(link: link)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-methods')));
    await tester.pumpAndSettle();
    expect(find.text('پروکسی‌فایر'), findsNothing);
    expect(find.text('اتصال مجدد خودکار'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('mode-proxy')));
    await record('IRSPEEDY-Methods');
    const channel = MethodChannel('com.irspeedy.client.mac/usage');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> send(String name, [Object? data]) async {
      await messenger.handlePlatformMessage(channel.name,
        channel.codec.encodeMethodCall(MethodCall(name, data)), (result) {});
    }
    tester.view.physicalSize = const Size(880,1096);
    await tester.pumpWidget(wrap(const TrafficWindow()));
    await tester.pumpAndSettle();
    // Exact APPS frame from the local macOS transfer test in workflow run 52996202591.
    const counters = r'{"Python":[87,9627],"curl":[106,895342],"perl":[63,944],"ruby":[150,181680]}';
    await send('update',{'rows':counters,'theme':'dark','status':link.usageStatus});
    final showing = send('show');
    await tester.pumpAndSettle();
    await showing;
    expect(find.text('curl'), findsOneWidget);
    await record('IRSPEEDY-App-Usage');
    await tester.tap(find.byTooltip('ریست آمار مصرف'));
    await record('IRSPEEDY-Reset');
  });
}
