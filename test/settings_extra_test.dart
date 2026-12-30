import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/policy.dart';
import 'package:irspeedy_mac/settings.dart';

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

  testWidgets('shortcut opens picker, bulk operations preserve hidden choices and reject overflow', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 610);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final link = Connection();
    addTearDown(link.dispose);
    final paths = List.generate(129, (i) => '/Applications/Item$i.app');
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applications') return paths;
      throw StateError(call.method);
    });
    await tester.pumpWidget(window(NetworkSettings(link: link, pickOnOpen: true)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('۱۲۹ مورد'), findsOneWidget);
    expect(find.text('Item0'), findsOneWidget);
    await tester.tap(find.text('انتخاب همه'));
    await tester.pumpAndSettle();
    expect(find.textContaining('حداکثر ۱۲۸'), findsOneWidget);
    expect(find.textContaining('تأیید  ·  ۰'), findsOneWidget);
    await tester.tap(find.text('Item0'));
    await tester.enterText(find.byType(TextField), 'Item128');
    await tester.pumpAndSettle();
    await tester.tap(find.text('انتخاب همه'));
    await tester.pumpAndSettle();
    expect(find.textContaining('تأیید  ·  ۲'), findsOneWidget);
    await tester.tap(find.text('لغو انتخاب همه'));
    await tester.pumpAndSettle();
    expect(find.textContaining('تأیید  ·  ۱'), findsOneWidget);
    await tester.tap(find.textContaining('تأیید  ·'));
    await tester.pumpAndSettle();
    expect(find.textContaining('انتخاب برنامه‌ها  ·  ۱'), findsOneWidget);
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
}
