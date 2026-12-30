import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/desede_engine.dart';
import 'package:pointycastle/padded_block_cipher/padded_block_cipher_impl.dart';
import 'package:pointycastle/paddings/pkcs7.dart';

const _testKey = '12345678abcdefghABCDEFGH';
const _node = 'vless://fixture@edge.example:443?path=%2Fa+b&mux=1';
const _feed = 'https://feed.example/country?k=a+b%2Bc';
const _home = 'https://feed.example/home';
const _user = {
  'Status': 'OK',
  'GroupID': 4,
  'ServerTime': '2031-12-27T20:30:00Z',
  'ExpiryDate': '2031-12-29 00:00:00',
};

AccountClient _client(AccountRequest send) => AccountClient(
  deviceToken: 'install-1', deviceName: '  ', request: send,
  serverKey: _testKey, requestId: 'fixture',
);

AccountReply _response(int status, Object json) =>
    (status: status, body: jsonEncode(json), userinfo: null, location: null);

AccountReply _success(String body, {
  Map<String, Object> user = _user,
  String? overrideId,
  List<String> urls = const [_node],
  List<Map<String, Object>> ais = const [],
  String? shop,
}) {
  final id = jsonDecode(body)['id'];
  final envelope = {
    'id': overrideId ?? id,
    'user_data': user,
    'ais': ais,
    if (shop != null) 'settings': {'setting': {'shop_url': shop}},
    'groups': [
      {
        'id': 1,
        'servers': [
          {
            'id': 2, 'title': 'آلمان', 'en_title': 'DE',
            'urls': [
              for (final url in urls) {'url': url, 'status': 1},
              {'url': 'https://disabled.example/sub', 'status': 0},
              {'url': 'hy2://disabled.example', 'status': 0},
              {'url': 'hy2://chain.example', 'status': 1, 'chainproxy': 1},
            ],
          },
        ],
      },
    ],
    'residential_vpn': {'enabled': true, 'subscription_url': _home},
  };
  final cipher = PaddedBlockCipherImpl(PKCS7Padding(), DESedeEngine())
    ..init(true, PaddedBlockCipherParameters<KeyParameter, Null>(
      KeyParameter(ascii.encode(_testKey)), null,
    ));
  return _response(200, {
    'data': base64.encode(cipher.process(utf8.encode(jsonEncode(envelope)))),
  });
}

