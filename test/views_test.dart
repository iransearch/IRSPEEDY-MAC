import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/appearance.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/core.dart';
import 'package:irspeedy_mac/views.dart';

class _LocalCore extends ThroneCore {
  _LocalCore() : super(onUnexpectedExit: () {});

  final calls = <String>[];
  @override
  Future<int?> test(String link) async {
    calls.add(link);
    return 125;
  }
}

class _LocalConnection extends Connection {
  _LocalConnection() { core = _LocalCore(); }
  List<String> get calls => (core as _LocalCore).calls;

  @override
  Future<void> start(List<ServerPool> choices, ServerPool? manual, Mode selected) async {
    active = manual ?? catalog.fastest(choices);
    mode = selected;
    phase = Phase.connected;
    notifyListeners();
  }

  @override
  Future<void> recover() async {}

  @override
  Future<void> stop() async {
    active = null;
    phase = Phase.idle;
    notifyListeners();
  }
}

class _UnavailableService extends _LocalConnection {
  @override
  bool get canTryTemporaryProxy => true;
}

const _pools = [
  ServerPool(id: 'a', country: 'DE', title: 'Germany 02', links: ['a']),
  ServerPool(id: 'b', country: 'TR', title: 'Turkey', links: ['b']),
  ServerPool(id: 'c', country: 'NL', title: 'Netherlands', links: ['c'], residential: true),
];

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('fa'),
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  supportedLocales: const [Locale('fa')],
  builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
  home: child,
);

