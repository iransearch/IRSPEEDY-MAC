import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/desede_engine.dart';
import 'package:pointycastle/padded_block_cipher/padded_block_cipher_impl.dart';
import 'package:pointycastle/paddings/pkcs7.dart';

import 'account_support.dart';
import 'login_dns.dart';

export 'account_support.dart';

typedef _Json = Map<String, dynamic>;

enum LoginStep { account, subscription, servers }

class AccountException implements Exception {
  const AccountException(this.message, {this.rejected = false, this.expired = false, this.renewalUrl});
  final String message;
  // Only a definitive server rejection should revoke an existing session.
  final bool rejected, expired;
  final Uri? renewalUrl;

  @override
  String toString() => message;
}

const _unavailable = AccountException('ارتباط با سرویس برقرار نشد. دوباره تلاش کنید.');
const _invalid = AccountException('اطلاعات حساب دریافت نشد. دوباره تلاش کنید.');
AccountException _expired(Uri? url) => AccountException(
    'اعتبار اشتراک تمام شده است.', rejected: true, expired: true, renewalUrl: url);

class AccountDevice {
  const AccountDevice._(this.id, this._name, this._token);
  final String id;
  final String _name;
  final String _token;
  String get name => _name.trim().isEmpty ? 'دستگاه بدون نام' : _name.trim();
}

class DeviceLimit extends AccountException {
  DeviceLimit(this.devices)
      : super('ظرفیت دستگاه‌های این حساب تکمیل شده است.', rejected: true);
  final List<AccountDevice> devices;
}

class ServerPool {
  const ServerPool({
    required this.id,
    required this.title,
    required this.country,
    required this.links,
    this.residential = false,
    this.quota,
  });

  final String id;
  final String title;
  final String country;
  final List<String> links;
  final bool residential;
  final ResidentialQuota? quota;
  bool get quotaExhausted => residential && quota?.usage?.exhausted == true;
  List<String> get connectableLinks => quotaExhausted ? const [] : links;
}

// The session and its Residential rows share one meter. Updating traffic
// preserves selected rows, probe results and an already-running connection.
class ResidentialQuota {
  ResidentialQuota(ResidentialUsage? initial) : _usage = initial;
  ResidentialUsage? _usage;
  ResidentialUsage? get usage => _usage;
  Uri? _feed;
  final _age = Stopwatch()..start();
  Future<void>? _pending;

  void _update(String? value) {
    final measured = ResidentialUsage.parse(value);
    // A missing header must not lift a previously confirmed quota block.
    if (measured != null || _usage?.exhausted != true) _usage = measured;
    _age..reset()..start();
  }
}

class AccountSession {
  AccountSession({
    required this.username,
    required this.plan,
    required this.pools,
    this.aiLinks = const [],
    this.expiresAt,
    this.renewalUrl,
    this.quota,
    DateTime? serverTime,
    Stopwatch? clock,
  })  : _sample = serverTime,
        _clock = clock ?? (Stopwatch()..start());

  final String username;
  final String plan;
  final List<ServerPool> pools;
  final List<String> aiLinks;
  final DateTime? expiresAt;
  final Uri? renewalUrl;
  final ResidentialQuota? quota;
  ResidentialUsage? get usage => quota?.usage;
  bool get hasResidential => quota != null || pools.any((p) => p.residential);
  final DateTime? _sample;
  final Stopwatch _clock;

  Duration? get remaining {
    final end = expiresAt;
    if (end == null) return null;
    final sample = _sample;
    if (sample == null) return Duration.zero;
    return end.difference(sample) - _clock.elapsed;
  }

  bool get expired => remaining != null && remaining! <= Duration.zero;
}

