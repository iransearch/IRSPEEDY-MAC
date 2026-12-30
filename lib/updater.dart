import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The native updater owns authenticated requests, artifact checks and the
/// staged app. Dart receives only bounded version strings and status codes.
class MacUpdates extends ChangeNotifier {
  MacUpdates({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('com.irspeedy.client.mac/control');

  final MethodChannel _channel;
  static const interval = Duration(minutes: 30);
  Timer? _timer;
  bool _alive = true, _started = false;
  bool automatic = true, checking = false, downloading = false, confirming = false, installing = false;
  bool rolledBack = false;
  String? available;
  String status = 'idle';

  bool get busy => checking || downloading || installing;
  void _changed() { if (_alive) notifyListeners(); }

  Future<void> start() async {
    if (_started || !_alive) return;
    _started = true;
    try {
      rolledBack = await _channel.invokeMethod<String>('updateStarted') == 'rollback';
      final enabled = await _channel.invokeMethod<bool>('automaticUpdates');
      if (!_alive) return;
      automatic = enabled ?? true;
      _schedule();
      if (automatic) await check();
    } catch (_) {
      status = 'unavailable';
    }
    _changed();
  }

  void _schedule() {
    _timer?.cancel();
    if (automatic && _alive) {
      _timer = Timer.periodic(interval, (_) { if (!busy) unawaited(check()); });
    }
  }

  Future<void> setAutomatic(bool value) async {
    if (await _channel.invokeMethod<bool>('automaticUpdates', value) != value) {
      throw StateError('preference');
    }
    if (!_alive) return;
    automatic = value;
    _schedule();
    _changed();
    if (value) await check();
  }

  Future<void> check() async {
    if (busy || !_alive) return;
    checking = true;
    _changed();
    String? reply;
    try {
      reply = await _channel.invokeMethod<String>('checkUpdate');
    } catch (_) {}
    if (!_alive) return;
    final offer = RegExp(r'^available:([0-9]{1,18}\.[0-9]{1,18}\.[0-9]{1,18})$').firstMatch(reply ?? '');
    available = offer?[1];
    status = offer != null ? 'available' : switch (reply) {
      'current' => 'current',
      'manual' => 'manual',
      _ => 'unavailable',
    };
    checking = false;
    _changed();
  }

  Future<String> install({
    required bool Function() canInstall,
    required Future<bool> Function(String version) confirm,
  }) async {
    final version = available;
    if (busy || !_alive || version == null || !canInstall()) return 'blocked';
    downloading = true;
    _changed();
    bool staged = false;
    try {
      final result = await _channel.invokeMethod<String>('prepareUpdate', version);
      if (result == null || !result.startsWith('staged:')) {
        return switch (result) {
          'ready' => 'ready',
          'older' => 'older',
          'failed' => 'failed',
          _ => 'rejected',
        };
      }
      staged = true;
      if (result != 'staged:$version') return 'rejected';
      if (!_alive || !canInstall()) return 'blocked';
      // Approval can remain open indefinitely. Keep the transaction locked
      // without animating a download that has already finished.
      confirming = true;
      _changed();
      try {
        if (!await confirm(version)) return 'cancelled';
      } finally {
        confirming = false;
        _changed();
      }
      // Account refresh, expiry, logout or a connection from the menu bar
      // may have started while a transfer or confirmation was pending.
      if (!_alive || !canInstall()) return 'blocked';
      installing = true;
      _changed();
      if (await _channel.invokeMethod<bool>('installUpdate', version) != true) {
        installing = false;
        return 'failed';
      }
      return 'installing';
    } catch (_) {
      installing = false;
      return 'failed';
    } finally {
      if (staged && !installing) {
        try { await _channel.invokeMethod<bool>('discardUpdate'); } catch (_) {}
      }
      downloading = false;
      _changed();
    }
  }

  @override
  void dispose() {
    _alive = false;
    _timer?.cancel();
    super.dispose();
  }
}
