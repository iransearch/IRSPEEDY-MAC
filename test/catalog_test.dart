import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/catalog.dart';

ServerPool row(String code, String label, [List<String> links = const []]) =>
    ServerPool(id: code, country: code, title: label, links: links);

void main() {
  test('smart choice considers jitter without changing displayed milliseconds', () async {
    final catalog = ServerCatalog();
    addTearDown(catalog.dispose);
    final steady = row('DE', '', ['steady', 'backup']);
    final variable = row('NL', '', ['variable']);
    final rows = [variable, steady];
    await catalog.check(rows, (link) async => link == 'variable' ? 800 : 110);
    final best = await catalog.check(rows, (link) async => link == 'variable' ? 70 : 110);
    expect(best, same(steady));
    expect(catalog.latency(variable), 70);
    expect(catalog.ordered(rows), [variable, steady]);
    expect(catalog.automaticLinks(rows), ['steady', 'variable', 'backup']);
    await catalog.clear();
    expect(await catalog.check(rows, (link) async => link == 'variable' ? 70 : 110),
        same(variable));
  });

  test('repeated failures pause only the affected link and success resets the streak', () async {
    var elapsed = Duration.zero;
    final catalog = ServerCatalog(elapsed: () => elapsed);
    addTearDown(catalog.dispose);
    final pool = row('DE', '', ['a', 'b']);
    Future<void> failedFirst() async {
      await catalog.check([pool], (link) async => link == 'a' ? null : 150);
    }
    await failedFirst();
    for (final seconds in [30, 120, 300]) {
      await failedFirst();
      expect(catalog.automaticLinks([pool]), ['b']);
      elapsed += Duration(seconds: seconds - 1);
      await catalog.check([pool], (link) async {
        expect(link, 'b');
        return 95;
      });
      elapsed += const Duration(seconds: 1);
      expect(catalog.preferredLinks(pool), ['b', 'a']);
    }
    await catalog.check([pool], (link) async => 40);
    expect(catalog.preferredLinks(pool).first, 'a');
    await failedFirst();
    expect(catalog.preferredLinks(pool), ['b', 'a']);
  });

  test('failed links do not cross tabs, network resets or a new account', () async {
    final catalog = ServerCatalog();
    addTearDown(catalog.dispose);
    final regular = row('DE', '', ['same']);
    const home = ServerPool(id: 'home', title: '', country: 'DE',
        links: ['same'], residential: true);
    for (var n = 0; n < 2; n++) {
      await catalog.check([regular], (_) async => null);
    }
    await catalog.clear(keepHistory: true);
    expect(catalog.preferredLinks(regular), isEmpty);
    expect(catalog.preferredLinks(home), ['same']);
    expect(catalog.automaticLinks([home]), isEmpty);
    await catalog.clear();
    expect(catalog.preferredLinks(regular), ['same']);
  });

  test('Persian titles retain API numbering, suffixes and alternate spellings', () {
    expect(poolLabel(row('DE', 'Germany 002')), 'آلمان ۰۰۲');
    expect(poolLabel(row('Germany', 'DE3')), 'آلمان۳');
    expect(poolLabel(row('US', 'New York 02')), 'آمریکا - نیویورک ۰۲');
    expect(poolLabel(row('TR', '2')), 'ترکیه ۲');
    expect(poolLabel(row('GB', 'UK 1')), 'بریتانیا ۱');
    expect(poolLabel(row('DE', 'Denver 25')), 'Denver ۲۵');
    expect(poolLabel(row('NL', 'هلند ١٣')), 'هلند ۱۳');
    expect(poolFlag(row('UK', 'England')), '🇬🇧');
    expect(poolFlag(row('ARE', 'Dubai')), '🇦🇪');
    expect(poolFlag(row('?', 'Unknown')), '🌐');
    expect(faDigits(403), '۴۰۳');
  });

  test('use first success per country, keep true latency and full pool', () async {
    final catalog = ServerCatalog();
    addTearDown(catalog.dispose);
    final one = row('DE', 'Germany', ['vless', 'wg', 'hy2']);
    final two = row('TR', 'Turkey', ['vmess', 'trojan']);
    final three = row('NL', 'Netherlands', ['unavailable', 'unavailable']);
    final calls = <String>[];
    final result = await catalog.check([one, two, three], (link) async {
      calls.add(link);
      if (link == 'unavailable') throw StateError('failed');
      return switch (link) {
        'vless' => null,
        'wg' => 135,
        'vmess' => 180,
        _ => 22,
      };
    });
    expect(result, same(one));
    expect(calls, unorderedEquals(['vless', 'wg', 'vmess', 'unavailable']));
    expect(catalog.preferredLinks(one), ['wg', 'vless', 'hy2']);
    expect(one.links, ['vless', 'wg', 'hy2']);
    expect(catalog.latency(one), 135);
    expect(catalog.failed(three), isTrue);
    expect(catalog.ordered([three, two, one]), [one, two, three]);
    expect(catalog.busy, isFalse);
  });

  test('at most four concurrent probes, failures return to the queue', () async {
    final catalog = ServerCatalog();
    addTearDown(catalog.dispose);
    final pools = List.generate(7, (i) => row('$i', '$i', ['a$i', 'b$i']));
    var current = 0;
    var peak = 0;
    final calls = <String>[];
    final fastest = await catalog.check(pools, (link) async {
      calls.add(link);
      current++;
      if (current > peak) peak = current;
      await Future<void>.delayed(Duration.zero);
      current--;
      return link.startsWith('a') ? null : 30;
    });
    expect(peak, 4);
    expect(calls.take(7), List.generate(7, (i) => 'a$i'));
    expect(fastest, same(pools.first));
    expect(catalog.ordered(pools), pools);
  });

  test('a successful result appears before the slowest country finishes', () async {
    final catalog = ServerCatalog();
    addTearDown(catalog.dispose);
    final slow = row('NL', 'NL', ['slow']);
    final fast = row('DE', 'DE', ['fast']);
    final gate = Completer<int?>();
    final displayed = Completer<void>();
    catalog.addListener(() {
      if (catalog.busy && catalog.latency(fast) == 40 && !displayed.isCompleted) {
        displayed.complete();
      }
    });
    final result = catalog.check([slow, fast],
        (link) => link == 'slow' ? gate.future : Future.value(40));
    await displayed.future;
    expect(catalog.latency(slow), isNull);
    gate.complete(null);
    expect(await result, same(fast));
  });

  test('auto selection settles on a real result while slow probes are reaped', () async {
    var reaped = false;
    final catalog = ServerCatalog(cancelTests: () async { reaped = true; });
    addTearDown(catalog.dispose);
    final slow = row('NL', '', ['slow']);
    final fast = row('DE', '', ['fast']);
    final gate = Completer<int?>();
    final best = await catalog.check([slow, fast],
        (link) => link == 'slow' ? gate.future : Future.value(37),
        settleAfter: Duration.zero);
    await catalog.cancel();
    expect(best, same(fast));
    expect(reaped, isTrue);
    expect(catalog.busy, isFalse);
    gate.complete(8);
    await Future<void>.delayed(Duration.zero);
    expect(catalog.latency(slow), isNull);
  });

  test('cancellation stops scheduling and prevents late result publication', () async {
    var reaped = 0;
    final catalog = ServerCatalog(cancelTests: () async { reaped++; });
    addTearDown(catalog.dispose);
    final started = Completer<void>();
    final lateResult = Completer<int?>();
    final pool = row('DE', '', ['a', 'b']);
    var calls = 0;
    final old = catalog.check([pool], (link) {
      started.complete();
      calls++;
      return lateResult.future;
    });
    await started.future;
    await catalog.cancel();
    expect(await old, isNull);
    expect(catalog.busy, isFalse);
    expect(reaped, 1);
    expect(await catalog.check([pool], (link) async => 42), same(pool));
    lateResult.complete(null);
    await Future<void>.delayed(Duration.zero);
    expect(catalog.latency(pool), 42);
    expect(calls, 1);
    await catalog.clear();
    expect(catalog.fastest([pool]), isNull);
  });
}