// The API's unqualified wall clocks use Tehran time, regardless of Mac settings.
DateTime? _time(Object? value) {
  final raw = value?.toString().trim() ?? '';
  final epoch = RegExp(r'^(?:/Date\()?([0-9]{10}|[0-9]{13})(?:\)/)?$')
      .firstMatch(raw)?[1];
  if (epoch != null) {
    return DateTime.fromMillisecondsSinceEpoch(
      int.parse(epoch) * (epoch.length == 10 ? 1000 : 1),
      isUtc: true,
    );
  }
  var stamp = raw.replaceAll('/', '-');
  if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(stamp)) {
    stamp += 'T00:00:00';
  }
  if (!RegExp(r'^\d{4}-\d\d-\d\d[ T]\d\d:\d\d').hasMatch(stamp)) return null;
  final explicitZone = RegExp(r'(?:[Zz]|[+-]\d\d:?\d\d)$').hasMatch(stamp);
  return DateTime.tryParse(explicitZone ? stamp : '$stamp+03:30')?.toUtc();
}

Iterable<_Json> _rows(Object? value) =>
    value is List ? value.whereType<_Json>() : const <_Json>[];

String _field(_Json json, String key) => json[key]?.toString().trim() ?? '';

bool _enabled(Object? flag) => flag == true || flag == 1 || flag == '1';

const _maxBytes = 4 * 1024 * 1024;
const _schemes = {
  'vpn', 'wireguard', 'wg', 'vless', 'vmess', 'ss', 'shadowsocks', 'trojan',
  'hy2', 'hysteria2', 'tuic', 'anytls', 'ssh',
};

String _unwrap(String text) {
  if (text.contains(':') || !text.contains('%')) return text;
  try {
    return Uri.decodeQueryComponent(text);
  } on FormatException {
    return '';
  } on ArgumentError {
    return '';
  }
}

Uri? _subscription(String text) {
  if (!text.toLowerCase().startsWith('https://')) return null;
  final uri = Uri.tryParse(text);
  return uri != null && uri.host.isNotEmpty && uri.port > 0 &&
          uri.port <= 65535 && uri.userInfo.isEmpty && !uri.hasFragment
      ? uri
      : null;
}

void _insertLink(Map<String, String> unique, String link) {
  final key = link.split('#').first;
  final colon = key.indexOf('://');
  if (colon < 1 || key.length <= colon + 3 ||
      !_schemes.contains(key.substring(0, colon).toLowerCase()) ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(link) ||
      RegExp(r'\s').hasMatch(key)) return;
  unique.putIfAbsent(key, () => link);
}

// AccountInfoEx.ais is a separate set of Smart IP outbounds. These links must
// never influence country tests or be offered as a regular location.
List<String> _smartLinks(Object? rows) {
  final unique = <String, String>{};
  var remaining = 2 * 1024 * 1024;
  for (final row in _rows(rows)) {
    if (row['status'] != null && !_enabled(row['status'])) continue;
    final link = _unwrap(_field(row, 'url'));
    final size = utf8.encode(link).length;
    if (size >= 262144 || size >= remaining) continue;
    final count = unique.length;
    _insertLink(unique, link);
    if (unique.length != count) remaining -= size;
    if (unique.length == 128) break;
  }
  return List.unmodifiable(unique.values);
}

// Preserve signed URI query strings and the first label for each endpoint.
List<String> parseSubscription(String body) {
  if (body.length > _maxBytes || utf8.encode(body).length > _maxBytes) {
    throw const FormatException('Feed too large');
  }
  var text = body.trim();
  if (!text.contains('://')) {
    final encoded = text.replaceAll(RegExp(r'\s'), '');
    text = utf8.decode(base64.decode(base64.normalize(encoded)));
  }
  final unique = <String, String>{};
  for (final line in const LineSplitter().convert(text)) {
    _insertLink(unique, line.trim());
    if (unique.length > 2048) throw const FormatException('Too many entries');
  }
  return unique.values.toList(growable: false);
}

