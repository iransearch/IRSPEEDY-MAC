import 'dart:convert';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/connection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const pool = ServerPool(id: 'a', title: 'DE', country: 'DE',
      links: ['vless://test.invalid:443']);
  late Connection link;
  late List<MethodCall> calls;
  setUp(() {
    link = Connection();
    calls = [];
    messenger.setMockMethodCallHandler(control, (call) async {
      calls.add(call);
      return true;
    });
  });
  tearDown(() async {
    await link.stop();
    link.dispose();
    messenger.setMockMethodCallHandler(control, null);
  });

  test('native peer must confirm the complete pool before UI reports connected', () async {
    await link.start([pool], pool, Mode.tunnel);
    expect(link.phase, Phase.connected);
    final envelope = jsonDecode(calls.single.arguments as String);
    expect(envelope['links'], pool.links);
    expect(envelope['policy']['apps'], isEmpty);
    expect(envelope['policy'].containsKey('share'), isFalse);
    await link.stop();
    expect(link.phase, Phase.idle);
    expect(calls.last.method, 'stop');
  });

  test('denied permission cannot appear connected', () async {
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'start') throw PlatformException(code: 'approval');
      return true;
    });
    await link.start([pool], pool, Mode.tunnel);
    expect(link.phase, Phase.idle);
    expect(link.message, contains('تأیید'));
    expect(link.needsInstallation, isFalse);
    expect(link.message, isNot(contains('Applications')));
  });

  test('only a location failure asks to reopen the installed copy', () async {
    for (final code in ['registration', 'incomplete', 'installation']) {
      messenger.setMockMethodCallHandler(control, (call) async {
        if (call.method == 'start') throw PlatformException(code: code, message: 'do not display');
        return true;
      });
      await link.start([pool], pool, Mode.tunnel);
      expect(link.phase, Phase.idle);
      expect(link.active, isNull);
      expect(link.needsInstallation, code == 'installation');
      expect(link.message == Connection.installationMessage, code == 'installation');
      expect(link.message, isNot(contains('do not display')));
    }
  });

  test('startup failures distinguish the stage without exposing internal errors', () async {
    final seen = <String>{};
    for (final code in ['service', 'engine', 'network', 'health']) {
      messenger.setMockMethodCallHandler(control, (call) async {
        if (call.method == 'start') throw PlatformException(code: code, message: 'raw');
        return true;
      });
      await link.start([pool], pool, Mode.tunnel);
      expect(link.phase, Phase.idle);
      expect(link.needsInstallation, isFalse);
      expect(link.message, isNot(contains('raw')));
      seen.add(link.message!);
    }
    expect(seen, hasLength(4));
  });

  test('VPN preparation errors preserve their stage without exposing internal details', () async {
    final seen = <String>{};
    for (final code in ['coreLocation', 'coreAccess', 'coreStaging', 'coreSignature', 'coreLaunch', 'incomplete']) {
      messenger.setMockMethodCallHandler(control, (call) async {
        if (call.method == 'start') throw PlatformException(code: code, message: 'raw');
        return true;
      });
      await link.start([pool], pool, Mode.tunnel);
      expect(link.phase, Phase.idle);
      expect(link.needsInstallation, isFalse);
      final message = link.message!;
      expect(message, isNot(contains('raw')));
      expect(message, isNot(contains(code)));
      expect(message.contains('کامل نیستند'), code == 'incomplete');
      expect(seen.add(message), isTrue);
    }
  });

  test('a temporary launch cannot register either privileged mode', () async {
    link.needsInstallation = true;
    for (final mode in [Mode.tunnel, Mode.perApp]) {
      await link.start([pool], pool, mode);
      expect(link.phase, Phase.idle);
      expect(link.message, Connection.installationMessage);
    }
    expect(calls, isEmpty);
  });

  test('a second attempt can connect after background approval', () async {
    var starts = 0;
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'start' && ++starts == 1) throw PlatformException(code: 'approval');
      return true;
    });
    await link.start([pool], pool, Mode.tunnel);
    expect(link.phase, Phase.idle);
    expect(starts, 1);
    await link.start([pool], pool, Mode.tunnel);
    expect(link.phase, Phase.connected);
    expect(link.message, isNull);
    expect(starts, 2);
  });

  test('late reply after cancellation cannot revive a tunnel', () async {
    final called = Completer<void>();
    final reply = Completer<bool>();
    messenger.setMockMethodCallHandler(control, (call) async {
      if (call.method == 'start') {
        called.complete();
        return reply.future;
      }
      return true;
    });
    final opening = link.start([pool], pool, Mode.tunnel);
    await called.future;
    final closing = link.stop();
    reply.complete(true);
    await Future.wait([opening, closing]);
    expect(link.phase, Phase.idle);
    expect(link.active, isNull);
  });
}
