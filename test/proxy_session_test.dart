import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/core.dart';

void main() {
  test('one helper can lease two ports only after confirmed restoration', () async {
    final commands = <String>[];
    final session = ProxySession((command) async => commands.add(command));
    for (final port in [1024, 65535]) {
      final start = session.acquire(port);
      expect(session.active, isFalse);
      expect(await session.acquire(18080), isEmpty);
      session.receive('READY');
      expect(await start, 'READY');
      expect(session.active, isTrue);
      expect(await session.acquire(18080), isEmpty);
      final stop = session.release();
      expect(await session.acquire(18080), isEmpty);
      session.receive('IDLE');
      expect(await stop, isTrue);
      expect(session.active, isFalse);
    }
    session.close();
    expect(await session.acquire(18080), isEmpty);
    expect(commands, ['1024', 'STOP', '65535', 'STOP']);
  });

  test('wrong restoration reply invalidates the session including late replies', () async {
    final session = ProxySession((_) async {});
    final start = session.acquire(18080);
    session.receive('READY');
    await start;
    final stop = session.release();
    session.receive('READY');
    expect(await stop, isFalse);
    session.receive('IDLE');
    expect(session.active, isFalse);
    expect(await session.acquire(18081), isEmpty);
  });

  test('helper EOF ends an outstanding request and signals loss once', () async {
    final session = ProxySession((_) async {});
    var losses = 0;
    session.onLost = () => losses++;
    final start = session.acquire(18080);
    session.close();
    session.close();
    session.receive('READY');
    expect(await start, isEmpty);
    expect(session.active, isFalse);
    expect(losses, 1);
  });

  test('invalid ports never reach the helper and failed writes prevent reuse', () async {
    var sends = 0;
    final session = ProxySession((_) async {
      sends++;
      throw StateError('closed');
    });
    for (final port in [-1, 0, 1023, 65536]) {
      expect(await session.acquire(port), isEmpty);
    }
    expect(await session.release(), isFalse);
    expect(sends, 0);
    expect(await session.acquire(18080), isEmpty);
    expect(await session.acquire(18081), isEmpty);
    expect(sends, 1);
  });
}
