import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/maintenance.dart';
import 'package:irspeedy_mac/updater.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.irspeedy.client.mac/control');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late MacUpdates updates;
  late List<MethodCall> sent;
  late String latest, prepared;

  setUp(() {
    updates = MacUpdates(channel: channel);
    sent = [];
    latest = 'available:1.10.1';
    prepared = 'staged:1.10.1';
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      return switch (call.method) {
        'updateStarted' => 'ok',
        'checkUpdate' => latest,
        'prepareUpdate' => prepared,
        'discardUpdate' || 'installUpdate' => true,
        _ => throw StateError('Unknown platform method'),
      };
    });
  });
  tearDown(() {
    updates.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  List<String> operations() => sent.map((call) => call.method).toList();

  testWidgets('automatic checks run at launch and every 30 minutes, never install', (tester) async {
    final scheduled = MacUpdates(channel: channel);
    try {
      await scheduled.start();
      await scheduled.start();
      expect(scheduled.available, '1.10.1');
      expect(operations(), ['updateStarted', 'checkUpdate']);
      await tester.pump(const Duration(minutes: 29));
      expect(sent.length, 2);
      await tester.pump(const Duration(minutes: 1));
      expect(operations(), ['updateStarted', 'checkUpdate', 'checkUpdate']);
      latest = 'current';
      await scheduled.check();
      expect(scheduled.available, isNull);
      expect(scheduled.status, 'current');
    } finally {
      scheduled.dispose();
    }
    final stopped = sent.length;
    await tester.pump(const Duration(hours: 2));
    expect(sent.length, stopped);
  });

  test('malformed release notifications never start downloads', () async {
    for (final invalid in ['available:latest', 'available:1.2.3-beta', 'available:1.2.3/../']) {
      latest = invalid;
      await updates.check();
      expect(updates.available, isNull);
      final result = await updates.install(canInstall: () => true, confirm: (_) async => true);
      expect(result, 'blocked');
    }
    expect(operations(), everyElement('checkUpdate'));
  });

  test('VPN state is checked before download and after confirmation', () async {
    await updates.check();
    var allowed = false;
    Future<String> attempt() => updates.install(canInstall: () => allowed, confirm: (version) async {
      expect(version, '1.10.1');
      allowed = false;
      return true;
    });
    expect(await attempt(), 'blocked');
    expect(sent.length, 1);
    allowed = true;
    expect(await attempt(), 'blocked');
    expect(operations(), ['checkUpdate', 'prepareUpdate', 'discardUpdate']);
    expect(updates.installing, isFalse);
  });

  test('reject mismatches and erase a cancelled, verified stage', () async {
    await updates.check();
    var prompts = 0;
    Future<String> attempt() => updates.install(canInstall: () => true, confirm: (_) async {
      prompts++;
      return false;
    });
    prepared = 'staged:1.10.2';
    expect(await attempt(), 'rejected');
    expect(prompts, 0);
    expect(operations().last, 'discardUpdate');
    prepared = 'staged:1.10.1';
    expect(await attempt(), 'cancelled');
    expect(prompts, 1);
    expect(operations().last, 'discardUpdate');
    expect(operations(), isNot(contains('installUpdate')));
  });

  test('only an explicitly approved matching release can request quit', () async {
    await updates.check();
    expect(await updates.install(canInstall: () => true, confirm: (_) async => true), 'installing');
    expect(updates.installing, isTrue);
    expect(operations(), ['checkUpdate', 'prepareUpdate', 'installUpdate']);
    expect(sent.last.arguments, '1.10.1');
    await updates.check();
    expect(sent.length, 3);
  });

  Widget dashboard({bool enabled = true}) => MaterialApp(theme: ThemeData.dark(), home: Scaffold(
    body: AutomaticUpdateNotice(updates: updates, enabled: enabled, child: const Text('Dashboard')),
  ));

  testWidgets('automatic offer waits for idle and deferring does not download or repeat', (tester) async {
    Maintenance.canInstall = () => true;
    addTearDown(() => Maintenance.canInstall = null);
    await tester.pumpWidget(dashboard(enabled: false));
    await updates.check();
    await tester.pumpAndSettle();
    expect(find.text('نسخهٔ جدید برنامه'), findsNothing);
    await tester.pumpWidget(dashboard());
    await tester.pumpAndSettle();
    expect(find.text('نسخهٔ جدید برنامه'), findsOneWidget);
    await tester.tap(find.text('بعداً'));
    await tester.pumpAndSettle();
    await updates.check();
    await tester.pumpAndSettle();
    expect(find.text('نسخهٔ جدید برنامه'), findsNothing);
    expect(operations(), ['checkUpdate', 'checkUpdate']);
    latest = 'available:1.10.2';
    await updates.check();
    await tester.pumpAndSettle();
    expect(find.textContaining('1.10.2'), findsOneWidget);
    await tester.tap(find.text('بعداً'));
    await tester.pumpAndSettle();
  });

  testWidgets('settings stay undisturbed when a new release is found', (tester) async {
    Maintenance.canInstall = () => true;
    addTearDown(() => Maintenance.canInstall = null);
    await tester.pumpWidget(dashboard());
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Settings'))));
    await tester.pumpAndSettle();
    await updates.check();
    await tester.pumpAndSettle();
    expect(find.text('نسخهٔ جدید برنامه'), findsNothing);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('نسخهٔ جدید برنامه'), findsOneWidget);
    await tester.tap(find.text('بعداً'));
    await tester.pumpAndSettle();
  });

  testWidgets('unverified downloads never offer installation', (tester) async {
    Maintenance.canInstall = () => true;
    addTearDown(() => Maintenance.canInstall = null);
    prepared = 'rejected';
    await tester.pumpWidget(dashboard());
    await updates.check();
    await tester.pumpAndSettle();
    await tester.tap(find.text('دریافت و بررسی نسخه'));
    await tester.pumpAndSettle();
    expect(operations(), ['checkUpdate', 'prepareUpdate']);
    expect(find.textContaining('اصالت فایل تأیید نشد'), findsOneWidget);
    expect(find.text('نصب و اجرای مجدد'), findsNothing);
  });

  testWidgets('automatic offer requires confirmation before installation', (tester) async {
    tester.view.physicalSize = const Size(420, 610);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    Maintenance.canInstall = () => true;
    addTearDown(() => Maintenance.canInstall = null);
    await tester.pumpWidget(dashboard());
    await updates.check();
    await tester.pumpAndSettle();
    expect(operations(), ['checkUpdate']);
    await tester.tap(find.text('دریافت و بررسی نسخه'));
    await tester.pumpAndSettle();
    expect(find.text('نصب و اجرای مجدد'), findsOneWidget);
    expect(updates.confirming, isTrue);
    expect(updates.busy, isTrue);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(operations(), ['checkUpdate', 'prepareUpdate']);
    await tester.tap(find.text('بعداً'));
    await tester.pumpAndSettle();
    expect(operations().last, 'discardUpdate');
    expect(updates.confirming, isFalse);
    expect(updates.busy, isFalse);
    expect(tester.takeException(), isNull);
  });
}
