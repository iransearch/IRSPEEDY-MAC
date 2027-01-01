import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/appearance.dart';
import 'package:irspeedy_mac/catalog.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/core.dart';
import 'package:irspeedy_mac/floating.dart';
import 'package:irspeedy_mac/floating_data.dart';
import 'package:irspeedy_mac/policy.dart';
import 'package:irspeedy_mac/views.dart';

const _pipe = MethodChannel('com.irspeedy.client.mac/floating');
const _host = MethodChannel('com.irspeedy.client.mac/widgetHost');
const _rows = [
  ServerPool(id: 'private-id', title: 'Germany 1', country: 'DE', links: ['private-one']),
  ServerPool(id: 'next-id', title: 'Turkey', country: 'TR', links: ['private-two']),
];

class _Core extends ThroneCore {
  _Core() : super(onUnexpectedExit: () {});
  @override
  Future<int?> test(String link) async => link == 'private-one' ? 91 : 78;
}

Future<dynamic> sendWidgetCall(WidgetTester tester, MethodChannel pipe, String name, Object? args) async {
  dynamic result;
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(pipe.name,
      pipe.codec.encodeMethodCall(MethodCall(name, args)), (data) {
        if (data != null) result = pipe.codec.decodeEnvelope(data);
      });
  return result;
}

