import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'policy.dart';

class ProxyUnavailable implements Exception {}

/// Only the lease may be waiting for macOS network approval.
Future<void> waitForProxyLease(Future<String> leaseReady, Future<int> engineExit) async {
  final status = await Future.any([
    leaseReady.onError<TimeoutException>((_, __) => ''),
    engineExit.then((_) => ''),
  ]);
  if (status != 'READY') throw ProxyUnavailable();
}

/// Only the macOS helpers interpret links. No command line or file contains them.
List<int> encodePool(List<String> links, [Map<String, dynamic>? policy]) {
  if (links.isEmpty ||
      links.length > 512 ||
      links.any((s) => s.isEmpty || s.length > 262144 || s.contains('\n'))) {
    throw const FormatException('Invalid pool');
  }
  final body = policy == null ? links : {'links': links, 'policy': policy};
  final bytes = utf8.encode('${jsonEncode(body)}\n');
  if (bytes.length > 8 * 1024 * 1024) {
    throw const FormatException('Invalid pool');
  }
  return bytes;
}

class _Child {
  _Child(this.process) {
    // Drain both streams. Some upstream diagnostics include private material.
    process.stderr.listen((_) {}, onError: (_) {});
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          if (!_first.isCompleted) {
            _first.complete(line);
          } else {
            final record = Traffic.parse(line);
            if (record != null) {
              traffic = record;
              heartbeat.reset();
            } else if (line.length <= 65536) {
              final key = line.split(' ').first;
              if (const {'APPS', 'LOCATION', 'SHARE', 'CHECK'}.contains(key)) updates[key] = line;
            }
          }
        }, onError: (_) => _eof(), onDone: _eof);
    unawaited(process.exitCode.then((_) {
      exited = true;
      _eof();
    }));
    unawaited(process.stdin.done.catchError((_) {}));
  }

  final updates = <String, String>{};
  final Process process;
  Traffic traffic = Traffic.zero;
  final heartbeat = Stopwatch();
  final _first = Completer<String>();
  Future<int>? _closing;
  bool exited = false;

  void _eof() {
    if (!_first.isCompleted) _first.complete('');
  }

  Future<String> ready(int seconds) =>
      _first.future.timeout(Duration(seconds: seconds));

  Future<int> close() => _closing ??= _close();

  Future<int> _close() async {
    try {
      await process.stdin.close().timeout(const Duration(seconds: 1));
    } catch (_) {
      if (!exited) process.kill();
    }
    return process.exitCode.timeout(const Duration(seconds: 8), onTimeout: () {
      process.kill(ProcessSignal.sigkill);
      return -1;
    });
  }
}

/// One process per session. A latency check never touches network preferences.
class ThroneCore {
  ThroneCore({required this.onUnexpectedExit});

  final void Function() onUnexpectedExit;
  final Set<_Child> _tests = {};
  int _testsEpoch = 0;
  int _sessionEpoch = 0;
  _Child? _engine;
  _Child? _preferences;
  bool _active = false;
  Future<void>? _closing;

  Traffic get traffic => _engine?.traffic ?? Traffic.zero;

  List<String> takeUpdates() {
    final pending = _engine?.updates;
    if (pending == null) return const [];
    final result = pending.values.toList();
    pending.clear();
    return result;
  }

  Future<bool> command(String value) async {
    final child = _engine;
    if (child == null || !connected || value.length > 512 || value.contains('\n')) return false;
    child.process.stdin.writeln(value);
    await child.process.stdin.flush().timeout(const Duration(seconds: 4));
    return child == _engine && connected;
  }

  bool get connected =>
      _active && _engine?.exited == false && _preferences?.exited == false &&
      _engine!.heartbeat.elapsed < const Duration(seconds: 25);

