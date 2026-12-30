import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'catalog.dart';
import 'core.dart';
import 'policy.dart';
import 'maintenance.dart';

enum Mode { tunnel, proxy }
enum Phase { idle, starting, connected, reconnecting, stopping }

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
  Connection({this.interval = const Duration(seconds: 2),
      this.delays = const [2, 4, 8, 15, 30, 45]}) {
    core = ThroneCore(onUnexpectedExit: () {
      if (mode == Mode.proxy) _lost();
    });
    catalog = ServerCatalog(cancelTests: core.cancelTests);
  }

  final Duration interval;
  final List<int> delays;
  late ThroneCore core;
  late final ServerCatalog catalog;
  final Stopwatch uptime = Stopwatch();
  Mode mode = Mode.tunnel;
  Phase phase = Phase.idle;
  ServerPool? active;
  String? message;
  RoutePreferences preferences = const RoutePreferences();
  Sharing? sharing;
  Traffic traffic = Traffic.zero;
  Traffic _previous = Traffic.zero;
  List<String> aiLinks = const [];
  List<ServerPool> _choices = const [];
  String? _manual;
  Timer? _monitor, _timer;
  Completer<void>? _wake;
  int _revision = 0, _retry = 0, _configuration = 0;
  bool _disposed = false, _checking = false;
  Future<void>? _operation;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> recover() async {
    try {
      final stored = await control.invokeMethod<String>('preferences');
      if (stored != null) preferences = RoutePreferences.parse(stored);
    } catch (_) {
      message = 'تنظیمات ذخیره‌شده خوانده نشد. تنظیمات اتصال را بررسی کنید.';
    }
    try {
      await core.recover();
    } catch (_) {
      message = 'تنظیمات اتصال قبلی بازیابی نشد. تنظیمات شبکه را بررسی کنید.';
    }
    _notify();
  }

  Future<void> configure(RoutePreferences values, Sharing? share) async {
    if (phase != Phase.idle) throw StateError('Busy');
    final ticket = ++_configuration;
    final normalized = RoutePreferences.parse(values.save());
    if (await control.invokeMethod<bool>('savePreferences', normalized.save()) != true ||
        phase != Phase.idle || _disposed || ticket != _configuration) throw StateError('Unavailable');
    preferences = normalized;
    sharing = share;
    message = null;
    _notify();
  }

  void updateAccount(AccountSession? account) {
    aiLinks = account?.aiLinks ?? const [];
    if (account == null) {
      _configuration++;
      _choices = const [];
      sharing = null;
    } else if (_choices.isNotEmpty) {
      final residential = _choices.first.residential;
      _choices = account.pools.where((p) => p.residential == residential).toList();
    }
  }

  Future<void> _health(int id) async {
    if (_checking || phase != Phase.connected || id != _revision) return;
    _checking = true;
    try {
      final net = sharing?.network;
      if (net != null && !await net.present()) {
        if (id == _revision) {
          message = 'شبکه تغییر کرد. برای اشتراک دوباره شبکه را انتخاب کنید.';
          await stop();
        }
        return;
      }
      final sample = mode == Mode.tunnel
          ? Traffic.parse(await control.invokeMethod<String>('traffic') ?? '')
          : core.connected ? core.traffic : null;
      if (id != _revision) return;
      if (sample == null) { _lost(); return; }
      traffic = _previous.plus(sample);
      if (uptime.elapsed.inMinutes >= 2 && sample.failures == 0) _retry = 0;
      _notify();
    } catch (_) {
      if (id == _revision) _lost();
    } finally {
      _checking = false;
    }
  }

  void _lost() {
    if (_disposed || phase != Phase.connected) return;
    unawaited(Maintenance.report(Fault.core));
    _monitor?.cancel();
    uptime.stop();
    // Never re-open a network listener or a hotspot after an unexpected loss.
    if (!preferences.reconnect || sharing != null || _retry >= delays.length) {
      message = sharing != null ? 'اتصال قطع شد. اشتراک را دوباره بررسی کنید.' : 'ارتباط قطع شد. دوباره تلاش کنید.';
      unawaited(stop());
      return;
    }
    final id = ++_revision;
    _previous = traffic;
    phase = Phase.reconnecting;
    _notify();
    _operation = _reconnect(id);
  }

  Future<void> _reconnect(int id) async {
    if (!await _release() || _revision != id) {
      if (_revision == id) _idle();
      return;
    }
    while (_retry < delays.length && id == _revision) {
      final wake = _wake = Completer<void>();
      _timer = Timer(Duration(seconds: delays[_retry++]), () => wake.complete());
      await wake.future;
      _wake = null;
      if (id != _revision) return;
      if (_manual == null) await catalog.clear();
      if (id != _revision || await _attempt(id)) return;
    }
    if (id == _revision) {
      message = 'اتصال دوباره برقرار نشد. شبکه یا موقعیت دیگری را امتحان کنید.';
      _idle();
    }
  }

  Future<void> start(List<ServerPool> choices, ServerPool? manual, Mode selected) {
    if (phase != Phase.idle || choices.isEmpty || _disposed) return Future.value();
    if (selected == Mode.proxy && (preferences.requiresTunnel || sharing?.hotspot == true)) {
      message = 'با تنظیمات فعلی، اتصال کامل را انتخاب کنید.';
      _notify();
      return Future.value();
    }
    final id = ++_revision;
    _manual = manual?.id;
    _choices = choices;
    _retry = 0;
    traffic = _previous = Traffic.zero;
    mode = selected;
    phase = Phase.starting;
    message = null;
    _notify();
    return _operation = _attempt(id).then<void>((_) {});
  }

  Future<bool> _attempt(int id) async {
    try {
      final manual = _manual;
      var pool = manual == null ? catalog.fastest(_choices)
          : _choices.where((p) => p.id == manual).firstOrNull;
      if (pool == null && manual == null && _choices.isNotEmpty) {
        pool = await catalog.check(_choices, core.test, settleAfter: const Duration(milliseconds: 700));
      }
      if (_revision != id) return true;
      if (pool == null) throw StateError('Unavailable');
      await catalog.cancel();
      final share = sharing;
      if (share != null && !await share.network.present()) throw const SocketChanged();
      if (_revision != id) return true;
      final links = catalog.preferredLinks(pool).take(512).toList();
      final policy = preferences.policy(aiLinks, share);
      if (mode == Mode.tunnel) {
        final request = utf8.decode(encodePool(links, policy)).trimRight();
        if (await control.invokeMethod<bool>('start', request) != true) throw StateError('Unavailable');
      } else {
        await core.connect(links, policy);
        if (!core.connected) throw StateError('Unavailable');
      }
      if (id != _revision) return true;
      active = pool;
      uptime..reset()..start();
      phase = Phase.connected;
      _monitor = Timer.periodic(interval, (_) => _health(id));
      _notify();
      return true;
    } catch (error) {
      if (id != _revision) return true;
      final reason = switch (error) {
        PlatformException(code: 'apps') => 'یک برنامه جابه‌جا یا حذف شده است. فهرست برنامه‌ها را دوباره انتخاب کنید.',
        PlatformException(code: 'approval') =>
          'در تنظیمات مک، فعالیت IRSPEEDY در پس‌زمینه را تأیید کنید و دوباره وصل شوید.',
        PlatformException(code: 'installation') =>
          'برنامه را به پوشهٔ Applications منتقل کنید و مجوز اجرا را بررسی کنید.',
        SocketChanged() => 'شبکهٔ انتخاب‌شده در دسترس نیست. اشتراک را دوباره تنظیم کنید.',
        ProxyUnavailable() => 'مجوز شبکه و تنظیمات پروکسی قبلی را بررسی کنید.',
        _ => null,
      };
      final released = await _release();
      if (id != _revision) return true;
      if (released && reason == null && phase == Phase.reconnecting) return false;
      if (released) message = reason ?? 'اتصال برقرار نشد. موقعیت یا تنظیمات اتصال را بررسی کنید.';
      _idle();
      return true;
    }
  }

  void _idle() {
    phase = Phase.idle;
    active = null;
    sharing = null;
    _choices = const [];
    _manual = null;
    uptime.stop();
    _notify();
  }

  Future<bool> _release() async {
    try {
      if (mode == Mode.tunnel) {
        if (await control.invokeMethod<bool>('stop') != true) throw StateError('stop');
      } else {
        await core.disconnect();
      }
      return true;
    } catch (_) {
      message = 'قطع اتصال تأیید نشد. تنظیمات شبکه را بررسی کنید.';
      return false;
    }
  }

  void _cancelTimers() {
    _monitor?.cancel();
    _timer?.cancel();
    final wake = _wake;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  Future<void> stop() {
    if (phase == Phase.stopping) return _operation ?? Future.value();
    if (phase == Phase.idle) return catalog.cancel();
    _revision++;
    _cancelTimers();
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
    if (phase != Phase.idle) unawaited(stop());
    _cancelTimers();
    catalog.dispose();
    super.dispose();
  }
}

class SocketChanged implements Exception {
  const SocketChanged();
}
