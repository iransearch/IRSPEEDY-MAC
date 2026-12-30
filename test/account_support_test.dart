import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/country_info.dart';
import 'package:irspeedy_mac/login_dns.dart';

void main() {
  test('Jalali expiry follows Tehran midnight and leap Esfand', () {
    expect(jalaliTehran(DateTime.utc(2025, 3, 20, 20, 29)), '۱۴۰۳/۱۲/۳۰');
    expect(jalaliTehran(DateTime.utc(2025, 3, 20, 20, 30)), '۱۴۰۴/۰۱/۰۱');
    expect(jalaliTehran(DateTime.utc(2026, 3, 20, 20, 29)), '۱۴۰۴/۱۲/۲۹');
    expect(jalaliTehran(DateTime.utc(2026, 3, 20, 20, 30)), '۱۴۰۵/۰۱/۰۱');
    expect(jalaliTehran(DateTime.parse('2026-09-23T12:00:00+03:30')), '۱۴۰۵/۰۷/۰۱');
    expect(jalaliTehran(DateTime.utc(2026, 12, 30)), '۱۴۰۵/۱۰/۰۹');
  });

  test('country facts have source year and Persian labels, with safe missing data', () {
    final germany = countryInfo(' de ')!;
    expect(germany.year, 2025);
    expect(germany.capital, 'برلین');
    expect(germany.population, 83491249);
    expect(germany.label, contains('۸۳٬۴۹۱٬۲۴۹'));
    expect(countryInfo('AQ')?.label, isEmpty);
    expect(countryInfo('not an ISO code'), isNull);
  });

  test('quota header handles case, overflow and unlimited data without placeholders', () {
    final usage = ResidentialUsage.parse('Download=5; UPLOAD= 1; total=24; expire=0')!;
    expect(usage.usedBytes, 6);
    expect(usage.remainingFraction, .75);
    expect(usage.remainingBytes, 18);
    final unlimited = ResidentialUsage.parse('upload=0; download=1; total=0')!;
    expect(unlimited.totalBytes, isNull);
    expect(unlimited.exhausted, isFalse);
    expect(unlimited.totalLabel, 'نامحدود');
    expect(unlimited.remainingFraction, 1);
    final full = ResidentialUsage.parse('upload=9223372036854775807;download=1;total=10')!;
    expect(full.usedBytes, 9223372036854775807);
    expect(full.remainingBytes, 0);
    expect(full.remainingFraction, 0);
    for (final header in [null, '', 'upload=0;total=0', 'upload=0;download=-1;total=20',
      'upload=1;download=2;total=10;TOTAL=11', 'upload=1;download=2;total=x']) {
      expect(ResidentialUsage.parse(header), isNull);
    }
  });

  test('untrusted renewal destinations are not launchable', () {
    for (final raw in ['file:///tmp/test', 'http://shop.ir-speedy.online',
        'https://shop.ir-speedy.online.attacker.example', 'https://user@shop.ir-speedy.online',
        'https://127.0.0.1/', 'https://t.me/OtherBot', 'https://shop.ir-speedy.online:444/']) {
      expect(renewalLink({'setting': {'shop_url': raw}}), isNull);
    }
  });

  test('DoH validates question, aliases, family and public scope', () {
    for (final ip in ['0.0.0.0', '127.0.0.1', '169.254.1.1', '192.168.11.1',
      '10.0.0.1', '172.16.0.1', '100.64.0.1', '::1', '::ffff:127.0.0.1', '2001:db8::1']) {
      expect(isPublicAddress(ip), isFalse, reason: ip);
    }
    expect(isPublicAddress('2001:4860:4860::8888'), isTrue);
    final response = {
      'Status': 0,
      'Question': [{'name': 'api.example.', 'type': 1}],
      'Answer': [
        {'name': 'api.example', 'type': 5, 'data': 'edge.example.'},
        {'name': 'unrelated.example', 'type': 1, 'data': '1.0.0.1'},
        {'name': 'edge.example', 'type': 1, 'data': '127.0.0.1'},
        {'name': 'edge.example', 'type': 1, 'data': '8.8.8.8'},
      ],
    };
    expect(parseDnsAnswers(response, 'api.example', 1), ['8.8.8.8']);
    expect(parseDnsAnswers(response, 'api.example', 28), isEmpty);
    expect(parseDnsAnswers(response, 'wrong.example', 1), isEmpty);
    expect(parseDnsAnswers({...response, 'TC': true}, 'api.example', 1), isEmpty);
  });

  test('only resolver requests race, stale answers expire and cannot replay a sent POST', () async {
    var queries = 0, posts = 0;
    var now = Duration.zero;
    final resolver = LoginDns(now: () => now, query: (url, timeout) async {
      queries++;
      return url.host == '8.8.8.8' && url.queryParameters['type'] == 'A'
          ? ['1.1.1.1'] : ['10.0.0.1'];
    });
    const budget = Duration(seconds: 8);
    Future<String> attempt(InternetAddress? address, Duration timeout) async {
      if (address == null) throw BeforeSend();
      posts++;
      return address.address;
    }
    expect(await resolver.dispatch('api.example', budget, attempt), '1.1.1.1');
    expect(queries, 4);
    expect(posts, 1);
    await resolver.dispatch('api.example', budget, attempt);
    expect(queries, 4);
    now = const Duration(minutes: 6);
    await resolver.dispatch('api.example', budget, attempt);
    expect(queries, 8);
    expect(posts, 3);
    await expectLater(resolver.dispatch<String>('api.example', budget, (address, timeout) async {
      posts++;
      throw TimeoutException('uncertain');
    }), throwsA(isA<TimeoutException>()));
    expect(posts, 4);
    expect(queries, 8);
    resolver.close();
    await expectLater(resolver.dispatch('api.example', budget, attempt), throwsA(isA<BeforeSend>()));
  });

  test('closing the client during DNS lookup cancels any future send', () async {
    final started = Completer<void>();
    final waiting = Completer<List<String>>();
    final resolver = LoginDns(query: (uri, timeout) async {
      if (!started.isCompleted) started.complete();
      return waiting.future;
    });
    var calls = 0;
    final pending = resolver.dispatch<String>('api.example', const Duration(seconds: 3),
        (ip, timeout) async {
      calls++;
      throw BeforeSend();
    });
    await started.future;
    resolver.close();
    waiting.complete(['1.1.1.1']);
    await expectLater(pending, throwsA(isA<BeforeSend>()));
    expect(calls, 1);
  });
}
