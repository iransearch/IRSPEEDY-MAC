import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/core.dart';
import 'package:irspeedy_mac/policy.dart';
import 'package:irspeedy_mac/settings.dart';

const pool = ServerPool(id: 'a', title: 'DE', country: 'DE', links: ['vless://test.invalid:443']);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const selection = RoutePreferences(split: true, smart: true, shield: ['malware'],
      apps: ['/Applications/Example.app'], vpn: ['example.com']);
  test('destinations accept CIDRs and canonical hostnames, reject ambiguous rules', () {
    expect(parseDestinations('EXAMPLE.com\nexample.com,192.0.2.77/24 203.0.113.1 2001:db8::1/64'),
        ['example.com', '192.0.2.0/24', '203.0.113.1/32', '2001:db8::/64']);
    for (final raw in ['example.com/path', '*.test', 'bad..test', '192.168.1.1/0',
        '192.168.1.1/33', 'https://example.com', 'bad', '2001:db8::/129']) {
      expect(() => parseDestinations(raw), throwsFormatException, reason: raw);
    }
    for (final invalid in [
      '{"split":true}', '{"split":true,"apps":["/Test.app"],"gaming":true}',
      '{"direct":["example.com"],"vpn":["EXAMPLE.COM"]}', '{"shield":["bogus"]}',
      '{"apps":["/Applications/../x.app"]}',
    ]) {
      expect(() => RoutePreferences.parse(invalid), throwsFormatException);
    }
  });

  test('limited connection payload separates secrets and excludes them from saved settings', () {
    final prefs = RoutePreferences.parse(selection.save());
    final share = Sharing(const LocalNetwork('en0', '192.168.4.10', 2), hotspot: false);
    final policy = prefs.policy(['vmess://ai'], share);
    final req = jsonDecode(utf8.decode(encodePool(pool.links, policy)));
    expect(req['links'], pool.links);
    expect(req['policy']['ai'], ['vmess://ai']);
    expect(req['policy']['apps'], selection.apps);
    expect(req['policy']['share']['password'], hasLength(20));
    expect(prefs.save(), isNot(contains(share.password)));
    expect(prefs.save(), isNot(contains('vmess://')));
    expect(prefs.save(), isNot(contains('192.168')));
    expect(prefs.policy([], null).containsKey('share'), isFalse);
    expect(const RoutePreferences().policy(['vmess://ai'], null).containsKey('ai'), isFalse);
    expect(() => Sharing(share.network, hotspot: true), throwsFormatException);
    expect(() => Sharing(const LocalNetwork('en0', '8.8.8.8', 2), hotspot: false), throwsFormatException);
    expect(privateAddress(InternetAddress('172.32.0.1')), isFalse);
    final hot = Sharing(const LocalNetwork('bridge100', '192.168.2.1', 42), hotspot: true);
    expect(prefs.policy([], hot)['hotspot'], hot.network.address);
    expect(prefs.policy([], hot).containsKey('share'), isFalse);
  });

  test('traffic records require four non-negative counters', () {
    final record = Traffic.parse('STATS 512 2048 1 4')!;
    expect(record.failures, 1);
    expect(record.hotspotFlows, 4);
    expect(record.plus(record).down, 4096);
    expect(formatBytes(record.down), '۲.۰ KB');
    for (final bad in ['', 'STATS 1 2', 'STATS 1 2 3 -1', 'STATS 1 2 3 4 details']) {
      expect(Traffic.parse(bad), isNull);
    }
  });

  test('logout invalidates pending network sharing changes', () async {
    final connection = Connection();
    final pending = Completer<bool>();
    messenger.setMockMethodCallHandler(control, (_) => pending.future);
    final update = connection.configure(selection,
        Sharing(const LocalNetwork('en0', '192.168.10.2', 2), hotspot: false));
    connection.updateAccount(null);
    pending.complete(true);
    await expectLater(update, throwsStateError);
    expect(connection.sharing, isNull);
    connection.dispose();
    messenger.setMockMethodCallHandler(control, null);
  });

  test('a tunnel-only preference cannot silently turn into proxy mode', () async {
    final connection = Connection()..preferences = selection;
    await connection.start([pool], pool, Mode.proxy);
    expect(connection.phase, Phase.idle);
    expect(connection.message, contains('اتصال کامل'));
    connection.dispose();
  });

  testWidgets('a lost pool recovers once and preserves traffic counters', (tester) async {
    final connection = Connection(interval: const Duration(seconds: 1), delays: const [2]);
    int starts = 0, polls = 0;
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'start') starts++;
      if (call.method == 'traffic') return ++polls == 2 ? '' : 'STATS 10 5 0 0';
      return true;
    });
    try {
      await connection.start([pool], pool, Mode.tunnel);
      await tester.pump(const Duration(seconds: 1));
      expect(connection.traffic.up, 10);
      await tester.pump(const Duration(seconds: 1));
      expect(connection.phase, Phase.reconnecting);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 1));
      expect(connection.phase, Phase.connected);
      expect(connection.traffic.up, 20);
      expect(starts, 2);
    } finally {
      await connection.stop();
      connection.dispose();
      messenger.setMockMethodCallHandler(control, null);
    }
  });

  testWidgets('manual stop cancels a scheduled reconnect', (tester) async {
    final connection = Connection();
    var starts = 0;
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'start') starts++;
      if (call.method == 'traffic') return '';
      return true;
    });
    await connection.start([pool], pool, Mode.tunnel);
    await tester.pump(const Duration(seconds: 2));
    expect(connection.phase, Phase.reconnecting);
    await connection.stop();
    await tester.pump(const Duration(minutes: 2));
    expect(starts, 1);
    expect(connection.phase, Phase.idle);
    connection.dispose();
    messenger.setMockMethodCallHandler(control, null);
  });

  testWidgets('app selection and secure settings fit minimum window', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 610);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final link = Connection();
    addTearDown(link.dispose);
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'applications') return ['/Applications/Example.app'];
      if (call.method == 'savePreferences') return true;
      throw PlatformException(code: 'unexpected');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(control, null));
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Builder(builder: (context) => Scaffold(body: TextButton(
        onPressed: () => Navigator.push<bool>(context, MaterialPageRoute(
            builder: (_) => NetworkSettings(link: link))), child: const Text('open')))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    for (final name in ['settings-methods', 'settings-split', 'split-enable']) {
      await tester.tap(find.byKey(ValueKey(name)));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Example'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('settings-save')));
      await tester.pumpAndSettle();
    }
    expect(find.text('open'), findsOneWidget);
    expect(link.preferences.split, isTrue);
    expect(link.preferences.apps, selection.apps);
    expect(tester.takeException(), isNull);
  });
}
