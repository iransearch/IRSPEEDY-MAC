import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/connection.dart';

// Exercise the real child lifecycle and channel calls without editing the
// runner's network preferences or starting any actual helper.
class _Helper implements Process {
  _Helper(this.pid, this.name, this.events) {
    final input = StreamController<List<int>>();
    stdin = IOSink(input.sink);
    input.stream.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      if (name == 'ThroneCore') {
        if (line.startsWith('{')) _output.add(utf8.encode('READY 18080 52\n'));
        if (line.startsWith('ENV ')) events.add('core:$line');
      } else {
        events.add('lease:$line');
        _output.add(utf8.encode(line == 'STOP' ? 'IDLE\n' : 'READY\n'));
      }
    }, onDone: () {
      events.add('closed:$name');
      _output.close();
      _done.complete(0);
    });
  }

  final String name;
  final List<String> events;
  final _output = StreamController<List<int>>();
  final _done = Completer<int>();
  @override
  final int pid;
  @override
  late final IOSink stdin;
  @override
  Stream<List<int>> get stdout => _output.stream;
  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();
  @override
  Future<int> get exitCode => _done.future;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => fail('unexpected kill');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const pool = ServerPool(id: 'a', title: 'DE', country: 'DE', links: ['vless://test.invalid:443']);
  late Connection link;
  late List<String> events;
  late List<Object?> starts;
  late Future<bool> Function() start;
  late bool restore, active, temporaryLaunch;

  void prepare({Duration interval = const Duration(minutes: 1), List<int> delays = const []}) {
    link = Connection(interval: interval, delays: delays);
    var pid = 150;
    link.core.testLauncher = (name, args) async {
      events.add('spawn:$name');
      return _Helper(pid++, name, events);
    };
  }

  Future<void> connect() => link.start([pool], pool, Mode.proxy);

  setUp(() {
    events = [];
    starts = [];
    start = () async => true;
    restore = active = true;
    temporaryLaunch = false;
    prepare();
    messenger.setMockMethodCallHandler(control, (call) async {
      events.add(call.method);
      switch (call.method) {
        case 'startProxy':
          starts.add(call.arguments);
          return await start();
        case 'stop':
          return restore;
        case 'proxyActive':
          return active;
        case 'needsInstallation':
          return temporaryLaunch;
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    await link.stop();
    await link.core.closeProxySession();
    link.dispose();
    messenger.setMockMethodCallHandler(control, null);
  });

  test('two installed cycles send only port and PID and restore before closing', () async {
    for (var n = 0; n < 2; n++) {
      await connect();
      expect(link.phase, Phase.connected);
      expect(await link.core.proxyHealthy(), isTrue);
      await link.stop();
      expect(link.phase, Phase.idle);
      expect(await link.core.proxyHealthy(), isFalse);
      expect(starts[n], {'port': 18080, 'pid': 150 + n});
      expect(events, ['spawn:ThroneCore', 'startProxy', 'proxyActive', 'stop', 'closed:ThroneCore']);
      events.clear();
    }
  });

  test('proxy forwards path and power updates only to its own child, in order', () async {
    link.setEnvironment('ENV ON 1');
    await connect();
    link.setEnvironment('ENV OFF 1');
    link.setEnvironment('ENV SLEEP 1');
    link.setEnvironment('ENV ON 2');
    for (final value in ['ENV ON 2\nUNSHARE', 'ENV ON 01', 'ENV ON 4294967296', 'ENV ON +1',
                         'ENV ON 1 ', 'ENV SLEEP', 'ENV XXX 2', 'ENV OFF -1']) {
      link.setEnvironment(value);
      expect(await link.core.command(value), isFalse);
    }
    expect(await link.core.command('ENV OFF 4294967295'), isTrue);
    await link.stop();
    expect(events.where((e) => e.startsWith('core:')), [
      'core:ENV ON 1', 'core:ENV OFF 1', 'core:ENV SLEEP 1', 'core:ENV ON 2',
      'core:ENV OFF 4294967295', 'core:ENV SLEEP 0',
    ]);
    expect(events, isNot(contains('command')));
    expect(starts, hasLength(1));
    expect(events.last, 'closed:ThroneCore');
  });

  test('stop during service approval closes the listener and rejects a late success', () async {
    final asked = Completer<void>();
    final decision = Completer<bool>();
    start = () {
      asked.complete();
      return decision.future;
    };
    final opening = connect();
    await asked.future;
    await link.stop().timeout(const Duration(seconds: 3));
    decision.complete(true);
    await opening;
    expect(link.phase, Phase.idle);
    expect(link.core.connected, isFalse);
    expect(events, ['spawn:ThroneCore', 'startProxy', 'stop', 'closed:ThroneCore']);
  });

  test('denial, location error, ambiguous failure and proxy conflict never fall back', () async {
    for (final code in ['approval', 'installation', 'service', 'conflict']) {
      start = () async {
        if (code == 'conflict') return false;
        throw PlatformException(code: code, message: 'private');
      };
      await connect();
      expect(link.phase, Phase.idle);
      expect(link.message, isNot(contains('private')));
      if (code == 'approval') expect(link.message, contains('تأیید'));
      if (code == 'conflict') expect(link.message, contains('پروکسی'));
      expect(link.canTryTemporaryProxy, isFalse);
      link.requestTemporaryProxy();
      expect(link.useTemporaryProxyOnce, isFalse);
      expect(events, ['spawn:ThroneCore', 'startProxy', 'stop', 'closed:ThroneCore']);
      events.clear();
    }
  });

  test('only preflight failures offer one manual attempt and logout revokes it', () async {
    for (final code in ['oldService', 'handshake', 'registration']) {
      start = () async => throw PlatformException(code: code);
      await connect();
      expect(link.canTryTemporaryProxy, isTrue);
      expect(link.useTemporaryProxyOnce, isFalse);
      expect(events, isNot(contains('spawn:ProxyLease')));
      link.requestTemporaryProxy();
      expect(link.useTemporaryProxyOnce, isTrue);
      link.updateAccount(null);
      expect(link.canTryTemporaryProxy, isFalse);
      expect(link.useTemporaryProxyOnce, isFalse);
    }
  });

  test('one explicitly requested temporary attempt cannot authorize a reconnect', () async {
    link.dispose();
    prepare(delays: [0]);
    start = () async => throw PlatformException(code: 'handshake');
    await connect();
    link.requestTemporaryProxy();
    await connect();
    expect(link.phase, Phase.connected);
    expect(link.canTryTemporaryProxy || link.useTemporaryProxyOnce, isFalse);
    expect(await link.core.proxyHealthy(), isTrue);
    expect(events, isNot(contains('proxyActive')));
    final reconnected = Completer<void>();
    link.addListener(() {
      if (link.phase == Phase.connected && starts.length == 2 && !reconnected.isCompleted) {
        reconnected.complete();
      }
    });
    start = () async => true;
    link.setOnline(false);
    link.setOnline(true);
    await reconnected.future.timeout(const Duration(seconds: 3));
    expect(events.where((e) => e == 'spawn:ProxyLease'), hasLength(1));
    expect(events, containsAllInOrder(['lease:18080', 'lease:STOP', 'closed:ProxyLease', 'startProxy']));
  });

  test('a confirmed temporary launch retains the user-mode path', () async {
    temporaryLaunch = true;
    await link.recover();
    events.clear();
    await connect();
    expect(link.phase, Phase.connected);
    await link.stop();
    expect(starts, isEmpty);
    expect(events, containsAllInOrder(['spawn:ProxyLease', 'lease:18080', 'lease:STOP', 'closed:ThroneCore']));
  });

  test('losing service ownership ends a healthy local listener', () async {
    link.dispose();
    prepare(interval: const Duration(milliseconds: 15));
    active = false;
    final stopped = Completer<void>();
    link.addListener(() {
      if (link.phase == Phase.idle && !stopped.isCompleted) stopped.complete();
    });
    await connect();
    await stopped.future.timeout(const Duration(seconds: 3));
    expect(events, containsAllInOrder(['proxyActive', 'stop', 'closed:ThroneCore']));
    expect(link.core.connected, isFalse);
  });

  test('an unconfirmed restoration surfaces a warning and blocks temporary fallback', () async {
    restore = false;
    await connect();
    await link.stop();
    expect(link.message, contains('قطع اتصال'));
    start = () async => throw PlatformException(code: 'handshake');
    await connect();
    expect(link.message, contains('قطع اتصال'));
    expect(link.canTryTemporaryProxy, isFalse);
  });
}