void _size(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

Future<void> _proxy(WidgetTester tester) async {
  for (final key in ['open-settings', 'settings-methods', 'mode-proxy', 'settings-save', 'settings-close']) {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets('a temporary launch asks before connecting and leaves system proxy available', (tester) async {
    _size(tester, const Size(420, 610));
    final link = _LocalConnection()
      ..needsInstallation = true
      ..message = Connection.installationMessage;
    addTearDown(link.dispose);
    final methods = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(control, (call) async {
      methods.add(call.method);
      return call.method == 'installApplication' ? 'manual' : true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(control, null));
    await tester.pumpWidget(_app(Dashboard(
      account: AccountSession(username: 'demo', plan: 'PLUS+', pools: _pools),
      link: link, busy: false, notice: null, onLogout: () {}, onRefresh: () async {},
    )));
    await tester.pumpAndSettle();
    expect(find.text(Connection.installationMessage), findsOneWidget);
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    await tap('اتصال');
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tap('فعلاً نه');
    expect(methods, isEmpty);
    expect(link.phase, Phase.idle);
    await tap('اتصال');
    await tap('نصب و اجرا');
    expect(methods, ['installApplication']);
    expect(link.phase, Phase.idle);
    await tap('باز کردن Applications');
    await _proxy(tester);
    expect(find.text(Connection.installationMessage), findsNothing);
    await tap('اتصال');
    expect(link.phase, Phase.connected);
    expect(link.mode, Mode.proxy);
    expect(methods, ['installApplication', 'openApplications', 'savePreferences']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('installation is single-flight, rejects unsafe copies and only reports a verified launch', (tester) async {
    _size(tester, const Size(420, 610));
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    final pending = Completer<String>();
    messenger.setMockMethodCallHandler(control, (call) async {
      calls.add(call);
      return calls.length == 1 ? await pending.future : 'opened';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(control, null));
    final results = <bool>[];
    await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(body: TextButton(
      onPressed: () async => results.add(await offerInstallation(context)), child: const Text('Open'),
    )))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('نصب و اجرا'));
    await tester.pump();
    expect(calls.single.method, 'installApplication');
    expect(calls.single.arguments, isNull);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    pending.complete('untrusted');
    await tester.pumpAndSettle();
    expect(find.textContaining('نسخهٔ رسمی'), findsOneWidget);
    expect(find.text('باز کردن Applications'), findsNothing);
    await tester.tap(find.text('بستن'));
    await tester.pumpAndSettle();
    expect(results, [false]);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('نصب و اجرا'));
    await tester.pumpAndSettle();
    expect(results, [false, true]);
    expect(calls, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a blocked installed copy can be moved in Finder before a verified retry', (tester) async {
    _size(tester, const Size(420, 610));
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(control, (call) async {
      calls.add(call.method);
      if (call.method == 'openApplications') return true;
      return calls.length == 1 ? 'blockedCopy' : 'opened';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(control, null));
    final results = <bool>[];
    await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(body: TextButton(
      onPressed: () async => results.add(await offerInstallation(context)), child: const Text('Open'),
    )))));
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    await tap('Open');
    await tap('نصب و اجرا');
    expect(find.textContaining('نسخهٔ قبلی'), findsOneWidget);
    await tap('باز کردن Applications');
    expect(results, isEmpty);
    expect(calls, ['installApplication', 'openApplications']);
    await tap('تلاش دوباره');
    expect(calls, ['installApplication', 'openApplications', 'installApplication']);
    expect(results, [true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('login fits minimum window, keeps password private and submits', (tester) async {
    _size(tester, const Size(420, 610));
    final user = TextEditingController();
    final pass = TextEditingController();
    addTearDown(user.dispose);
    addTearDown(pass.dispose);
    var submitted = false;
    var remembered = false;
    await tester.pumpWidget(_app(LoginView(
      username: user, password: pass, busy: false, message: null,
      remember: false, onRemember: (value) => remembered = value, onLogin: () => submitted = true,
    )));
    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.last).obscureText, isTrue);
    await tester.enterText(fields.first, 'demo');
    await tester.enterText(fields.last, 'password');
    await tester.tap(find.byTooltip('نمایش رمز عبور'));
    await tester.pump();
    expect(tester.widget<TextField>(fields.last).obscureText, isFalse);
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.ensureVisible(find.text('ورود'));
    await tester.tap(find.text('ورود'));
    expect(submitted, isTrue);
    expect(remembered, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a temporary proxy requires a separate explicit choice', (tester) async {
    _size(tester, const Size(420, 610));
    final link = _UnavailableService();
    addTearDown(link.dispose);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(control, (call) async => call.method == 'savePreferences');
    addTearDown(() => messenger.setMockMethodCallHandler(control, null));
    await tester.pumpWidget(_app(Dashboard(
      account: AccountSession(username: 'demo', plan: 'PLUS+', pools: _pools),
      link: link, busy: false, notice: null, onLogout: () {}, onRefresh: () async {},
    )));
    await tester.pumpAndSettle();
    final option = find.byKey(const ValueKey('try-temporary-proxy'));
    expect(option, findsNothing);
    await _proxy(tester);
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(link.phase, Phase.idle);
    await tester.tap(find.text('انصراف'));
    await tester.pumpAndSettle();
    expect(link.useTemporaryProxyOnce, isFalse);
    await tester.tap(option);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'اتصال موقت'));
    await tester.pumpAndSettle();
    expect(link.useTemporaryProxyOnce, isTrue);
    expect(link.phase, Phase.connected);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('probe, search, manual selection, proxy, disconnect and logout', (tester) async {
    _size(tester, const Size(420, 610));
    final link = _LocalConnection();
    addTearDown(link.dispose);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(control, (call) async => call.method == 'savePreferences');
    addTearDown(() => messenger.setMockMethodCallHandler(control, null));
    var exits = 0;
    var reloads = 0;
    await tester.pumpWidget(_app(Dashboard(
      account: AccountSession(username: 'demo', plan: 'PLUS+', pools: _pools),
      link: link, busy: false, notice: null, onLogout: () => exits++,
      onRefresh: () async { reloads++; },
    )));
    await tester.pumpAndSettle();
    expect(link.calls, unorderedEquals(['a', 'b']));
    expect(find.text('125 ms'), findsNWidgets(2));
    await tester.tap(find.byTooltip('بررسی مجدد'));
    await tester.pumpAndSettle();
    expect(reloads, 1);
    expect(find.byKey(const ValueKey('smart')), findsOneWidget);
    await tester.tap(find.text('RESIDENTIAL'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('smart')), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(link.calls.last, 'c');
    expect(find.text('ترکیه'), findsNothing);
    await tester.tap(find.text('VPN'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ترکیه');
    await tester.pump();
    final turkeyRow = find.byKey(const ValueKey('b'));
    expect(find.descendant(of: turkeyRow, matching: find.text('ترکیه')), findsOneWidget);
    expect(find.byKey(const ValueKey('a')), findsNothing);
    await tester.tap(turkeyRow);
    await _proxy(tester);
    await tester.pump();
    await tester.tap(find.text('اتصال'));
    await tester.pumpAndSettle();
    expect(link.active?.id, 'b');
    expect(link.mode, Mode.proxy);
    expect(find.text('مدت زمان اتصال'), findsOneWidget);
    await tester.tap(find.text('قطع اتصال'));
    await tester.pumpAndSettle();
    expect(link.phase, Phase.idle);
    await tester.tap(find.byTooltip('خروج از حساب'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('انصراف'));
    await tester.pumpAndSettle();
    expect(exits, 0);
    await tester.tap(find.byTooltip('خروج از حساب'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('خروج'));
    await tester.pumpAndSettle();
    expect(exits, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('expired account never probes or starts a connection', (tester) async {
    _size(tester, const Size(500, 740));
    final link = _LocalConnection();
    addTearDown(link.dispose);
    final expired = AccountSession(
      username: 'demo', plan: 'ECO', pools: _pools.take(2).toList(),
      serverTime: DateTime.utc(2030), expiresAt: DateTime.utc(2029),
    );
    await tester.pumpWidget(_app(Dashboard(
      account: expired, link: link, notice: null, busy: false,
      onRefresh: () async {}, onLogout: () {},
    )));
    await tester.pumpAndSettle();
    expect(link.calls, isEmpty);
    expect(find.text('RESIDENTIAL'), findsOneWidget);
    await tester.tap(find.text('RESIDENTIAL'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('smart')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final brightness in Brightness.values) {
    testWidgets('Windows layout, $brightness, replaces the server list while connected', (tester) async {
      _size(tester, const Size(968, 716));
      final link = _LocalConnection();
      addTearDown(link.dispose);
      await tester.pumpWidget(_app(Theme(data: desktopTheme(brightness), child: Dashboard(
        account: AccountSession(username: 'demo', plan: 'PLUS+', pools: _pools),
        link: link, busy: false, notice: null, onLogout: () {}, onRefresh: () async {},
      ))));
      await tester.pumpAndSettle();
      expect(find.text('VPN'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('b')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('تنظیمات اتصال'), findsOneWidget);
      await tester.tap(find.text('اتصال'));
      await tester.pumpAndSettle();
      expect(find.text('VPN'), findsNothing);
      expect(find.byKey(const ValueKey('connection-tools')), findsOneWidget);
      expect(find.text('آی‌پی دریافتی کاربر'), findsOneWidget);
      await tester.tap(find.text('قطع اتصال'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
