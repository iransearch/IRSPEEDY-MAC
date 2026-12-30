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
