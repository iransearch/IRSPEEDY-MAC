import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Raised only before the request hands any payload to HttpClient.
class BeforeSend implements Exception {}

typedef Lookup = Future<List<String>> Function(Uri url, Duration timeout);
typedef Attempt<T> = Future<T> Function(InternetAddress? address, Duration timeout);

bool isPublicAddress(String text) {
  if (text.contains('%')) return false;
  final ip = InternetAddress.tryParse(text);
  if (ip == null) return false;
  final b = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv6) {
    return (b.first & 0xe0) == 0x20 &&
        !(b[0] == 0x20 && b[1] == 1 && b[2] == 0x0d && b[3] == 0xb8) &&
        !(b[0] == 0x20 && b[1] == 2) &&
        !(b[0] == 0x3f && b[1] == 0xff && b[2] < 16);
  }
  return ![0, 10, 127].contains(b[0]) && b[0] < 224 &&
      !(b[0] == 169 && b[1] == 254) &&
      !(b[0] == 172 && b[1] >= 16 && b[1] <= 31) &&
      !(b[0] == 192 && (b[1] == 168 ||
          (b[1] == 0 && (b[2] == 0 || b[2] == 2)) ||
          (b[1] == 88 && b[2] == 99))) &&
      !(b[0] == 100 && b[1] >= 64 && b[1] <= 127) &&
      !(b[0] == 198 && (b[1] == 18 || b[1] == 19 || (b[1] == 51 && b[2] == 100))) &&
      !(b[0] == 203 && b[1] == 0 && b[2] == 113);
}

String _dnsName(Object? text) => text is String
    ? text.toLowerCase().replaceFirst(RegExp(r'\.$'), '') : '';

/// Only accept public answers owned by the echoed question or its CNAME chain.
List<String> parseDnsAnswers(Object? decoded, String host, int type) {
  if (decoded is! Map || decoded['Status'] != 0 || decoded['TC'] == true) return [];
  final questions = decoded['Question'], answers = decoded['Answer'];
  if (questions is! List || questions.length != 1 || questions.first is! Map ||
      questions.first['type'] != type || _dnsName(questions.first['name']) != host ||
      answers is! List || answers.length > 128) return [];
  final owners = {host};
  final records = answers.whereType<Map>();
  for (var depth = 0; depth < 8; depth++) {
    final extra = <String>{};
    for (final row in records) {
      if (row['type'] == 5 && owners.contains(_dnsName(row['name']))) {
        final alias = _dnsName(row['data']);
        if (alias.isNotEmpty && !owners.contains(alias)) extra.add(alias);
      }
    }
    if (extra.isEmpty) break;
    owners.addAll(extra);
  }
  final family = type == 1 ? InternetAddressType.IPv4 : InternetAddressType.IPv6;
  return [
    for (final row in records)
      if (row['type'] == type && owners.contains(_dnsName(row['name'])) &&
          row['data'] is String && isPublicAddress(row['data']) &&
          InternetAddress.tryParse(row['data'])?.type == family) row['data'] as String,
  ];
}

/// A connection factory replaces HttpClient's entire dialer, including TLS.
/// Keep the original URL, SNI and certificate name while overriding only TCP.
void useVerifiedAddress(HttpClient client, Uri origin, InternetAddress address) {
  client.findProxy = (_) => 'DIRECT';
  client.connectionFactory = (uri, proxy, port) async {
    if (uri != origin || !uri.isScheme('https') || proxy != null || port != null ||
        !isPublicAddress(address.address)) throw BeforeSend();
    final task = await Socket.startConnect(address, uri.port);
    var cancelled = false;
    Socket? socket;
    Future<Socket> connect() async {
      final tcp = await task.socket;
      socket = tcp;
      if (!cancelled) {
        final secure = await SecureSocket.secure(tcp, host: uri.host);
        socket = secure;
        if (!cancelled) return secure;
      }
      socket?.destroy();
      throw BeforeSend();
    }
    return ConnectionTask.fromSocket(connect(), () {
      cancelled = true;
      if (socket == null) {
        task.cancel();
      } else {
        try { socket?.destroy(); } catch (_) {}
      }
    });
  };
}

class _Answer {
  _Answer(this.addresses, this.until);
  final List<InternetAddress> addresses;
  final Duration until;
}

/// Only DNS questions race. Credential-bearing HTTPS requests stay sequential.
/// Resolver results and timeouts are shared for at most five minutes in memory.
class LoginDns {
  LoginDns({Lookup? query, Duration Function()? now})
      : _query = query, _now = now ?? _elapsed;

