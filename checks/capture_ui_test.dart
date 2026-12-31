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
    await tester.pumpWidget(window(Builder(builder: (context) {
      return NetworkSettings(link: link,
        onPassword: () => showPasswordChange(context, (_, __) async {
          throw StateError('No account operations');
        }));
    })));
    await record('IRSPEEDY-1.2.14-01-Settings');
    await click('settings-more');
    expect(find.text('تمدید اشتراک'), findsNothing);
    expect(find.text('نگهداری و به‌روزرسانی'), findsNothing);
    expect(find.text('به‌روزرسانی'), findsNothing);
    expect(find.text('گزارش خودکار خطا'), findsNothing);
    expect(find.text('هماهنگ با مک'), findsOneWidget);
    await record('IRSPEEDY-1.2.14-02-Appearance');
    await tester.tapAt(const Offset(210,30));
    await settle();
    await click('settings-password');
    await record('IRSPEEDY-1.2.14-03-Password');
    await close();
    await click('settings-methods');
    await click('settings-split');
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    await record('IRSPEEDY-1.2.14-04-Split-Off');
    final offHeight = target;
    await click('split-enable');
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
    expect(target, offHeight);
    await record('IRSPEEDY-1.2.14-05-Split-On');
    await click('split-more');
    expect(find.text('افزودن پوشه'), findsOneWidget);
    expect(find.text('تازه‌سازی فهرست'), findsNothing);
    await record('IRSPEEDY-1.2.14-06-Add');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    await close();
    await close();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(target, 700);
  });
}
