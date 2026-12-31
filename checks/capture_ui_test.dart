import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/appearance.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/maintenance.dart';
import 'package:irspeedy_mac/settings_chrome.dart';
import 'package:irspeedy_mac/settings.dart';


void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('exercise and capture the macOS settings routes', (tester) async {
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
      builder: (_, child) => SettingsWindow(child: child!),
      theme: desktopTheme(Brightness.dark), home: child));
    final apps = File('application-paths.txt').readAsLinesSync()
        .where((p) => p.startsWith('/System/Applications/') || p.startsWith('/Applications/')).toList();
    expect(apps, isNotEmpty);
    int target = 700;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applications') return apps;
      if (call.method == 'settingsHeight') {
        final h = call.arguments as int;
        target = h == 0 ? 700 : h.clamp(180,700).toInt();
        return null;
      }
      throw StateError('Unexpected operation');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(control, null));
    Future<void> settle() async {
      await tester.pumpAndSettle();
      for (int i = 0; i < 3 && tester.view.physicalSize.height != target*2; ++i) {
        tester.view.physicalSize = Size(840, target*2.0);
        await tester.pumpAndSettle();
      }
      expect(tester.view.physicalSize.height, target*2);
      expect(tester.takeException(), isNull);
    }
    Future<void> tap(Finder item) async {
      await tester.tap(item);
      await settle();
    }
    Future<void> click(String key) => tap(find.byKey(ValueKey(key)));
    Future<void> close() => click('settings-close');
    Future<void> record(String name) async {
      await settle();
      if (!name.endsWith('Routes')) expect(find.textContaining(RegExp(r'\b\d{1,3}(\.\d{1,3}){3}\b')), findsNothing);
      print('Recording $name at $target');
      expect(tester.takeException(), isNull);
      final boundary = root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('captures/$name.png').writeAsBytes(data.buffer.asUint8List());
        image.dispose();
      });
    }
    tester.view.physicalSize = const Size(840,1400);
    await tester.pumpWidget(window(Builder(builder: (context) {
      void maintenance(bool edit) {
        showMaintenance(context, passwordOnly: edit, onPassword: (_, __) async {
          throw StateError('No account operations');
        });
      }
      return NetworkSettings(link: link,
        onPassword: () => maintenance(true),
        onMaintenance: () => maintenance(false),
        onRenew: () => throw StateError('No browser operations'));
    })));
    await record('IRSPEEDY-01-Settings');
    await click('settings-methods');
    await click('mode-proxy');
    expect(find.text('غیرفعال'), findsNothing);
    await record('IRSPEEDY-02-Methods');
    await click('settings-split');
    await record('IRSPEEDY-03-Split');
    await click('split-enable');
    await record('IRSPEEDY-04-Apps');
    await click('split-more');
    expect(find.text('افزودن پوشه'), findsOneWidget);
    await record('IRSPEEDY-05-Add');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    await close();
    await click('settings-routes');
    await record('IRSPEEDY-06-Routes');
    await close();
    await close();
    await click('settings-shield');
    await record('IRSPEEDY-07-Shield');
    await close();
    await click('settings-share');
    await record('IRSPEEDY-08-Proxy');
    await click('share-hotspot');
    await record('IRSPEEDY-09-Hotspot');
    await close();
    await click('settings-ai');
    await record('IRSPEEDY-10-AI');
    await click('settings-ai');
    await click('settings-password');
    await record('IRSPEEDY-11-Password');
    await close();
    await click('settings-more');
    await record('IRSPEEDY-12-More');
    await click('settings-maintenance');
    await record('IRSPEEDY-13-Updates');
    await tap(find.text('تغییر رمز'));
    await record('IRSPEEDY-14-Change');
    await close();
    await close();
    await click('settings-more');
    await tap(find.text('ظاهر برنامه'));
    expect(find.text('هماهنگ با مک'), findsOneWidget);
    await record('IRSPEEDY-15-Appearance');
    await tester.tapAt(const Offset(210,30));
    await settle();
    await click('settings-share');
    for (final hot in [true, false]) {
      await click(hot ? 'share-hotspot' : 'share-lan');
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('share-enable')));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await settle();
      final name = hot ? 'IRSPEEDY-16-HotspotOptions' : 'IRSPEEDY-17-ProxyOptions';
      final addresses = find.textContaining(RegExp(r'\b\d{1,3}(\.\d{1,3}){3}\b'));
      if (addresses.evaluate().isEmpty) {
        await record(name);
      } else {
        // Limit capture to the controls above private network details.
        final firstNetwork = find.ancestor(of: addresses.first, matching: find.byType(ListTile));
        final bottom = tester.getTopLeft(firstNetwork).dy.floorToDouble();
        expect(bottom, greaterThan(250));
        final boundary = root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final layer = boundary.debugLayer! as OffsetLayer;
          final image = await layer.toImage(Rect.fromLTWH(0,0,420,bottom), pixelRatio: 2);
          final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          await File('captures/$name.png').writeAsBytes(data.buffer.asUint8List());
          image.dispose();
        });
      }
      await click('share-enable');
    }
    await close();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(target, 700);
  });
}