void main() {
  test('rates use monotonic sample times and reset on stale, lost or reset counters', () {
    final r = FloatingRates();
    r.sample(Traffic.zero, Duration.zero);
    r.sample(Traffic.parse('STATS 300000 2400000 0 0')!, const Duration(milliseconds: 1200));
    r.sample(const Traffic(900000, 9000000, 0, 0), const Duration(milliseconds: 1200));
    expect(r.values()['up'], [.25]);
    expect(r.values()['down'], [2.0]);
    r.sample(Traffic.zero, const Duration(seconds: 2));
    expect(r.values()['down'], isEmpty);
    for (var n = 3; n < 40; n++) {
      r.sample(Traffic(n, n, 0, 0), Duration(seconds: n));
    }
    expect(r.values()['up'], hasLength(25));
    r.sample(const Traffic(42, 42, 0, 0), const Duration(seconds: 49));
    expect(r.values()['down'], isEmpty);
    r.reset();
    r.sample(const Traffic(99999999, 99999999, 0, 0), const Duration(hours: 1));
    expect(r.values()['up'], isEmpty);
  });

  test('only display data leaves the authenticated engine', () async {
    final catalog = ServerCatalog();
    addTearDown(catalog.dispose);
    final pool = _rows.first;
    expect(floatingRow(pool, catalog, 0)['ms'], isNull);
    await catalog.check(_rows, (_) async => 88);
    final row = floatingRow(pool, catalog, 0);
    expect(row['ms'], 88);
    expect(row.toString(), isNot(contains('private')));
    const home = ServerPool(id: 'home', title: 'NL', country: 'NL', links: ['one'], residential: true);
    expect(floatingRow(home, catalog, 0)['enabled'], isFalse);
  });

  testWidgets('only idle widget requests can change country or mode, and only power controls the session', (tester) async {
    tester.view.physicalSize = const Size(840, 1400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    final link = Connection()..core = _Core();
    final account = AccountSession(username: 'private-user', plan: 'ECO', pools: _rows);
    var stopped = 0, started = 0, closed = 0;
    final startGate = Completer<bool>(), stopGate = Completer<bool>();
    Map snapshot = {};
    messenger.setMockMethodCallHandler(_host, (call) async {
      if (call.method == 'open' || call.method == 'update') snapshot = call.arguments as Map;
      if (call.method == 'close') closed++;
      return call.method == 'open' ? true : null;
    });
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'start') { started++; return await startGate.future; }
      if (call.method == 'stop') { stopped++; return stopped == 1 ? await stopGate.future : false; }
      if (call.method == 'traffic') return 'STATS 1234 6789 0 0';
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_host, null);
      messenger.setMockMethodCallHandler(control, null);
      link.dispose();
    });
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: desktopTheme(Brightness.dark),
      home: Dashboard(account: account, link: link, busy: false,
        notice: null, onLogout: () {}, onRefresh: () async {})));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('toggle-floating')));
    await tester.pumpAndSettle();
    Future<dynamic> ask(String name, Object args) async {
      final result = await sendWidgetCall(tester, _host, name, args);
      await tester.pump();
      return result;
    }
    expect(snapshot['phase'], 'idle');
    expect(snapshot['change'], isTrue);
    expect(await ask('picker', true), isTrue);
    expect(snapshot.toString(), isNot(contains('private')));
    expect(snapshot['rows'], hasLength(3));
    Future<dynamic> pick(int index) => ask('select', {'index': index, 'version': snapshot['version']});
    expect(await ask('select', {'index': 0, 'version': -1}), isFalse);
    expect(await pick(5), isFalse);
    expect(await pick(0), isTrue);
    expect(await ask('mode', 'unknown'), isFalse);
    Future<void> expectLocked(Phase phase) async {
      expect(link.phase, phase);
      expect(snapshot['phase'], phase.name);
      expect(snapshot['change'], isFalse);
      // The picker was already open when the session started.
      expect(await pick(1), isFalse);
      expect(await pick(-1), isFalse);
      expect(await ask('mode', 'proxy'), isFalse);
      expect(await ask('picker', true), isFalse);
      expect(snapshot['selected'], 0);
      expect(snapshot['mode'], 'tunnel');
      expect(link.phase, phase);
      expect(started, 1);
      expect(stopped, phase == Phase.stopping ? 1 : 0);
    }
    expect(await ask('power', 'idle'), isTrue);
    await expectLocked(Phase.starting);
    startGate.complete(true);
    await tester.pump(const Duration(milliseconds: 200));
    await expectLocked(Phase.connected);
    expect(link.active, _rows.first);
    expect(await ask('power', 'idle'), isFalse);
    final closing = sendWidgetCall(tester, _host, 'power', 'connected');
    await tester.pump();
    await expectLocked(Phase.stopping);
    stopGate.complete(true);
    await tester.pump();
    expect(await closing, isTrue);
    expect(link.phase, Phase.idle);
    expect(snapshot['change'], isTrue);
    expect(await pick(1), isTrue);
    expect(snapshot['selected'], 1);
    expect(await ask('mode', 'proxy'), isTrue);
    expect(snapshot['mode'], 'proxy');
    expect(await ask('mode', 'tunnel'), isTrue);
    link.preferences = const RoutePreferences(gaming: true);
    expect(await ask('mode', 'proxy'), isFalse);
    expect(link.phase, Phase.idle);
    expect(stopped, 1);
    expect(started, 1);
    expect(await ask('power', 'idle'), isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(link.active, _rows.last);
    expect(await ask('power', 'connected'), isTrue);
    expect(link.message, contains('قطع اتصال تأیید نشد'));
    expect(stopped, 2);
    expect(started, 2);
    expect(link.phase, Phase.idle);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [true, false]) {
    testWidgets('widget controls, charts and 2x layouts with dark = $dark', (tester) async {
      tester.view.physicalSize = const Size(560, 296);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      final data = {
        'phase':'connected', 'seconds':3661, 'mode':'proxy', 'online':true,
        'power':true, 'change':true, 'proxy':true, 'version':3,
        'current':{'code':'DE','title':'آلمان ۱','ms':89},
        'rows':[
          {'index':-1,'title':'انتخاب هوشمند','code':'','enabled':true},
          {'index':0,'title':'آلمان ۱','code':'DE','ms':89,'enabled':true},
          {'index':1,'title':'ترکیه','code':'TR','ms':105,'enabled':true},
        ],
        'up':[.1, .2, .5], 'down':[7.3, 10.1, 8.46],
      };
      messenger.setMockMethodCallHandler(_pipe, (call) async {
        calls.add(call);
        if (call.method == 'ready') return {'data':data, 'options':{'dark':dark}};
        if (call.method == 'layout') {
          final page = call.arguments['page'];
          tester.view.physicalSize = page == 'bubble' ? const Size(152, 152) :
              page == 'compact' ? const Size(560, 296) : const Size(560, 692);
          return null;
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_pipe, null));
      await tester.pumpWidget(const FloatingWindow());
      await tester.pumpAndSettle();
      expect(find.text('۰۱:۰۱:۰۱'), findsOneWidget);
      expect(find.text('Proxy · 89 ms'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('widget-power')));
      await tester.pumpAndSettle();
      expect(calls.last.method, 'power');
      expect(calls.last.arguments, 'connected');
      final server = find.byKey(const ValueKey('widget-server'));
      Future<void> updatePhase(String phase) async {
        // Even a stale change flag must never enable switching outside idle.
        await sendWidgetCall(tester, _pipe, 'update', {...data, 'phase':phase});
        await tester.pumpAndSettle();
      }
      expect(tester.widget<InkWell>(server).onTap, isNull);
      expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
      await tester.tap(server);
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'picker'), isEmpty);
      await updatePhase('idle');
      await tester.tap(server);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'ترک');
      await tester.pumpAndSettle();
      expect(find.text('آلمان ۱'), findsNothing);
      await updatePhase('connected');
      await tester.tap(find.text('ترکیه'));
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'select'), isEmpty);
      await updatePhase('idle');
      await tester.tap(find.text('ترکیه'));
      await tester.pumpAndSettle();
      expect(calls.firstWhere((c) => c.method == 'select').arguments, {'index':1,'version':3});
      await tester.tap(find.byTooltip('تنظیمات ویجت'));
      await tester.pumpAndSettle();
      await updatePhase('connected');
      await tester.tap(find.text('وی‌پی‌ان سراسری'));
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'mode'), isEmpty);
      expect(find.byType(Slider), findsNWidgets(2));
      await tester.tap(find.text('ویجت روی پنجره‌ها'));
      await tester.pumpAndSettle();
      expect(calls.last.arguments['pin'], true);
      await tester.drag(find.byType(Slider).first, const Offset(50, 0));
      await tester.pumpAndSettle();
      expect(calls.last.arguments['opacity'], lessThan(82));
      await tester.drag(find.byType(Slider).last, const Offset(55, 0));
      await tester.pumpAndSettle();
      expect(calls.last.arguments['size'], greaterThan(100));
      await updatePhase('idle');
      await tester.tap(find.text('وی‌پی‌ان سراسری'));
      await tester.pumpAndSettle();
      expect(calls.firstWhere((c) => c.method == 'mode').arguments, 'tunnel');
      await tester.tap(find.byTooltip('جمع کردن ویجت'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('widget-bubble')), findsOneWidget);
      await tester.drag(find.byKey(const ValueKey('widget-bubble')), const Offset(22, 9));
      await tester.pumpAndSettle();
      expect(calls.last.method, 'drag');
      await tester.tap(find.byKey(const ValueKey('widget-bubble')));
      await tester.pumpAndSettle();
      await sendWidgetCall(tester, _pipe, 'update', {...data, 'phase':'idle', 'seconds':0, 'up':[], 'down':[]});
      await tester.pumpAndSettle();
      expect(find.text('۰۰:۰۰:۰۰'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
