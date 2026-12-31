import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/policy.dart';
import 'package:irspeedy_mac/settings.dart';
import 'package:irspeedy_mac/settings_chrome.dart';

class _LocalSession extends Connection {
  int disabled = 0;
  @override
  Future<bool> liveShare(Sharing? next) async {
    if (next != null) return false;
    disabled++;
    sharing = null;
    notifyListeners();
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(control, null));

  Widget window(Widget child) => MaterialApp(
    locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData.dark(), home: child,
  );

  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('settings menu only controls appearance and password remains separate', (tester) async {
    final link = Connection();
    addTearDown(link.dispose);
    final taps = <String>[];
    await tester.pumpWidget(window(NetworkSettings(link: link,
      onPassword: () => taps.add('password'))));
    await tapKey(tester, 'settings-more');
    for (final title in ['ظاهر برنامه', 'هماهنگ با مک', 'تیره', 'روشن']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('تمدید اشتراک'), findsNothing);
    expect(find.text('نگهداری و به‌روزرسانی'), findsNothing);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.text('به‌روزرسانی'), findsNothing);
    expect(find.text('بررسی نسخهٔ جدید'), findsNothing);
    expect(find.text('گزارش خودکار خطا'), findsNothing);
    await tapKey(tester, 'settings-password');
    expect(taps, ['password']);
  });

  testWidgets('method rows stay together on compact and tall windows', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 700);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final link = Connection();
    addTearDown(link.dispose);
    await tester.pumpWidget(window(NetworkSettings(link: link)));
    await tapKey(tester, 'settings-methods');
    for (final height in [700.0, 610.0, 820.0]) {
      tester.view.physicalSize = Size(420, height);
      await tester.pumpAndSettle();
      final rows = [
        for (final key in ['mode-tunnel', 'mode-proxy', 'settings-dns', 'settings-split', 'settings-routes'])
          tester.getRect(find.byKey(ValueKey(key))),
      ];
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i].top - rows[i - 1].bottom, closeTo(1, .01));
      }
      final save = tester.getTopLeft(find.byKey(const ValueKey('settings-save')));
      expect(save.dy - rows.last.bottom, closeTo(12, .01));
      expect(find.text('غیرفعال'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('content determines window height and closing restores the dashboard', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 700);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final link = Connection();
    addTearDown(link.dispose);
    final heights = <int>[];
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applications') return ['/Applications/Example.app'];
      if (call.method == 'settingsHeight') heights.add(call.arguments as int);
      return null;
    });
    await tester.pumpWidget(SettingsWindow(child: window(Builder(builder: (context) => Scaffold(
      body: TextButton(key: const ValueKey('open'),
        onPressed: () => Navigator.push<bool>(context,
          MaterialPageRoute(builder: (_) => NetworkSettings(link: link))),
        child: const Text('open')),
    )))));
    Future<int> fit() async {
      final height = heights.last;
      tester.view.physicalSize = Size(420, height.toDouble());
      await tester.pumpAndSettle();
      final bottom = tester.getBottomLeft(find.byKey(const ValueKey('settings-save'))).dy;
      expect(height - bottom, closeTo(14, 1));
      expect(tester.takeException(), isNull);
      return height;
    }
    await tapKey(tester, 'open');
    final settings = await fit();
    expect(settings, lessThan(610));
    await tapKey(tester, 'settings-methods');
    final methods = await fit();
    expect(methods, lessThan(610));
    await tapKey(tester, 'settings-split');
    final picker = await fit();
    expect(find.text('Example'), findsOneWidget);
    await tapKey(tester, 'split-enable');
    expect(await fit(), picker);
    await tapKey(tester, 'settings-save');
    expect(await fit(), greaterThan(picker));
    await tapKey(tester, 'settings-close');
    expect(await fit(), methods);
    await tapKey(tester, 'settings-close');
    expect(await fit(), settings);
    await tapKey(tester, 'settings-shield');
    expect(await fit(), greaterThan(settings));
    await tapKey(tester, 'settings-close');
    expect(await fit(), settings);
    await tapKey(tester, 'settings-close');
    expect(heights.last, 0);
    expect(heights.where((height) => height == 0), hasLength(1));
  });

  testWidgets('split shows installed apps but locks changes until enabled', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 700);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final link = Connection();
    addTearDown(link.dispose);
    final calls = <String>[];
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applicationIcon') return null;
      calls.add(call.method);
      if (call.method == 'applications') return ['/Applications/Example.app'];
      return null;
    });
    await tester.pumpWidget(window(NetworkSettings(link: link)));
    await tapKey(tester, 'settings-methods');
    await tapKey(tester, 'settings-split');
    final more = find.byKey(const ValueKey('split-more'));
    void checkLock() {
      expect(find.text('Example'), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
      expect(tester.widget<PopupMenuButton<String>>(more).enabled, isFalse);
      for (final label in ['انتخاب همه', 'لغو انتخاب همه', 'افزودن برنامه']) {
        final button = find.ancestor(of: find.text(label),
          matching: find.byWidgetPredicate((w) => w is TextButton));
        expect(tester.widget<TextButton>(button).onPressed, isNull);
      }
    }
    checkLock();
    await tester.tap(find.text('Example'));
    await tester.pumpAndSettle();
    expect(find.textContaining('۰ از ۱۲۸'), findsOneWidget);
    await tapKey(tester, 'split-enable');
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
    await tapKey(tester, 'split-more');
    expect(find.text('تازه‌سازی فهرست'), findsNothing);
    expect(find.text('افزودن فایل اجرایی'), findsOneWidget);
    expect(find.text('افزودن پوشه'), findsOneWidget);
    await tester.tapAt(const Offset(210, 30));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Example'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'absent');
    await tester.pumpAndSettle();
    await tapKey(tester, 'split-enable');
    checkLock();
    expect(find.textContaining('۱ از ۱۲۸'), findsOneWidget);
    await tapKey(tester, 'settings-close');
    await tapKey(tester, 'settings-split');
    expect(calls, ['applications', 'applications']);
    expect(find.textContaining('۰ از ۱۲۸'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('split loads icons lazily and reuses them by path and display scale', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(840, 1400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final link = Connection();
    addTearDown(link.dispose);
    final paths = List.generate(120, (i) => '/Applications/Browser${i.toString().padLeft(3, '0')}.app');
    final requests = <(String, int)>[];
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applications') return paths;
      if (call.method == 'applicationIcon') {
        final args = call.arguments as Map;
        requests.add((args['path'] as String, args['pixels'] as int));
      }
      return null;
    });
    await tester.pumpWidget(window(NetworkSettings(link: link)));
    await tapKey(tester, 'settings-methods');
    expect(requests, isEmpty);
    await tapKey(tester, 'settings-split');
    expect(requests.first, (paths.first, 72));
    expect(requests.length, lessThan(paths.length));
    expect(requests.toSet(), hasLength(requests.length));
    expect(find.byIcon(Icons.apps), findsWidgets);
    await tapKey(tester, 'split-enable');
    await tester.enterText(find.byType(TextField), 'browser119');
    await tester.pumpAndSettle();
    expect(requests.last, (paths.last, 72));
    final count = requests.length;
    await tester.enterText(find.byType(TextField), 'browser000');
    await tester.pumpAndSettle();
    expect(requests, hasLength(count));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 700);
    await tester.pumpAndSettle();
    expect(requests.last, (paths.first, 36));
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(840, 1400);
    await tester.pumpAndSettle();
    expect(requests, hasLength(count + 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing icons leave app and executable rows usable', (tester) async {
    final link = Connection();
    addTearDown(link.dispose);
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applications') return ['/Applications/Removed.app', '/usr/bin/tool'];
      if (call.method == 'applicationIcon') throw StateError('unavailable icon');
      return null;
    });
    await tester.pumpWidget(window(NetworkSettings(link: link)));
    await tapKey(tester, 'settings-methods');
    await tapKey(tester, 'settings-split');
    await tapKey(tester, 'split-enable');
    expect(find.byIcon(Icons.apps), findsOneWidget);
    expect(find.byIcon(Icons.insert_drive_file_outlined), findsOneWidget);
    await tester.ensureVisible(find.text('tool'));
    await tester.tap(find.text('tool'));
    await tester.pumpAndSettle();
    expect(find.textContaining('۱ از ۱۲۸'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('split picker bulk operations preserve hidden choices and reject overflow', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 610);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final link = Connection();
    addTearDown(link.dispose);
    final paths = List.generate(129, (i) => '/Applications/Item$i.app');
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applications') return paths;
      if (call.method == 'applicationIcon') return null;
      throw StateError(call.method);
    });
    await tester.pumpWidget(window(NetworkSettings(link: link)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tapKey(tester, 'settings-methods');
    expect(find.text('پروکسی‌فایر'), findsNothing);
    expect(find.text('اتصال مجدد خودکار'), findsNothing);
    await tapKey(tester, 'settings-split');
    await tapKey(tester, 'split-enable');
    expect(find.text('۱۲۹ مورد'), findsOneWidget);
    expect(find.text('Item0'), findsOneWidget);
    for (final label in ['انتخاب همه', 'لغو انتخاب همه']) {
      final text = tester.element(find.text(label));
      expect(DefaultTextStyle.of(text).style.fontFamily, 'Vazirmatn');
    }
    await tester.tap(find.text('انتخاب همه'));
    await tester.pumpAndSettle();
    expect(find.textContaining('حداکثر ۱۲۸'), findsOneWidget);
    expect(find.textContaining('۰ از ۱۲۸'), findsOneWidget);
    await tester.tap(find.text('Item0'));
    await tester.enterText(find.byType(TextField), 'Item128');
    await tester.pumpAndSettle();
    await tester.tap(find.text('انتخاب همه'));
    await tester.pumpAndSettle();
    expect(find.textContaining('۲ از ۱۲۸'), findsOneWidget);
    await tester.tap(find.text('لغو انتخاب همه'));
    await tester.pumpAndSettle();
    expect(find.textContaining('۱ از ۱۲۸'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-save')));
    await tester.pumpAndSettle();
    expect(find.text('تقسیم تونل روشن است'), findsOneWidget);
    expect(find.text('فعال'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('live LAN requests one QR locally and can stop without stopping the VPN', (tester) async {
    final lan = Sharing(const LocalNetwork('en0', '192.168.3.8', 4), hotspot: false);
    final link = _LocalSession()..phase = Phase.connected..sharing = lan;
    addTearDown(link.dispose);
    final requests = <Object?>[];
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'qr') requests.add(call.arguments);
      return null;
    });
    await tester.pumpWidget(window(Builder(builder: (context) => Scaffold(
      body: TextButton(onPressed: () => showSharing(context, link), child: const Text('open')),
    ))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(requests, [lan.qr]);
    await tester.tap(find.text('توقف اشتراک'));
    await tester.pumpAndSettle();
    expect(link.disabled, 1);
    expect(link.sharing, isNull);
    expect(link.phase, Phase.connected);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows settings pages keep cancelled edits isolated and confirm compatible methods', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 700);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final link = Connection();
    addTearDown(link.dispose);
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'savePreferences') return true;
      throw StateError(call.method);
    });
    var selected = Mode.tunnel;
    await tester.pumpWidget(window(NetworkSettings(link: link,
        mode: selected, onMode: (value) => selected = value)));
    await tapKey(tester, 'settings-ai');
    await tapKey(tester, 'settings-shield');
    expect(find.byKey(const ValueKey('shield-malware')), findsOneWidget);
    await tapKey(tester, 'shield-phishing');
    await tapKey(tester, 'settings-close');
    expect(link.preferences.shield, isEmpty);
    await tapKey(tester, 'settings-shield');
    await tapKey(tester, 'shield-malware');
    await tapKey(tester, 'settings-save');
    expect(link.preferences.shield, ['malware']);
    expect(link.preferences.smart, isTrue);
    await tapKey(tester, 'settings-methods');
    await tapKey(tester, 'mode-proxy');
    await tapKey(tester, 'settings-save');
    expect(selected, Mode.proxy);
    await tapKey(tester, 'settings-methods');
    await tapKey(tester, 'settings-dns');
    await tapKey(tester, 'mode-proxy');
    expect(find.text('ابتدا DNS هوشمند را خاموش کنید.'), findsOneWidget);
    await tapKey(tester, 'settings-save');
    expect(selected, Mode.tunnel);
    expect(link.preferences.gaming, isTrue);
    expect(link.preferences.split, isFalse);
    expect(link.preferences.shield, ['malware']);
    await tapKey(tester, 'settings-share');
    await tapKey(tester, 'share-hotspot');
    expect(find.text('هات‌اسپات مستقیم'), findsOneWidget);
    expect(link.sharing, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('during a connection only sharing is available and no credentials appear on entry', (tester) async {
    final lan = Sharing(const LocalNetwork('en0', '192.168.3.8', 4), hotspot: false);
    final link = _LocalSession()..phase = Phase.connected..sharing = lan;
    addTearDown(link.dispose);
    await tester.pumpWidget(window(NetworkSettings(link: link, live: true)));
    await tapKey(tester, 'settings-methods');
    expect(find.byKey(const ValueKey('mode-tunnel')), findsNothing);
    await tapKey(tester, 'settings-share');
    expect(find.text('جزئیات اشتراک'), findsOneWidget);
    expect(find.text(lan.password), findsNothing);
    expect(find.text(lan.network.address), findsNothing);
    await tapKey(tester, 'share-hotspot');
    expect(find.text('برای تغییر هات‌اسپات ابتدا اتصال را قطع کنید.'), findsOneWidget);
    expect(link.disabled, 0);
    expect(link.phase, Phase.connected);
    expect(tester.takeException(), isNull);
  });
}