void main() {
  test('quota refresh preserves pool identity and limits only new Residential starts', () async {
    var reads = 0;
    String? header = 'upload=8; download=4; total=12';
    final client = _client((uri, headers, body, timeout) async {
      if (body != null) return _success(body);
      reads++;
      return (status: 200, userinfo: header, location: null,
        body: 'trojan://demo@home.example:443#London%2C%20UK%20%2F%20ISP');
    });
    final progress = <LoginStep>[];
    final account = await client.login('alice', 'demo', onStep: progress.add);
    expect(progress, [LoginStep.account, LoginStep.subscription, LoginStep.servers]);
    final row = account.pools.last;
    expect(row.residential, true);
    expect(account.usage!.exhausted, true);
    expect(row.quotaExhausted, true);
    expect(row.links, isNotEmpty);
    expect(row.connectableLinks, isEmpty);
    expect(account.pools.first.connectableLinks, isNotEmpty);
    await client.refreshUsage(account);
    expect(reads, 1);
    header = null;
    await client.refreshUsage(account, force: true);
    expect(row.quotaExhausted, true);
    header = 'upload=8;download=4;total=24';
    await Future.wait([client.refreshUsage(account, force: true),
        client.refreshUsage(account, force: true)]);
    expect(reads, 3);
    expect(account.pools.last, same(row));
    expect(row.quotaExhausted, false);
    expect(row.connectableLinks, isNotEmpty);
    expect(account.usage?.remainingBytes, 12);
    expect(account.usage?.fraction, 0.5);
    client.close();
    await client.refreshUsage(account, force: true);
    expect(reads, 3);
  });

  test('expiry retains a trusted embedded renewal URL with no extra network request', () async {
    const url = 'https://shop.ir-speedy.online/renew';
    var calls = 0;
    final client = _client((uri, headers, body, timeout) async {
      calls++;
      return _success(body!, user: {..._user, 'Status': 'Expired'}, shop: url);
    });
    final progress = <LoginStep>[];
    await expectLater(client.login('alice', 'demo', onStep: progress.add), throwsA(isA<AccountException>()
      .having((e) => e.expired, 'expired', isTrue)
      .having((e) => e.renewalUrl, 'link', Uri.parse(url))));
    expect(progress, [LoginStep.account, LoginStep.subscription]);
    expect(await client.fetchRenewalUrl(), Uri.parse(url));
    expect(calls, 1);
  });

  test('expired pre-login response permits a separate credential-free settings GET', () async {
    final calls = <Uri>[];
    final client = _client((uri, headers, body, timeout) async {
      calls.add(uri);
      if (body != null) return _response(403, {'message': 'اشتراک منقضی شده است'});
      return _response(200, {
        'data': {'setting': {'shop_url': 'https://t.me/DigiSpeedy'}}
      });
    });
    await expectLater(client.login('alice', 'demo'), throwsA(isA<AccountException>()
      .having((e) => e.expired, 'expired', isTrue)));
    expect(await client.fetchRenewalUrl(), Uri.parse('https://t.me/DigiSpeedy'));
    expect(calls, hasLength(2));
    expect(calls.last.path, '/api/version');
    expect(calls.last.queryParameters, {'type': 'windows', 'version_number': '1.4.168'});
  });

  test('Smart IP links are distinct, bounded and separate from the catalog', () async {
    const ai = 'vless://test@ai.example:443';
    final client = _client((uri, headers, body, timeout) async {
      if (body == null) return _response(404, {});
      return _success(body, ais: [
        {'url': Uri.encodeQueryComponent('$ai#one')},
        {'url': '$ai#two'},
        {'url': 'https://feed.example/service'},
        {'url': 'vless://off@ai.example:443', 'status': 0},
        for (var n = 0; n < 180; n++) {'url': 'vless://test@n$n.example:443'},
      ]);
    });
    final session = await client.login('alice', 'old');
    expect(session.aiLinks, hasLength(128));
    expect(session.aiLinks.first, '$ai#one');
    expect(session.aiLinks[1], 'vless://test@n0.example:443');
    expect(session.pools.single.links, [_node]);
  });

  test('only one HTTPS form is posted and accepted change remains queued', () async {
    final pending = Completer<AccountReply>();
    var sent = 0;
    final client = _client((uri, headers, body, timeout) {
      sent++;
      expect(uri.toString(), 'https://shop.ir-speedy.online/app-change-password.php');
      expect(headers['X-IRSPEEDY-Client'], 'windows-v1');
      expect(headers['Content-Type'], 'application/x-www-form-urlencoded');
      expect(Uri.splitQueryString(body!), {
        'Action': 'ChangePassword', 'email': 'info@irspeedy.us', 'username': 'alice',
        'password': 'p&+ ?d', 'newuser': 'alice', 'newpass': '012345',
      });
      return pending.future;
    });
    final first = client.changePassword(' alice ', 'p&+ ?d', '012345');
    await expectLater(client.changePassword('alice', 'old', '12345'),
        throwsA(isA<AccountException>()));
    pending.complete(_response(200, {'st': true, 'code': 0}));
    await first;
    expect(sent, 1);
  });

  test('password change does not replay, trust text, or accept wrong types', () async {
    for (final (status, st, code) in [
      (200, 1, 0), (200, true, '0'), (200, true, 0.0), (409, false, 36),
      (403, false, 32), (302, true, 0), (500, true, 0), (0, false, 0),
    ]) {
      var sent = 0;
      final client = _client((uri, headers, body, timeout) async {
        sent++;
        if (status == 0) throw TimeoutException('12345');
        return _response(status, {'st': st, 'code': code, 'msg': '12345'});
      });
      await expectLater(client.changePassword('a', 'old', '12345'),
          throwsA(isA<AccountException>().having((e) => e.message, 'message', isNot(contains('12345')))));
      expect(sent, 1);
    }
  });

  test('invalid new password never leaves the device', () async {
    var sent = false;
    final client = _client((uri, headers, body, timeout) async {
      sent = true;
      return _response(200, {'st': true, 'code': 0});
    });
    for (final next in ['1234', '12345', '12 345', '۱۲۳۴۵', '12345\n']) {
      await expectLater(client.changePassword('a', '12345', next),
          throwsA(isA<AccountException>()));
    }
    expect(sent, false);
  });

  test('installation IDs have Windows-compatible shape', () {
    final token = AccountClient.newDeviceToken();
    expect(token, matches(RegExp(r'^[A-F0-9]{32}$')));
    expect(AccountClient.newDeviceToken(), isNot(token));
  });

  test('plain and URL-safe unpadded subscriptions keep signed query values', () {
    // Pin validation is performed by the core. Preserve the signed URL bytes here.
    const pinned = 'ssh://test@ssh.example:22?host_key=ssh-ed25519%20fixture';
    expect(parseSubscription(pinned), [pinned]);
    const links = '\uFEFF# comment\r\n$_node#A\n$_node#B\nfoo://skip\nwg://wg.example:70';
    final encoded = base64Url.encode(utf8.encode(links)).replaceAll('=', '');
    for (final body in [links, encoded]) {
      expect(parseSubscription(body), ['$_node#A', 'wg://wg.example:70']);
    }
    expect(() => parseSubscription('x' * (4 * 1024 * 1024 + 1)), throwsFormatException);
  });

  test('authenticated payload, subscriptions and expiry use separate requests', () async {
    final fetched = <String>[];
    Map<String, dynamic>? sent;
    Map<String, String>? authHeaders;
    final client = _client((uri, headers, body, timeout) async {
      if (body != null) {
        sent = jsonDecode(body) as Map<String, dynamic>;
        authHeaders = headers;
        return _success(body, urls: [
          _node, Uri.encodeQueryComponent(_feed), _feed,
          'http://cleartext.example/', 'https://name@userinfo.example/path',
        ]);
      }
      fetched.add(uri.toString());
      if (headers.containsKey('X-Requested-By')) fetched.add('leaked header');
      return (
        status: 200, userinfo: null, location: null,
        body: uri.toString() == _home
            ? 'trojan://demo@home.example:443#London%2C%20UK%20%2F%20ISP'
            : '$_node#dup\nhy2://first.example:443',
      );
    });
    final account = await client.login(' alice ', ' password ');
    expect(authHeaders?['X-Requested-By'], 'fixture');
    expect(sent?['kv'], 2);
    expect(sent?['username'], 'alice');
    expect(sent?['pwd'], ' password ');
    expect(sent?['device_name'], 'Mac');
    expect(sent?['device_token'], 'install-1');
    expect(sent?['id'], matches(RegExp(r'^[a-f0-9-]{36}$')));
    expect(fetched, unorderedEquals([_feed, _home]));
    expect(account.plan, 'PLUS+');
    expect(account.pools.first.title, 'آلمان');
    expect(account.pools.first.links, [_node, 'hy2://first.example:443']);
    expect(account.pools.last.country, 'GB');
    expect(account.pools.last.residential, isTrue);
    expect(account.remaining!.inSeconds, inInclusiveRange(86340, 86400));
    expect(account.expired, isFalse);
  });

  test('ECO skips residential and keeps available profiles after a broken feed', () async {
    final calls = <String>[];
    final client = _client((uri, headers, body, timeout) async {
      if (body != null) {
        return _success(body, user: {..._user, 'GroupID': '39'},
            urls: [_feed, _node]);
      }
      calls.add(uri.toString());
      return (status: 302, body: '', userinfo: null, location: 'http://downgrade.example/');
    });
    final account = await client.login('alice', 'demo');
    expect(calls, [_feed]);
    expect(account.pools.single.links, [_node]);
    expect(account.plan, 'ECO');
  });

  test('device limit carries exact name and token into explicit removal only', () async {
    final calls = <String>[];
    Map<String, dynamic>? removed;
    final client = _client((uri, headers, body, timeout) async {
      calls.add(uri.path);
      if (uri.path.endsWith('/token')) {
        removed = jsonDecode(body!) as Map<String, dynamic>;
        return _response(200, {});
      }
      return _response(406, {
        'data': jsonEncode([
          {'id': 7, 'device_name': '  ', 'device_token': 'fixture-token'},
          {'id': 8, 'device_name': 'bad', 'device_token': ''},
        ]),
      });
    });
    try {
      await client.login('alice', 'demo');
      fail('device selection was skipped');
    } on DeviceLimit catch (error) {
      expect(error.devices.single.name, isNotEmpty);
      expect(error.devices.single.id, '7');
      expect(calls, ['/api/server/list/all']);
      await client.removeDevice('alice', 'demo', error.devices.single);
    }
    expect(calls.last, '/api/remove/token');
    expect(removed?['device_name'], '  ');
    expect(removed?['device_token'], 'fixture-token');
  });

  test('stale or malformed HTTP 200, gateway errors and ambiguous POST never replay', () async {
    for (final scenario in ['stale', 'malformed', 'gateway', 'timeout', 'server']) {
      var calls = 0;
      final client = _client((uri, headers, body, timeout) async {
        calls++;
        return switch (scenario) {
          'stale' => _success(body!, overrideId: 'different'),
          'malformed' => _response(200, {'data': 'invalid'}),
          'server' => _response(500, {'message': 'unknown'}),
          'gateway' => (status: 403, body: '<html>', userinfo: null, location: null),
          _ => throw TimeoutException('contains sensitive response'),
        };
      });
      await expectLater(client.login('alice', 'demo'), throwsA(
        isA<AccountException>()
            .having((e) => e.rejected, 'revoked', isFalse)
            .having((e) => e.message, 'error', isNot(contains('sensitive'))),
      ));
      expect(calls, 1, reason: scenario);
    }
  });

  test('a server-confirmed deadline and a recognized rejection revoke the session', () async {
    for (final expired in [true, false]) {
      final client = _client((uri, headers, body, timeout) async {
        return expired
            ? _success(body!, user: {..._user, 'ExpiryDate': '2031/12/28 00:00:00'})
            : _response(401, {'message': 'denied'});
      });
      await expectLater(client.login('alice', 'demo'), throwsA(
        isA<AccountException>().having((e) => e.rejected, 'revoked', isTrue),
      ));
    }
  });

  test('closed client cannot publish a delayed account response', () async {
    final gate = Completer<void>();
    final client = _client((uri, headers, body, timeout) async {
      await gate.future;
      return _success(body!);
    });
    final pending = client.login('alice', 'demo');
    client.close();
    gate.complete();
    await expectLater(pending, throwsA(isA<AccountException>()));
  });
}