String? _residentialCode(String link) {
  final tag = link.indexOf('#');
  if (tag < 0) return null;
  try {
    final label = Uri.decodeComponent(link.substring(tag + 1));
    final match = RegExp(r',\s*([a-zA-Z]{2})\s*/').firstMatch(label);
    final code = match?[1]?.toUpperCase();
    return code == 'UK' ? 'GB' : code;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

// Legacy kv=2 interoperability only. TLS and response/request ID matching
// are mandatory. Never use this server format to store local credentials.
_Json _openEnvelope(String data, String key, String id) {
  final encrypted = base64.decode(data);
  if (encrypted.isEmpty || encrypted.length % 8 != 0) throw _invalid;
  final cipher = PaddedBlockCipherImpl(PKCS7Padding(), DESedeEngine())
    ..init(false, PaddedBlockCipherParameters<KeyParameter, Null>(
      KeyParameter(ascii.encode(key)), null,
    ));
  final bytes = cipher.process(encrypted);
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! _Json || decoded['id'] != id) throw _invalid;
    return decoded;
  } finally {
    bytes.fillRange(0, bytes.length, 0);
  }
}

typedef AccountReply = ({int status, String body, String? location, String? userinfo});
typedef AccountRequest = Future<AccountReply> Function(
    Uri uri, Map<String, String> headers, String? body, Duration timeout);

class AccountClient {
  AccountClient({
    required this.deviceToken,
    String deviceName = 'Mac',
    String serverKey = _buildKey,
    String requestId = _buildHeader,
    AccountRequest? request,
  })  : _name = deviceName.trim().isEmpty ? 'Mac' : deviceName.trim(),
        _serverKey = serverKey,
        _requestId = requestId,
        _override = request;

  static const _buildKey = String.fromEnvironment('IRSPEEDY_SERVER_KEY');
  static const _buildHeader = String.fromEnvironment('IRSPEEDY_REQUEST_ID');
  static bool get configured => _buildKey.length == 24 && _buildHeader.isNotEmpty;

  static const _hosts = [
    'api1.greadia.app', 'api3.greadia.ir', 'api2.greadia.app', 'apix.myapifast.ir',
  ];
  final String deviceToken;
  final String _name;
  final String _serverKey;
  final String _requestId;
  final AccountRequest? _override;
  final Set<HttpClient> _active = {};
  final _dns = LoginDns();
  Uri? _renewal;
  ResidentialQuota? _currentQuota;
  int _preferred = 0;
  bool _closed = false;

