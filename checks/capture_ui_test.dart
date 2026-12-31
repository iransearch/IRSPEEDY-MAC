import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/appearance.dart';
import 'package:irspeedy_mac/connection.dart';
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
    expect(apps.length, greaterThan(6));
    var requested = 0;
    final loaded = <String>{};
    int target = 700;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applications') return apps;
      if (call.method == 'applicationIcon') {
        final args = call.arguments as Map;
        final name = args['path'] as String;
        expect(args['pixels'], 72);
        requested++;
        loaded.add(name);
        final id = apps.indexOf(name);
        return File('icons/$id.png').readAsBytesSync();
      }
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
      expect(find.textContaining(RegExp(r'\b\d{1,3}(\.\d{1,3}){3}\b')), findsNothing);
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
    await tester.pumpWidget(window(NetworkSettings(link: link)));
    Future<void> checkLoaded() async {
      for (var i = 0; i < 80; ++i) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await settle();
        final rendered = tester.widgetList<RawImage>(find.byType(RawImage))
            .where((w) => w.image?.width == 72 && w.image?.height == 72).toList();
        if (rendered.length >= 5 && find.byIcon(Icons.apps).evaluate().isEmpty) {
          expect(rendered.every((w) => w.width == 36 && w.height == 36), isTrue);
          return;
        }
      }
      fail('No complete set of 36pt icons backed by native 72px images');
    }
    await click('settings-methods');
    await click('settings-split');
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    await checkLoaded();
    await record('IRSPEEDY-1.2.15-Split-Off');
    final offHeight = target;
    await click('split-enable');
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
    expect(target, offHeight);
    await checkLoaded();
    await record('IRSPEEDY-1.2.15-Split-On');
    final before = requested;
    expect(before, lessThan(apps.length));
    expect(before, loaded.length);
    await close();
    await click('settings-split');
    await checkLoaded();
    expect(requested, before);
    print('Verified Retina icons and cache: $requested requests for ${apps.length} installed apps after reopening');
    await close();
    await close();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(target, 700);
  });
}
