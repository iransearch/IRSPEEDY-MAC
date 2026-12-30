import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'catalog.dart';
import 'core.dart';

enum Mode { tunnel, proxy }
enum Phase { idle, starting, connected, stopping }

const control = MethodChannel('com.irspeedy.client.mac/control');

class MacAccount {
  static Future<AccountClient> client() async {
    final id = await control.invokeMethod<String>('installID');
    if (id == null || !RegExp(r'^[0-9A-Fa-f]{32}$').hasMatch(id)) {
      throw const AccountException('شناسهٔ دستگاه دریافت نشد.');
    }
    return AccountClient(deviceToken: id);
  }

  static Future<(String, String)?> read() async {
    final stored = await control.invokeMethod<String>('read');
    if (stored == null) return null;
    final saved = jsonDecode(stored);
    return (saved['name'] as String, saved['password'] as String);
  }

  static Future<void> save(String name, String password) =>
      control.invokeMethod<void>('save', jsonEncode({'name': name, 'password': password}));
  static Future<void> forget() => control.invokeMethod<void>('forget');
}

class Connection extends ChangeNotifier {
  Connection() {
    core = ThroneCore(onUnexpectedExit: () {
      if (mode == Mode.proxy && phase == Phase.connected) _lost();
    });
    catalog = ServerCatalog(cancelTests: core.cancelTests);
  }

  late final ThroneCore core;
  late final ServerCatalog catalog;
  final Stopwatch uptime = Stopwatch();
  Mode mode = Mode.tunnel;
  Phase phase = Phase.idle;
  ServerPool? active;
  String? message;
  Timer? _monitor;
  bool _checking = false;
  int _revision = 0;
  bool _disposed = false;
  Future<void>? _operation;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> recover() async {
    try {
      await core.recover();
    } catch (_) {
      message = 'تنظیمات اتصال قبلی بازیابی نشد. تنظیمات شبکه را بررسی کنید.';
      _notify();
    }
  }

  Future<void> _health(int id) async {
    if (_checking || phase != Phase.connected || id != _revision) return;
    _checking = true;
    try {
      final alive = mode == Mode.tunnel
          ? await control.invokeMethod<bool>('status') == true
          : core.connected;
      if (!alive && id == _revision) _lost();
    } catch (_) {
      if (id == _revision) _lost();
    } finally {
      _checking = false;
    }
  }

  void _lost() {
    message = 'ارتباط قطع شد. دوباره تلاش کنید.';
    unawaited(stop());
  }

  Future<void> start(List<ServerPool> choices, ServerPool? manual, Mode selected) {
    if (phase != Phase.idle || choices.isEmpty) return Future.value();
    final id = ++_revision;
    mode = selected;
    phase = Phase.starting;
    message = null;
    _notify();
    return _operation = _start(id, choices, manual);
  }

  Future<void> _start(int id, List<ServerPool> choices, ServerPool? manual) async {
    try {
      var pool = manual ?? catalog.fastest(choices);
      if (pool == null) {
        pool = await catalog.check(choices, core.test, settleAfter: const Duration(milliseconds: 700));
      }
      if (_revision != id) return;
      if (pool == null) throw StateError('unavailable');
      await catalog.cancel();
      if (_revision != id) return;
      final links = catalog.preferredLinks(pool).take(512).toList();
      if (mode == Mode.tunnel) {
        if (await control.invokeMethod<bool>('start', links) != true) {
          throw StateError('unavailable');
        }
      } else {
        await core.connect(links);
        if (!core.connected) throw StateError('unavailable');
      }
      if (id != _revision) return;
      active = pool;
      uptime..reset()..start();
      phase = Phase.connected;
      _monitor = Timer.periodic(const Duration(seconds: 4), (_) => _health(id));
      _notify();
      return;
    } catch (error) {
      if (id != _revision) return;
      message = switch (error) {
        PlatformException(code: 'approval') =>
          'در تنظیمات مک، فعالیت IRSPEEDY در پس‌زمینه را تأیید کنید و دوباره وصل شوید.',
        PlatformException(code: 'installation') =>
          'برنامه را به پوشهٔ Applications منتقل کنید و مجوز اجرا را بررسی کنید.',
        _ => 'اتصال برقرار نشد. موقعیت دیگری را امتحان کنید.',
      };
      await _release();
      if (id == _revision) _idle();
    }
  }

  void _idle() {
    phase = Phase.idle;
    active = null;
    uptime.stop();
    _notify();
  }

  Future<void> _release() async {
    try {
      if (mode == Mode.tunnel) {
        if (await control.invokeMethod<bool>('stop') != true) throw StateError('stop');
      } else {
        await core.disconnect();
      }
    } catch (_) {
      message = 'قطع اتصال تأیید نشد. تنظیمات شبکه را بررسی کنید.';
    }
  }

  Future<void> stop() {
    if (phase == Phase.stopping) return _operation ?? Future.value();
    if (phase == Phase.idle) return catalog.cancel();
    _revision++;
    _monitor?.cancel();
    phase = Phase.stopping;
    _notify();
    return _operation = _stop(_operation);
  }

  Future<void> _stop(Future<void>? previous) async {
    await catalog.cancel();
    await _release();
    await previous;
    _idle();
  }

  @override
  void dispose() {
    _disposed = true;
    _monitor?.cancel();
    catalog.dispose();
    super.dispose();
  }
}
