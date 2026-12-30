import 'package:flutter/material.dart';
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

const _pools = [
  ServerPool(id: 'a', country: 'DE', title: 'Germany 02', links: ['a']),
  ServerPool(id: 'b', country: 'TR', title: 'Turkey', links: ['b']),
  ServerPool(id: 'c', country: 'NL', title: 'Netherlands', links: ['c'], residential: true),
];

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('fa'),
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  supportedLocales: const [Locale('fa')],
  home: child,
);

void _size(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

void main() {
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

  testWidgets('probe, search, manual selection, proxy, disconnect and logout', (tester) async {
    _size(tester, const Size(420, 610));
    final link = _LocalConnection();
    addTearDown(link.dispose);
    var exits = 0;
    var reloads = 0;
    await tester.pumpWidget(_app(Dashboard(
      account: AccountSession(username: 'demo', plan: 'PLUS+', pools: _pools),
      link: link, busy: false, notice: null, onLogout: () => exits++,
      onRefresh: () async { reloads++; },
    )));
    await tester.pumpAndSettle();
    expect(link.calls, unorderedEquals(['a', 'b']));
    expect(find.text('۱۲۵ ms'), findsNWidgets(2));
    await tester.tap(find.byTooltip('بررسی مجدد'));
    await tester.pumpAndSettle();
    expect(reloads, 1);
    await tester.tap(find.text('آی‌پی خانگی'));
    await tester.pumpAndSettle();
    expect(link.calls.last, 'c');
    expect(find.text('ترکیه'), findsNothing);
    await tester.tap(find.text('سرورهای عادی'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ترکیه');
    await tester.pump();
    final turkeyRow = find.byKey(const ValueKey('b'));
    expect(find.descendant(of: turkeyRow, matching: find.text('ترکیه')), findsOneWidget);
    expect(find.byKey(const ValueKey('a')), findsNothing);
    await tester.tap(turkeyRow);
    await tester.tap(find.text('پروکسی سیستم'));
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
    expect(find.text('آی‌پی خانگی'), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final brightness in Brightness.values) {
    testWidgets('two-pane Mac layout, $brightness, keeps the server list visible while connected', (tester) async {
      _size(tester, const Size(968, 716));
      final link = _LocalConnection();
      addTearDown(link.dispose);
      await tester.pumpWidget(_app(Theme(data: desktopTheme(brightness), child: Dashboard(
        account: AccountSession(username: 'demo', plan: 'PLUS+', pools: _pools),
        link: link, busy: false, notice: null, onLogout: () {}, onRefresh: () async {},
      ))));
      await tester.pumpAndSettle();
      expect(find.text('موقعیت‌ها'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('b')));
      await tester.pumpAndSettle();
      expect(find.textContaining('آنکارا'), findsOneWidget);
      await tester.tap(find.text('اتصال'));
      await tester.pumpAndSettle();
      expect(find.text('موقعیت‌ها'), findsOneWidget);
      expect(find.text('بررسی دسترسی'), findsOneWidget);
      expect(find.text('آی‌پی خروجی'), findsOneWidget);
      await tester.tap(find.text('قطع اتصال'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
