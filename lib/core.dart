import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import 'policy.dart';

class ProxyUnavailable implements Exception {}
class ProxyRestoreFailed implements Exception {}

/// Only the lease may be waiting for macOS network approval.
Future<void> waitForProxyLease(Future<String> leaseReady, Future<int> engineExit) async {
  final status = await Future.any([
    leaseReady.onError<TimeoutException>((_, __) => ''),
    engineExit.then((_) => ''),
  ]);
  if (status != 'READY') throw ProxyUnavailable();
}

/// One request at a time. A late or unexpected reply must never acknowledge a
/// subsequent connection. Only IDLE confirms that macOS settings were restored.
class ProxySession {
  ProxySession(this._send);

  final Future<void> Function(String) _send;
  Completer<String>? _pending;
  void Function()? onLost;
  bool _active = false, _closed = false;
  bool get active => _active && !_closed;

  void receive(String line) {
    final pending = _pending;
    if (pending == null || pending.isCompleted) {
      close();
    } else {
      pending.complete(line);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete('');
    onLost?.call();
    onLost = null;
  }

  Future<String> acquire(int port) {
    if (port < 1024 || port > 65535 || _active) return Future.value('');
    return _exchange('$port', 'READY', 90);
  }

  Future<bool> release() async =>
      active && await _exchange('STOP', 'IDLE', 8) == 'IDLE';

  Future<String> _exchange(String command, String expected, int seconds) async {
    if (_closed || _pending != null) return '';
    final pending = _pending = Completer<String>();
    try {
      await _send(command).timeout(const Duration(seconds: 4));
      final response = await pending.future.timeout(Duration(seconds: seconds));
      if (!_closed && response == expected) {
        _active = response == 'READY';
        return response;
      }
    } catch (_) {
      // The owner will close the failed helper and recover its journal.
    } finally {
      _pending = null;
    }
    close();
    return '';
  }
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
  _Child(this.process, {bool session = false}) {
    if (session) {
      proxy = ProxySession((command) async {
        process.stdin.writeln(command);
        await process.stdin.flush();
      });
    }
    // Drain both streams. Some upstream diagnostics include private material.
    process.stderr.listen((_) {}, onError: (_) {});
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          if (proxy != null) {
            proxy!.receive(line);
          } else if (!_first.isCompleted) {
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
  ProxySession? proxy;
  Traffic traffic = Traffic.zero;
  final heartbeat = Stopwatch();
  final _first = Completer<String>();
  Future<int>? _closing;
  Future<bool>? _writing;
  bool exited = false;

  void _eof() {
    proxy?.close();
    if (!_first.isCompleted) _first.complete('');
  }

  Future<String> ready(int seconds) =>
      _first.future.timeout(Duration(seconds: seconds));

  Future<int> close() => _closing ??= _close();

  // Path, power and UI events can arrive together. IOSink cannot accept a
  // second write during flush. Bind each queue to this process, never its successor.
  Future<bool> writeCommand(String value) {
    if (_closing != null || exited) return Future.value(false);
    final previous = _writing;
    Future<bool> write() async {
      if (previous != null) await previous;
      if (_closing != null || exited) return false;
      try {
        process.stdin.writeln(value);
        await process.stdin.flush().timeout(const Duration(seconds: 4));
        return !exited;
      } catch (_) {
        return false;
      }
    }
    return _writing = write();
  }

  Future<int> _close() async {
    try {
      await _writing?.timeout(const Duration(seconds: 1));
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

// The same bounded format is enforced at both ends of tunnel XPC. Proxy
// sessions write to the child's stdin directly, without crossing XPC.
String? environmentMode(String command) {
  if (command.length > 22 || !command.startsWith('ENV ')) return null;
  final fields = command.split(' ');
  if (fields.length != 3 || !const {'ON', 'OFF', 'SLEEP', 'OFFLINE'}.contains(fields[1])) return null;
  final generation = int.tryParse(fields[2], radix: 10);
  if (generation == null || generation < 0 || generation > 0xffffffff ||
      generation.toString() != fields[2]) return null;
  return fields[1];
}

/// One engine per connection. Only a restored, idle proxy helper may be reused.
class ThroneCore {
  ThroneCore({required this.onUnexpectedExit});

  static const _control = MethodChannel('com.irspeedy.client.mac/control');
  @visibleForTesting
  Future<Process> Function(String, List<String>)? testLauncher;
  final void Function() onUnexpectedExit;
  final Set<_Child> _tests = {};
  int _testsEpoch = 0;
  int _sessionEpoch = 0;
  _Child? _engine;
  _Child? _preferences;
  _Child? _idleLease;
  bool _serviceLease = false;
  bool _unexpectedRestoreFailure = false;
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
    if (child == null || !connected || value.length > 512 || value.contains('\n') ||
        value.contains('\r') || (value.startsWith('ENV') && environmentMode(value) == null)) return false;
    return await child.writeCommand(value) && child == _engine && connected;
  }

  bool get connected =>
      _active && _engine?.exited == false && (_serviceLease || _preferences?.proxy?.active == true) &&
      _engine!.heartbeat.elapsed < const Duration(seconds: 25);

  Future<bool> proxyHealthy() async {
    if (!connected || !_serviceLease) return connected;
    final epoch = _sessionEpoch;
    final active = await _control.invokeMethod<bool>('proxyActive').timeout(const Duration(seconds: 8));
    return active == true && epoch == _sessionEpoch && connected;
  }

  Future<_Child> _spawn(String name, [List<String> args = const []]) async {
    final session = name == 'ProxyLease' && args.contains('--session');
    final launcher = testLauncher;
    if (launcher != null) return _Child(await launcher(name, args), session: session);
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
    ), session: session);
  }

  Future<void> recover() async {
    if (_engine != null || _preferences != null) return;
    // Only the unprivileged helper can recover a legacy, user-owned journal.
    // A normal installed launch must never start it to request authorization.
    final home = Platform.environment['HOME'];
    if (home == null || !home.startsWith('/')) return;
    final journal = '$home/Library/Application Support/IRSPEEDY/proxy-lease.plist';
    final type = await FileSystemEntity.type(journal, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.file) throw StateError('Recovery failed');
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

  Future<void> connect(List<String> links, Map<String, dynamic> policy) =>
      _connect(links, policy, temporary: false);

  Future<void> connectTemporaryProxy(List<String> links, Map<String, dynamic> policy) =>
      _connect(links, policy, temporary: true);

  Future<void> _connect(List<String> links, Map<String, dynamic> policy, {required bool temporary}) async {
    await disconnect();
    final data = encodePool(links, policy);
    final epoch = ++_sessionEpoch;
    if (!temporary && _idleLease != null) await closeProxySession();
    if (epoch != _sessionEpoch) throw StateError('Cancelled');
    final engine = await _spawn('ThroneCore');
    if (epoch != _sessionEpoch) {
      await engine.close();
      throw StateError('Cancelled');
    }
    _engine = engine;
    try {
      final (port, _) = await _prepare(engine, data);
      if (epoch != _sessionEpoch) throw StateError('Cancelled');
      if (temporary) {
        final previous = _idleLease;
        _idleLease = null;
        final lease = previous != null && !previous.exited
            ? previous : await _spawn('ProxyLease', ['--session']);
        if (epoch != _sessionEpoch) {
          await lease.close();
          throw StateError('Cancelled');
        }
        _preferences = lease;
        final session = lease.proxy!;
        await waitForProxyLease(session.acquire(port), engine.process.exitCode);
        if (lease.exited || !session.active) throw ProxyUnavailable();
      } else {
        // Mark ownership before sending so cancellation also stops an
        // in-flight approval. Never send profiles or credentials over XPC.
        _serviceLease = true;
        final started = await Future.any<bool>([
          _control.invokeMethod<bool>('startProxy', {'port': port, 'pid': engine.process.pid})
              .timeout(const Duration(seconds: 120), onTimeout: () => throw PlatformException(code: 'service'))
              .then((ok) => ok == true),
          engine.process.exitCode.then((_) => false),
        ]);
        if (!started) throw ProxyUnavailable();
      }
      if (epoch != _sessionEpoch || engine.exited) throw ProxyUnavailable();
      engine.heartbeat.start();
      _active = true;
      Future<void> lost() async {
        if (epoch != _sessionEpoch) return;
        try {
          await disconnect();
        } catch (_) {
          // Propagate loss of restoration confirmation to Connection._release.
          _unexpectedRestoreFailure = true;
        }
        onUnexpectedExit();
      }
      _preferences?.proxy?.onLost = () => unawaited(lost());
      unawaited(engine.process.exitCode.then((_) => lost()));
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
    if (_unexpectedRestoreFailure) {
      _unexpectedRestoreFailure = false;
      throw ProxyRestoreFailed();
    }
    final engine = _engine;
    final preferences = _preferences;
    _engine = null;
    _preferences = null;
    try {
      // Restore system settings before taking away their current listener.
      if (_serviceLease) {
        _serviceLease = false;
        bool? stopped;
        try {
          stopped = await _control.invokeMethod<bool>('stop').timeout(const Duration(seconds: 16));
        } catch (_) {
          // A lost channel cannot confirm restoration of the previous settings.
        }
        if (stopped != true) throw ProxyRestoreFailed();
      } else if (preferences != null) {
        final session = preferences.proxy!;
        session.onLost = null;
        if (await session.release() && !preferences.exited) {
          _idleLease = preferences;
        } else if (await preferences.close() != 0) {
          await recover();
        }
      }
    } finally {
      await engine?.close();
    }
  }

  /// Called after disconnect on logout and quit. On a crash, pipe EOF makes
  /// the helper perform the same restoration and free its AuthorizationRef.
  Future<void> closeProxySession() async {
    await _closing;
    final idle = _idleLease;
    _idleLease = null;
    await idle?.close();
  }
}
