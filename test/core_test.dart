import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/core.dart';

void main() {
  test('an unanswered proxy approval reports proxy unavailability', () async {
    final pending = Completer<String>();
    await expectLater(
      waitForProxyLease(pending.future.timeout(Duration.zero), Completer<int>().future),
      throwsA(isA<ProxyUnavailable>()),
    );
    pending.complete('READY');
  });

  test('proxy readiness requires confirmation before engine exit', () async {
    await waitForProxyLease(Future.value('READY'), Completer<int>().future);
    await expectLater(
      waitForProxyLease(Completer<String>().future, Future.value(1)),
      throwsA(isA<ProxyUnavailable>()),
    );
    final error = TimeoutException('engine');
    await expectLater(
      waitForProxyLease(Completer<String>().future, Future<int>.error(error)),
      throwsA(same(error)),
    );
  });

  test('each session is a single JSON line with all links preserved', () {
    const links = ['vpn://AA+', 'vmess://ZXhhbXBsZQ==#نمونه'];
    final input = utf8.decode(encodePool(links));
    expect(input.split('\n'), [jsonEncode(links), '']);
  });

  test('reject malformed or excessive profile lists', () {
    for (final invalid in <List<String>>[
      [],
      [''],
      ['vpn://a\n{}'],
      List.filled(513, 'a'),
      ['a' * 262145],
      List.filled(40, 'b' * 262144),
    ]) {
      expect(() => encodePool(invalid), throwsFormatException);
    }
  });

  test('disconnect is idempotent before launch', () async {
    final core = ThroneCore(onUnexpectedExit: () => fail('unexpected exit'));
    await Future.wait([core.disconnect(), core.disconnect(), core.cancelTests()]);
    expect(core.connected, isFalse);
  });
}