  static final _clock = Stopwatch()..start();
  static Duration _elapsed() => _clock.elapsed;
  static const _ttl = Duration(minutes: 5);
  final Duration Function() _now;
  final Lookup? _query;
  final _answers = <String, _Answer>{};
  final _timeouts = <String, Duration>{};
  final _active = <HttpClient>{};
  final _cancelled = Completer<void>();
  bool get _closed => _cancelled.isCompleted;

  void close() {
    if (!_closed) _cancelled.complete();
    for (final client in _active) {
      client.close(force: true);
    }
    _active.clear();
    _answers.clear();
    _timeouts.clear();
  }

  Future<List<String>> _fetch(Uri url, HttpClient client) async {
    final request = await client.getUrl(url);
    request.followRedirects = false;
    request.headers.set('Accept', 'application/dns-json');
    final response = await request.close();
    if (response.statusCode != 200 || response.contentLength > 32768) return [];
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 32768) return [];
      bytes.add(chunk);
    }
    return parseDnsAnswers(jsonDecode(utf8.decode(bytes.takeBytes())),
        url.queryParameters['name']!, url.queryParameters['type'] == 'A' ? 1 : 28);
  }

  Future<_Answer?> _lookup(String host, Duration left) async {
    final timeout = Duration(milliseconds: min(5000, left.inMilliseconds));
    if (_closed || timeout.inMilliseconds < 100) return null;
    final winner = Completer<_Answer?>();
    final running = <HttpClient>{};
    final paths = {'8.8.8.8': '/resolve', '1.1.1.1': '/dns-query'};
    Future<void> one(Uri url) async {
      final id = url.host + url.queryParameters['type']!;
      if ((_timeouts[id] ?? Duration.zero) > _now()) return;
      final lookup = _query;
      final client = lookup == null ? HttpClient() : null;
      if (client != null) {
        client.connectionTimeout = timeout;
        client.findProxy = (_) => 'DIRECT';
        _active.add(client);
        running.add(client);
      }
      try {
        final records = await (lookup?.call(url, timeout) ?? _fetch(url, client!)).timeout(timeout);
        if (_closed || winner.isCompleted) return;
        final addresses = records.where(isPublicAddress).map(InternetAddress.new)
            .toSet().take(4).toList(growable: false);
        if (addresses.isNotEmpty) winner.complete(_Answer(addresses, _now() + _ttl));
      } on TimeoutException {
        if (!_closed && !winner.isCompleted) _timeouts[id] = _now() + _ttl;
      } catch (_) {
        // Empty and malformed replies cannot win the DNS race.
      } finally {
        client?.close(force: true);
        _active.remove(client);
        running.remove(client);
      }
    }
    final queries = [
      for (final path in paths.entries)
        for (final type in ['A', 'AAAA'])
          one(Uri.https(path.key, path.value, {'name': host, 'type': type})),
    ];
    unawaited(Future.wait(queries).then((_) {
      if (!winner.isCompleted) winner.complete(null);
    }));
    final answer = await Future.any<_Answer?>([
      winner.future, _cancelled.future.then<_Answer?>((_) => null),
    ]);
    if (!winner.isCompleted) winner.complete(null);
    for (final client in running) {
      client.close(force: true);
    }
    if (answer != null && !_closed) _answers[host] = answer;
    return answer;
  }

  Future<T> dispatch<T>(String host, Duration budget, Attempt<T> send) async {
    final clock = Stopwatch()..start();
    Duration left() => budget - clock.elapsed;
    if (_closed || budget <= Duration.zero) throw BeforeSend();
    // Bound the system connection stage inside the caller. A slow response
    // after dispatch never authorizes switching DNS or replaying a POST.
    try {
      return await send(null, budget);
    } on BeforeSend {
      if (_closed) rethrow;
    }
    final tried = <InternetAddress>{};
    final cache = _answers[host];
    var answer = cache != null && cache.until > _now() ? cache : null;
    final cached = answer != null;
    for (var pass = 0; pass <= (cached ? 1 : 0); pass++) {
      if (_closed || left().inMilliseconds < 300) break;
      answer ??= await _lookup(host, left() - const Duration(milliseconds: 200));
      if (answer == null || _closed) break;
      for (final address in answer.addresses.take(2)) {
        if (_closed || left().inMilliseconds < 200) break;
        if (!tried.add(address)) continue;
        try {
          return await send(address, left());
        } on BeforeSend {
          // A cached result may be stale. Refresh it once if the budget allows.
        }
      }
      if (identical(_answers[host], answer)) _answers.remove(host);
      answer = null;
    }
    throw BeforeSend();
  }
}