  static String newDeviceToken() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256)
        .toRadixString(16).padLeft(2, '0')).join().toUpperCase();
  }

  static String _guid() {
    final s = newDeviceToken().toLowerCase();
    final variant = '89ab'[int.parse(s[16], radix: 16) & 3];
    return '${s.substring(0, 8)}-${s.substring(8, 12)}-4${s.substring(13, 16)}-'
        '$variant${s.substring(17, 20)}-${s.substring(20)}';
  }

  void close() {
    _closed = true;
    _dns.close();
    _currentQuota = null;
    _renewal = null;
    for (final client in _active) {
      client.close(force: true);
    }
    _active.clear();
  }

  Future<AccountReply> _send(Uri uri, Map<String, String> headers,
      String? body, Duration timeout) async {
    if (_closed) throw _unavailable;
    final fake = _override;
    if (fake != null) return fake(uri, headers, body, timeout);
    if (_hosts.contains(uri.host) &&
        (uri.path == '/api/server/list/all' || uri.path == '/api/version')) {
      return _dns.dispatch(uri.host, timeout,
          (address, left) => _exchange(uri, headers, body, left, address: address, login: true));
    }
    return _exchange(uri, headers, body, timeout);
  }

  Future<AccountReply> _exchange(Uri uri, Map<String, String> headers,
      String? body, Duration timeout, {InternetAddress? address, bool login = false}) async {
    if (_closed) throw _unavailable;
    final client = HttpClient()..connectionTimeout = login
        ? Duration(milliseconds: min(timeout.inMilliseconds, 4200)) : timeout;
    if (address != null) useVerifiedAddress(client, uri, address);
    _active.add(client);
    var sent = false, discarded = false;

    Future<AccountReply> run() async {
      final request = await client.openUrl(body == null ? 'GET' : 'POST', uri)
          .timeout(client.connectionTimeout!);
      if (_closed || discarded) throw _unavailable;
      request.followRedirects = false;
      headers.forEach((name, value) => request.headers.set(name, value));
      final payload = body == null ? null : utf8.encode(body);
      if (payload != null) request.contentLength = payload.length;
      sent = true;
      if (payload != null) request.add(payload);
      final response = await request.close();
      final limit = headers.containsKey('X-IRSPEEDY-Client')
          ? 32768 : body == null ? _maxBytes : _maxBytes * 2;
      if (response.contentLength > limit) throw _invalid;
      final data = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (data.length + chunk.length > limit) throw _invalid;
        data.add(chunk);
      }
      return (
        status: response.statusCode,
        body: utf8.decode(data.takeBytes()),
        location: response.headers.value(HttpHeaders.locationHeader),
        userinfo: response.headers['subscription-userinfo']?.join(','),
      );
    }

    try {
      return await run().timeout(timeout);
    } catch (_) {
      if (!sent && !_closed) throw BeforeSend();
      throw _unavailable;
    } finally {
      discarded = true;
      _active.remove(client);
      client.close(force: true);
    }
  }

  Future<({int host, String id, _Json json})> _post(
      String path, String username, String password, String name, String token) async {
    if (_serverKey.length != 24 || _requestId.isEmpty || token.trim().isEmpty) {
      throw const AccountException('ورود در این نسخه در دسترس نیست.');
    }
    if (username.trim().isEmpty || password.isEmpty) {
      throw const AccountException('نام کاربری و رمز عبور را وارد کنید.');
    }
    final timer = Stopwatch()..start();
    final login = path == '/api/server/list/all';
    final budget = Duration(seconds: login ? 45 : 10);
    for (var i = 0; i < _hosts.length; i++) {
      final left = budget - timer.elapsed;
      if (left <= Duration.zero || _closed) break;
      final host = (_preferred + i) % _hosts.length;
      final id = _guid();
      final payload = jsonEncode({
        'username': username.trim(), 'pwd': password, 'id': id, 'kv': 2,
        'device_name': name, 'device_token': token,
      });
      AccountReply reply;
      try {
        reply = await _send(Uri.https(_hosts[host], path), {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'X-Requested-By': _requestId,
        }, payload, Duration(milliseconds: min(left.inMilliseconds, 20000)));
      } on BeforeSend {
        continue;
      } catch (_) {
        // A timeout after transmission never authorizes a credential replay.
        throw _unavailable;
      }
      if (_closed) throw _unavailable;
      _Json json = {};
      try {
        final parsed = jsonDecode(reply.body);
        if (parsed is _Json) json = parsed;
      } on FormatException {
        // A gateway HTML response is not proof of account revocation.
      }
      if (login && reply.status == 406) {
        final devices = _devices(json['data']);
        if (devices.isNotEmpty) throw DeviceLimit(devices);
      }
      if (login && const [401, 403, 406, 410].contains(reply.status)) {
        final data = json['data'];
        final status = json['status'] ?? (data is _Json ? data['status'] ?? data['Status'] : null);
        final reason = _field(json, 'message').toLowerCase();
        if (status == 'Expired' || RegExp(r'\bexpired\b|منقضی|اتمام اعتبار|اعتبار.*تمام شده').hasMatch(reason)) {
          throw _expired(_setting(json) ?? _setting(data) ?? _renewal);
        }
      }
      if (reply.status != 200) {
        if (login && const [401, 403, 406].contains(reply.status) &&
            json['message'] is String && _field(json, 'message').isNotEmpty) {
          throw const AccountException('ورود به حساب تأیید نشد.', rejected: true);
        }
        throw _unavailable;
      }
      return (host: host, id: id, json: json);
    }
    throw _unavailable;
  }

  static List<AccountDevice> _devices(Object? data) {
    if (data is String) {
      try {
        data = jsonDecode(data);
      } on FormatException {
        return const [];
      }
    }
    return [
      for (final row in _rows(data))
        if (_field(row, 'device_token').isNotEmpty)
          AccountDevice._(_field(row, 'id'), row['device_name']?.toString() ?? '',
              row['device_token'].toString()),
    ];
  }

  Future<void> removeDevice(String username, String password, AccountDevice device) async {
    await _post('/api/remove/token', username, password, device._name, device._token);
  }

  bool _changingPassword = false;

  // The shop endpoint queues a change. Never replay this mutation, follow a
  // redirect, persist a queued password, or display untrusted response text.
  Future<void> changePassword(String username, String current, String next) async {
    final name = username.trim();
    if (_closed || _changingPassword || name.isEmpty || current.isEmpty) {
      throw const AccountException('حساب یا رمز فعلی را بررسی کنید.');
    }
    if (next.length < 5 || next.contains(RegExp('[^0-9]'))) {
      throw const AccountException('رمز جدید باید دست‌کم ۵ رقم انگلیسی باشد.');
    }
    if (current == next) throw const AccountException('رمز جدید باید با رمز فعلی فرق داشته باشد.');
    const unknown = AccountException(
      'وضعیت درخواست مشخص نشد. پیش از تلاش دوباره، ورود با رمز جدید را بررسی کنید.');
    _changingPassword = true;
    try {
      final fields = <String, String>{
        'Action': 'ChangePassword',
        'email': 'info@irspeedy.us',
        'username': name,
        'password': current,
        'newuser': name,
        'newpass': next,
      };
      final body = fields.entries
          .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&');
      final int status;
      final Object? parsed;
      try {
        final response = await _send(
            Uri.https('shop.ir-speedy.online', '/app-change-password.php'), const {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept': 'application/json',
          'X-IRSPEEDY-Client': 'windows-v1',
        }, body, const Duration(seconds: 20));
        if (_closed || response.body.length > 32768) throw unknown;
        status = response.status;
        parsed = jsonDecode(response.body);
      } on BeforeSend {
        throw _unavailable;
      } catch (_) {
        throw unknown;
      }
      if (parsed is! _Json || parsed['code'] is! int) throw unknown;
      final code = parsed['code'] as int;
      if (status == 200 && code == 0 && parsed['st'] == true) return;
      if (status == 409 && code == 36) {
        throw const AccountException('این مشخصات به چند سرویس تعلق دارد. برای تغییر رمز با پشتیبانی تماس بگیرید.');
      }
      if (status == 403 && code == 32) {
        throw const AccountException('نام کاربری یا رمز فعلی درست نیست.');
      }
      if (status == 403 && code == 34) {
        throw const AccountException('درخواست پذیرفته نشد. لطفاً برنامه را به‌روز کنید.');
      }
      throw unknown;
    } finally {
      _changingPassword = false;
    }
  }

  static Uri? _setting(Object? envelope) => envelope is _Json
      ? renewalLink(envelope['settings'] ?? envelope['Settings'] ?? envelope) : null;

  // Match NewServiceController.GetSettings. The settings route requires no
  // account details and can be requested before login or after an expiry.
  Future<Uri?> fetchRenewalUrl() async {
    if (_closed) return null;
    if (_renewal != null) return _renewal;
    final clock = Stopwatch()..start();
    for (var i = 0; i < _hosts.length && !_closed; i++) {
      final left = const Duration(seconds: 4) - clock.elapsed;
      if (left.inMilliseconds < 100) break;
      try {
        final endpoint = Uri.https(_hosts[(_preferred + i) % _hosts.length],
            '/api/version', {'type': 'windows', 'version_number': '1.4.168'});
        final settings = await _send(endpoint, {
          'Accept': 'application/json',
          if (_requestId.isNotEmpty) 'X-Requested-By': _requestId,
        }, null, left);
        if (_closed) return null;
        if (settings.status != 200 || settings.body.length > 131072) continue;
        final json = jsonDecode(settings.body);
        if (json is! _Json) continue;
        final link = _setting(json['data']) ?? _setting(json);
        if (link != null) return _renewal = link;
      } catch (_) {
        // An optional shop lookup must never interfere with a session.
      }
    }
    return null;
  }

  Future<AccountSession> login(String username, String password,
      {void Function(LoginStep)? onStep}) async {
    onStep?.call(LoginStep.account);
    final reply = await _post('/api/server/list/all', username, password, _name, deviceToken);
    final data = reply.json['data'];
    final id = reply.id;
    final key = _serverKey;
    if (data is! String || data.isEmpty) throw _invalid;
    final clock = Stopwatch()..start();
    try {
      onStep?.call(LoginStep.subscription);
      final envelope = await Isolate.run(() => _openEnvelope(data, key, id));
      if (_closed) throw _unavailable;
      final user = envelope['user_data'];
      if (user is! _Json || user.isEmpty) throw _invalid;
      _renewal = _setting(envelope) ?? _renewal;
      final status = user['Status'] ?? user['status'];
      if (status == 'Expired') throw _expired(_renewal);
      if (status == 'AuthServerError') throw _unavailable;
      if (status != null && status != 'FirstUse' && status != 'OK') {
        throw const AccountException('حساب غیرفعال است.', rejected: true);
      }
      final rawExpiry = user['ExpiryDate'] ?? user['expiry_date'];
      final expiry = _time(rawExpiry);
      final sample = _time(user['ServerTime'] ?? user['server_time']) ??
          _time(envelope['datetime']);
      if (expiry == null && (rawExpiry?.toString().trim() ?? '').isNotEmpty) {
        throw _invalid;
      }
      if (expiry != null) {
        if (sample == null) throw _invalid;
        if (!expiry.isAfter(sample)) throw _expired(_renewal);
      }
      if (envelope['groups'] is! List) throw _invalid;
      _preferred = reply.host;
      final groupId = user['GroupID'] ?? user['group_id'] ?? user['pid'];
      final groupName = (user['GroupName'] ?? user['group_name'] ?? '').toString().trim();
      final eco = num.tryParse('$groupId') == 39 ||
          RegExp(r'\beco\b|اکو', caseSensitive: false).hasMatch(groupName);
      final plan = groupName.isNotEmpty ? groupName :
          (eco ? 'ECO' : (num.tryParse('$groupId') == 4 ? 'PLUS+' : ''));
      final residential = envelope['residential_vpn'] ?? user['residential_vpn'];
      onStep?.call(LoginStep.servers);
      final (pools, quota) = await _catalog(envelope['groups'],
          eco || residential is! _Json ? null : residential);
      if (_closed) throw _unavailable;
      final session = AccountSession(
        username: username.trim(), plan: plan, pools: pools, expiresAt: expiry,
        aiLinks: _smartLinks(envelope['ais']),
        renewalUrl: _renewal, quota: quota,
        serverTime: sample, clock: clock,
      );
      if (session.expired) throw _expired(_renewal);
      if (pools.isEmpty) {
        throw const AccountException('فهرست سرورها در دسترس نیست. دوباره تلاش کنید.');
      }
      _currentQuota = quota;
      return session;
    } on AccountException {
      rethrow;
    } catch (_) {
      throw _invalid;
    }
  }

  Future<AccountSession> refreshUsage(AccountSession session, {bool force = false}) async {
    final meter = session.quota;
    if (_closed || session.expired || meter == null || !identical(meter, _currentQuota) ||
        meter._feed == null || !force && meter._age.elapsed < const Duration(seconds: 30)) {
      return session;
    }
    Future<void> readUsage() async {
      try {
        final result = await _readFeed(meter._feed!, Stopwatch()..start());
        if (!_closed && identical(_currentQuota, meter) && result != null) {
          meter._update(result.userinfo);
        }
      } catch (_) {
        // Never discard an established limit on a transient transport failure.
      } finally {
        meter._pending = null;
      }
    }
    await (meter._pending ??= readUsage());
    return session;
  }

  Future<AccountReply?> _readFeed(Uri uri, Stopwatch timer) async {
    for (var i = 0; i <= 3; i++) {
      final left = const Duration(seconds: 20) - timer.elapsed;
      if (left <= Duration.zero || _closed) break;
      final reply = await _send(uri, const {
        'Accept': 'text/plain', 'Cache-Control': 'no-cache',
      }, null, Duration(milliseconds: min(10000, left.inMilliseconds)));
      if (reply.status >= 200 && reply.status < 300) return reply;
      if (reply.status < 300 || reply.status >= 400 || reply.location == null) break;
      final next = _subscription(uri.resolve(reply.location!).toString());
      if (next == null) break;
      uri = next;
    }
    return null;
  }

  Future<(List<ServerPool>, ResidentialQuota?)> _catalog(Object? groups, _Json? residential) async {
    final rows = <({String id, String title, String country, List<String> sources})>[];
    final feeds = <Uri, List<String>>{};
    final home = residential != null && _enabled(residential['enabled'])
        ? _subscription(_field(residential, 'subscription_url')) : null;
    final quota = home == null ? null : (ResidentialQuota(null).._feed = home);
    if (home != null) feeds[home] = [];
    for (final group in _rows(groups)) {
      if (group['status'] != null && !_enabled(group['status'])) continue;
      for (final row in _rows(group['servers'])) {
        if (row['status'] != null && !_enabled(row['status'])) continue;
        final sources = <String>[];
        for (final entry in _rows(row['urls'])) {
          if (!_enabled(entry['status']) || _enabled(entry['chainproxy'])) continue;
          final value = _unwrap(_field(entry, 'url'));
          final uri = _subscription(value);
          if (uri != null) feeds[uri] = [];
          sources.add(value);
        }
        final country = _field(row, 'en_title');
        final title = _field(row, 'title');
        rows.add((
          id: 'vpn-${group['id']}-${row['id'] ?? rows.length}',
          title: title.isEmpty ? country : title, country: country, sources: sources,
        ));
      }
    }

    // Subscriptions are independent. Bound concurrency and preserve API order,
    // allowing an unavailable country to fail without hiding healthy countries.
    final timer = Stopwatch()..start();
    final work = feeds.keys.toList().iterator;
    Future<void> worker() async {
      while (!_closed && timer.elapsed < const Duration(seconds: 20) && work.moveNext()) {
        final uri = work.current;
        try {
          final reply = await _readFeed(uri, timer);
          if (uri == home && reply != null) quota?._update(reply.userinfo);
          feeds[uri] = reply == null ? [] : parseSubscription(reply.body);
        } catch (_) {
          feeds[uri] = [];
        }
      }
    }
    await Future.wait(List.generate(min(3, feeds.length), (_) => worker()));

    final pools = <ServerPool>[];
    for (final row in rows) {
      final unique = <String, String>{};
      for (final source in row.sources) {
        final uri = _subscription(source);
        if (uri == null) {
          _insertLink(unique, source);
        } else {
          for (final link in feeds[uri]!) {
            _insertLink(unique, link);
          }
        }
      }
      if (unique.isNotEmpty) {
        pools.add(ServerPool(id: row.id, title: row.title, country: row.country,
            links: List.unmodifiable(unique.values)));
      }
    }
    final locations = <String, List<String>>{};
    for (final link in feeds[home] ?? const <String>[]) {
      final code = _residentialCode(link);
      if (code != null) locations.putIfAbsent(code, () => []).add(link);
    }
    for (final entry in locations.entries) {
      pools.add(ServerPool(id: 'home-${entry.key}', title: entry.key, country: entry.key,
          links: List.unmodifiable(entry.value), residential: true, quota: quota));
    }
    return (List<ServerPool>.unmodifiable(pools), quota);
  }
}
