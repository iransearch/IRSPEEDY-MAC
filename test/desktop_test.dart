import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/catalog.dart';
import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/insights.dart';
import 'package:irspeedy_mac/policy.dart';

const de = ServerPool(id: 'de', title: 'DE', country: 'DE', links: ['de1', 'de2', 'de3']);
const us = ServerPool(id: 'us', title: 'US', country: 'US', links: ['us1', 'us2']);
const home = ServerPool(id: 'home', title: 'GB', country: 'GB', links: ['home1'], residential: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Connection link;
  late List<MethodCall> calls;
  // Create and close each session in the same zone as its timers and
  // ServerCatalog futures. Widget tests use a separate virtual clock.
  Future<void> withConnection(Future<void> Function() body) async {
    link = Connection(interval: const Duration(seconds: 1), delays: const [2]);
    calls = [];
    messenger.setMockMethodCallHandler(control, (call) async {
      calls.add(call);
      if (call.method == 'traffic') {
        return 'STATS 500 1000 0 0\nAPPS {"Mail":[500,1000]}\n'
          'LOCATION {"ip":"192.0.2.1","zone":"Europe/Berlin"}\n'
          'CHECK {"google":true,"youtube":false,"instagram":true,"telegram":false}';
      }
      return true;
    });
    try {
      await body();
    } finally {
      await link.stop();
      link.dispose();
      messenger.setMockMethodCallHandler(control, null);
    }
  }

  void connectionTest(String title, Future<void> Function() body) {
    test(title, () => withConnection(body));
  }

  void clockTest(String title, Future<void> Function(WidgetTester) body) {
    testWidgets(title, (tester) => withConnection(() => body(tester)),
        timeout: const Timeout(Duration(seconds: 45)));
  }

  test('multi-country pool is fair, excludes failed and residential rows', () async {
    final catalog = ServerCatalog();
    addTearDown(catalog.dispose);
    expect(catalog.automaticLinks([de, us, home]), ['de1', 'us1', 'de2', 'us2', 'de3']);
    await catalog.check([de, us], (l) async => l == 'us2' ? 100 : null);
    expect(catalog.automaticLinks([de, us, home]), ['us2', 'us1']);
    final many = ServerPool(id: 'many', title: 'NL', country: 'NL',
      links: List.generate(600, (i) => 'link$i'));
    expect(catalog.automaticLinks([many, us]), hasLength(512));
  });

  connectionTest('a removed secondary country invalidates an automatic session', () async {
    await link.catalog.check([de, us], (_) async => 40);
    await link.start([de, us], null, Mode.tunnel);
    expect(link.stillAllowed(AccountSession(username: 'a', plan: 'ECO', pools: [de, us])), isTrue);
    expect(link.stillAllowed(AccountSession(username: 'a', plan: 'ECO', pools: [de])), isFalse);
  });

  connectionTest('manual Residential only and exhausted subscriptions cannot open a new tunnel', () async {
    final exhausted = ServerPool(id: 'x', title: 'x', country: 'DE', links: ['a'], residential: true,
        quota: ResidentialQuota(ResidentialUsage.parse('upload=2;download=1;total=3')));
    await link.start([home], null, Mode.tunnel);
    expect(link.phase, Phase.idle);
    await link.start([exhausted], exhausted, Mode.tunnel);
    expect(link.phase, Phase.idle);
    expect(calls, isEmpty);
    expect(link.catalog.preferredLinks(exhausted), isEmpty);
  });

  connectionTest('application mode requires a selection and conveys the exact binary path', () async {
    await link.start([de], de, Mode.perApp);
    expect(calls, isEmpty);
    link.preferences = const RoutePreferences(apps: ['/usr/bin/example']);
    await link.start([de], de, Mode.perApp);
    final command = jsonDecode(calls.single.arguments as String);
    expect(command['policy']['perApp'], true);
    expect(command['policy']['apps'], ['/usr/bin/example']);
    expect(link.phase, Phase.connected);
    await link.stop();
    await link.start([de], de, Mode.tunnel);
    final full = jsonDecode(calls.last.arguments as String);
    expect(full['policy']['apps'], isEmpty);
    expect(full['policy'].containsKey('perApp'), isFalse);
    expect(link.preferences.requiresTunnel, isFalse);
  });

  test('app usage tracks deltas, tolerates repeats and honors reset across process restarts', () {
    final meter = AppUsage();
    meter.read('{"Mail":[4,8],"bad/path":[8,1],"bad":[-1,4]}');
    meter.read('{"Mail":[4,8]}');
    expect(meter.totals, {'Mail': (up: 4, down: 8)});
    meter.reset();
    meter.read('{"Mail":[4,10]}');
    expect(meter.totals['Mail'], (up: 0, down: 2));
    final saved = AppUsage()..read(meter.save(), restoring: true);
    saved.begin();
    saved.read('{"Mail":[5,7]}');
    expect(saved.totals['Mail'], (up: 5, down: 9));
  });

  test('failed reset preserves counters including usage since the operation started', () {
    final meter = AppUsage()..read('{"Mail":[4,8]}');
    final previous = meter.save();
    meter.reset();
    meter.read('{"Mail":[5,9]}');
    meter.addBack(previous);
    expect(meter.totals['Mail'], (up: 5, down: 9));
  });

  test('invalid service, timezone or address data cannot become a positive result', () {
    final info = ExitInfo();
    info.read('LOCATION {"ip":"127.0.0.1","zone":"Europe/Berlin"}');
    expect(info.ip, isNull);
    expect(info.zone, isNull);
    info.read('LOCATION {"ip":"192.0.2.33","zone":"Europe/../Berlin"}');
    expect(info.zone, isNull);
    info.read('CHECK {"google":true,"youtube":"false"}');
    expect(info.checks, isNull);
  });

  clockTest('traffic and service status pass through one XPC poll, stop releases clock and stores totals', (tester) async {
    await link.start([de], de, Mode.tunnel);
    await link.locate();
    await link.checkServices();
    await tester.pump(const Duration(seconds: 1));
    expect(link.apps.totals['Mail']?.down, 1000);
    expect(link.exit.ip, '192.0.2.1');
    expect(link.exit.checks?['youtube'], false);
    await link.toggleZone();
    expect(link.zoneChanged, isTrue);
    await link.stop();
    expect(link.exit.ip, isNull);
    expect(calls.where((c) => c.method == 'timeZone').map((c) => c.arguments), ['Europe/Berlin', '']);
    final saved = calls.singleWhere((c) => c.method == 'saveCounters').arguments as String;
    expect(jsonDecode(saved), {'Mail': [500, 1000]});
  });

  clockTest('offline wait consumes no retry slots and disconnect cancels waiting', (tester) async {
    await link.start([de], de, Mode.tunnel);
    link.setOnline(false);
    await tester.pump();
    await tester.pump(const Duration(hours: 1));
    expect(link.phase, Phase.reconnecting);
    expect(calls.where((c) => c.method == 'start'), hasLength(1));
    link.setOnline(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(link.phase, Phase.connected);
    link.setOnline(false);
    await link.stop();
    link.setOnline(true);
    await tester.pump(const Duration(minutes: 2));
    expect(link.phase, Phase.idle);
    expect(calls.where((c) => c.method == 'start'), hasLength(2));
  });

  clockTest('tunnel follows route and power without reconnecting on display sleep', (tester) async {
    link.setEnvironment('ENV ON 6');
    await link.start([de], de, Mode.tunnel);
    link.setEnvironment('ENV ON 7'); // Wi-Fi to Ethernet, still online
    link.setEnvironment('ENV ON 7');
    link.setEnvironment('ENV OFF 7');
    link.setEnvironment('ENV SLEEP 7');
    await tester.pump(const Duration(minutes: 2));
    expect(calls.where((c) => c.method == 'traffic'), isEmpty);
    expect(link.phase, Phase.connected);
    link.setEnvironment('ENV OFF 8'); // woke with the display still dark
    link.setEnvironment('ENV ON 8');
    await tester.pump();
    expect(calls.where((c) => c.method == 'command').map((c) => c.arguments),
        ['ENV ON 6', 'ENV ON 7', 'ENV OFF 7', 'ENV SLEEP 7', 'ENV OFF 8', 'ENV ON 8']);
    await tester.pump(const Duration(seconds: 1));
    expect(calls.where((c) => c.method == 'traffic'), hasLength(1));
    expect(calls.where((c) => c.method == 'start'), hasLength(1));
  });

  clockTest('manual stop while sleeping cancels reconnect and never restarts on wake', (tester) async {
    link.setEnvironment('ENV ON 1');
    await link.start([de], de, Mode.tunnel);
    link.setEnvironment('ENV OFFLINE 2');
    await tester.pump();
    link.setEnvironment('ENV ON 3');
    await tester.pump();
    link.setEnvironment('ENV SLEEP 3');
    await tester.pump(const Duration(minutes: 5));
    expect(link.phase, Phase.reconnecting);
    await link.stop();
    link.setEnvironment('ENV ON 4');
    await tester.pump(const Duration(minutes: 1));
    expect(link.phase, Phase.idle);
    expect(calls.where((c) => c.method == 'start'), hasLength(1));
  });

  connectionTest('account switch and logout stop the old core even with identical links', () async {
    AccountSession session(String name) => AccountSession(username: name, plan: 'ECO', pools: [de]);
    link.setEnvironment('ENV ON 1');
    link.updateAccount(session('one'));
    await link.start([de], de, Mode.tunnel);
    link.updateAccount(session('one'));
    expect(link.phase, Phase.connected);
    for (final replacement in [session('two'), null]) {
      if (replacement == null) await link.start([de], de, Mode.tunnel);
      link.updateAccount(replacement);
      expect(link.phase, Phase.stopping);
      await link.stop();
      expect(link.phase, Phase.idle);
    }
    expect(calls.where((c) => c.arguments == 'ENV SLEEP 0'), hasLength(2));
    expect(calls.where((c) => c.method == 'stop'), hasLength(2));
  });

  clockTest('ambiguous share acknowledgement cannot leave an invisible listener', (tester) async {
    messenger.setMockMethodCallHandler(control, (call) async {
      calls.add(call);
      return call.method != 'command';
    });
    await link.start([de], de, Mode.tunnel);
    link.sharing = Sharing(const LocalNetwork('en0', '192.168.10.1', 1), hotspot: false);
    expect(await link.liveShare(null), isFalse);
    await tester.pump();
    expect(calls.map((c) => c.method), containsAllInOrder(['start', 'command', 'stop']));
    expect(link.phase, Phase.idle);
    expect(link.sharing, isNull);
  });

  connectionTest('sharing creates distinct, transient per-session credentials', () async {
    const network = LocalNetwork('en0', '192.168.10.1', 1);
    final a = Sharing(network, hotspot: false);
    final b = Sharing(network, hotspot: false);
    expect(a.qr, startsWith('socks5://irspeedy:'));
    expect(a.qr, contains('@192.168.10.1:10888'));
    expect(a.command, contains(a.password));
    expect(b.password, isNot(a.password));
    expect(link.preferences.save(), isNot(contains(a.password)));
  });
}