  Future<_Child> _spawn(String name, [List<String> args = const []]) async {
    if (!Platform.isMacOS) throw UnsupportedError('macOS required');
    final contents = File(Platform.resolvedExecutable).parent.parent;
    return _Child(await Process.start(
      '${contents.path}/Helpers/$name',
      args,
      includeParentEnvironment: false,
      environment: {
        'PATH': '/usr/bin:/bin:/usr/sbin:/sbin',
        if (Platform.environment['HOME'] case final String home) 'HOME': home,
      },
    ));
  }

  Future<void> recover() async {
    if (_engine != null || _preferences != null) return;
    final child = await _spawn('ProxyLease', ['--recover']);
    final code = await child.process.exitCode.timeout(
      const Duration(seconds: 90),
      onTimeout: () => child.close(),
    );
    if (code != 0) throw StateError('Recovery failed');
  }

  Future<(int, int)> _prepare(_Child child, List<int> data) async {
    child.process.stdin.add(data);
    await child.process.stdin.flush().timeout(const Duration(seconds: 4));
    final result = await child.ready(22);
    final match = RegExp(r'^READY ([0-9]{1,5}) ([0-9]+)$').firstMatch(result);
    if (match == null || child.exited) throw StateError('Unavailable');
    final port = int.parse(match[1]!);
    final elapsed = int.parse(match[2]!);
    if (port < 1024 || port > 65535 || elapsed < 1) {
      throw StateError('Unavailable');
    }
    return (port, elapsed);
  }

  Future<int?> test(String link) async {
    final epoch = _testsEpoch;
    _Child? child;
    try {
      final data = encodePool([link]);
      child = await _spawn('ThroneCore');
      if (epoch != _testsEpoch) return null;
      _tests.add(child);
      final (_, ms) = await _prepare(child, data);
      return epoch == _testsEpoch ? ms : null;
    } catch (_) {
      return null;
    } finally {
      if (child != null) {
        _tests.remove(child);
        await child.close();
      }
    }
  }

  Future<void> cancelTests() async {
    _testsEpoch++;
    final pending = _tests.toList();
    _tests.clear();
    await Future.wait(pending.map((p) => p.close()));
  }

  Future<void> connect(List<String> links, Map<String, dynamic> policy) async {
    await disconnect();
    final data = encodePool(links, policy);
    final epoch = ++_sessionEpoch;
    final engine = await _spawn('ThroneCore');
    if (epoch != _sessionEpoch) {
      await engine.close();
      throw StateError('Cancelled');
    }
    _engine = engine;
    try {
      final (port, _) = await _prepare(engine, data);
      if (epoch != _sessionEpoch) throw StateError('Cancelled');
      final lease = await _spawn('ProxyLease', ['$port']);
      if (epoch != _sessionEpoch) {
        await lease.close();
        throw StateError('Cancelled');
      }
      _preferences = lease;
      await waitForProxyLease(lease.ready(90), engine.process.exitCode);
      if (epoch != _sessionEpoch || engine.exited || lease.exited) {
        throw ProxyUnavailable();
      }
      engine.heartbeat.start();
      _active = true;
      unawaited(Future.any([engine.process.exitCode, lease.process.exitCode])
          .then((_) async {
        if (epoch != _sessionEpoch) return;
        try {
          await disconnect();
        } catch (_) {
          // The journal remains available to recover() on the next launch.
        }
        onUnexpectedExit();
      }));
    } catch (_) {
      if (epoch == _sessionEpoch) await disconnect();
      rethrow;
    }
  }

  Future<void> disconnect() {
    final existing = _closing;
    if (existing != null) return existing;
    _sessionEpoch++;
    _active = false;
    return _closing = _stop().whenComplete(() => _closing = null);
  }

  Future<void> _stop() async {
    final engine = _engine;
    final preferences = _preferences;
    _engine = null;
    _preferences = null;
    try {
      // Restore system settings before taking away their current listener.
      if (preferences != null && await preferences.close() != 0) {
        await recover();
      }
    } finally {
      await engine?.close();
    }
  }
}
