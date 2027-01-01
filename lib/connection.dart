import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'account.dart';
import 'catalog.dart';
import 'core.dart';
import 'insights.dart';
import 'policy.dart';
import 'maintenance.dart';

enum Mode { tunnel, proxy, perApp }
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
  Connection({this.interval = const Duration(seconds: 1)}) {
    core = ThroneCore(onUnexpectedExit: () {
      if (mode == Mode.proxy) _lost();
    });
    catalog = ServerCatalog(cancelTests: core.cancelTests);
  }

  final Duration interval;
  late ThroneCore core;
  late final ServerCatalog catalog;
  final Stopwatch uptime = Stopwatch();
  Mode mode = Mode.tunnel;
  Phase phase = Phase.idle;
  ServerPool? active;
  String? message;
  static const installationMessage = 'برای این اتصال، IRSPEEDY را از پوشهٔ Applications باز کنید.';
  bool needsInstallation = false;
  bool _temporaryLaunch = false;
  bool _canTryTemporaryProxy = false, _useTemporaryProxyOnce = false;
  bool get canTryTemporaryProxy => _canTryTemporaryProxy;
  bool get useTemporaryProxyOnce => _useTemporaryProxyOnce;

  void requestTemporaryProxy() {
    if (!_disposed && phase == Phase.idle && canTryTemporaryProxy) _useTemporaryProxyOnce = true;
  }

  void _clearTemporaryProxy() {
    _canTryTemporaryProxy = false;
    _useTemporaryProxyOnce = false;
  }

  RoutePreferences preferences = const RoutePreferences();
  Sharing? sharing;
  Traffic traffic = Traffic.zero;
  // Only heartbeat samples advance this clock. Other notifications carry no bytes.
  Duration trafficAt = Duration.zero;
  List<String> aiLinks = const [];
  List<ServerPool> _choices = const [];
  String? _manual;
  Timer? _monitor;
  int _revision = 0, _configuration = 0;
  bool _disposed = false, _checking = false;
  Future<void>? _operation;

  final apps = AppUsage();
  final exit = ExitInfo();
  bool online = true, zoneChanged = false, zoneBusy = false;
  String? _environment, _username;
  bool _sleeping = false, _environmentPending = false;
  bool get automatic => _manual == null;
  bool get shareBusy => _shareReply != null;
  Completer<bool>? _shareReply;
  bool _enabling = false;
  Timer? _locateLimit, _checkLimit;
  int _lastSave = 0;
  Set<String> _activeLinks = const {}, _activeAI = const {};
  Completer<bool>? _baseline;
  bool _resetting = false;

  bool stillAllowed(AccountSession account) {
    if (_username != null && account.username != _username) return false;
    if (phase == Phase.idle || phase == Phase.stopping || _choices.isEmpty) return true;
    final rows = account.pools.where((p) => p.residential == _choices.first.residential &&
        (_manual == null || p.id == _manual));
    if (rows.isEmpty) return false;
    final available = rows.expand((p) => p.links).toSet();
    return available.containsAll(_activeLinks) && account.aiLinks.toSet().containsAll(_activeAI);
  }

  // Keep the latest path across startup. A network handover can
  // leave the online flag unchanged. Display sleep does not imply system sleep.
  void setEnvironment(Object? command) {
    if (_disposed || command is! String || command == _environment) return;
    final mode = environmentMode(command);
    if (mode == null) return;
    _environment = command;
    _sleeping = mode == 'SLEEP';
    unawaited(_forwardEnvironment());
    if (_sleeping) return;
    setOnline(mode != 'OFFLINE');
  }

  Future<void> _forwardEnvironment() async {
    final command = _environment;
    if (phase != Phase.connected || command == null) return;
    final id = _revision;
    _environmentPending = false;
    if (!await _command(command) && id == _revision && command == _environment) {
      _environmentPending = true;
    }
  }

  void setOnline(bool value) {
    if (_disposed || value == online) return;
    online = value;
    if (!online) {
      if (phase == Phase.connected) _lost();
      unawaited(catalog.clear());
    }
    _notify();
  }

  bool _savingFailed = false, _historyUnavailable = false;
  Future<bool> _saved = Future.value(true);
  final _lastCounters = Stopwatch();

  String get usageStatus {
    if (_historyUnavailable) return 'خواندن تاریخچهٔ آمار انجام نشد';
    if (_savingFailed) return 'ذخیرهٔ آمار انجام نشد، دوباره تلاش می‌شود';
    if (phase != Phase.connected) return 'آمار ذخیره شده است';
    if (!_lastCounters.isRunning) return 'در انتظار آمار';
    if (_lastCounters.elapsed > const Duration(seconds: 5)) return 'دریافت آمار موقتاً در دسترس نیست';
    return 'ثبت مصرف فعال است';
  }

  // Serialise saves with reset. New bytes arriving during disk I/O mark
  // the next snapshot dirty independently of the current write's result.
  Future<bool> _save({bool reset = false}) => _saved = _saved.then((_) async {
    if (_historyUnavailable) return false;
    if (!apps.dirty && !reset) return true;
    final previous = reset ? apps.save() : null;
    if (reset) apps.reset();
    apps.dirty = false;
    try {
      final result = await control.invokeMethod<bool>(
          reset ? 'resetCounters' : 'saveCounters', apps.save());
      _savingFailed = result != true;
    } catch (_) {
      _savingFailed = true;
    }
    if (_savingFailed) {
      if (previous != null) apps.addBack(previous);
      apps.dirty = true;
    }
    return !_savingFailed;
  });

  Future<void> saveUsage() async { await _save(); }

  Future<bool> resetUsage() async {
    if (_resetting || _historyUnavailable || phase != Phase.connected) return false;
    final id = _revision;
    _resetting = true;
    try {
      final waiter = _baseline = Completer<bool>();
      if (!await waiter.future.timeout(const Duration(seconds: 8), onTimeout: () => false) ||
          id != _revision || phase != Phase.connected) return false;
      return await _save(reset: true);
    } finally {
      _baseline = null;
      _resetting = false;
      _notify();
    }
  }

  Future<bool> _command(String text) async {
    if (phase != Phase.connected) return false;
    try {
      if (mode == Mode.proxy) return await core.command(text);
      return await control.invokeMethod<bool>('command', text) == true;
    } catch (_) { return false; }
  }

  Future<void> locate() async {
    if (phase != Phase.connected || exit.locating) return;
    final id = _revision;
    exit.requested = exit.locating = true;
    exit.ip = exit.zone = null;
    _notify();
    void failed() {
      if (id == _revision && exit.locating) {
        exit.locating = false;
        _notify();
      }
    }
    _locateLimit?.cancel();
    _locateLimit = Timer(const Duration(seconds: 18), failed);
    if (!await _command('LOCATION')) failed();
  }

  Future<void> checkServices() async {
    if (phase != Phase.connected || exit.testing) return;
    final id = _revision;
    exit.testing = true;
    exit.checks = null;
    _notify();
    void failed() {
      if (id == _revision && exit.testing) {
        exit.testing = false;
        message = 'نتیجهٔ بررسی دریافت نشد.';
        _notify();
      }
    }
    _checkLimit?.cancel();
    _checkLimit = Timer(const Duration(seconds: 16), failed);
    if (!await _command('CHECK')) failed();
  }

  Future<void> toggleZone() async {
    if (zoneBusy || phase != Phase.connected || (!zoneChanged && exit.zone == null)) return;
    final id = _revision;
    final restore = zoneChanged;
    zoneBusy = true;
    _notify();
    try {
      final ok = await control.invokeMethod<bool>('timeZone', restore ? '' : exit.zone);
      if (id != _revision) return;
      if (ok != true) throw StateError('denied');
      zoneChanged = !restore;
      message = null;
    } catch (error) {
      if (id == _revision) {
        message = switch (error) {
          PlatformException(code: 'installation') => 'برای تغییر ساعت، IRSPEEDY را از پوشهٔ Applications باز کنید.',
          PlatformException(code: 'approval') => 'در تنظیمات مک، فعالیت IRSPEEDY در پس‌زمینه را تأیید کنید.',
          _ => 'تغییر منطقهٔ زمانی انجام نشد. مجوز و تنظیمات ساعت مک را بررسی کنید.',
        };
      }
    } finally {
      if (id == _revision) {
        zoneBusy = false;
        _notify();
      }
    }
  }

  Future<bool> liveShare(Sharing? next) async {
    if (phase != Phase.connected || shareBusy || sharing?.hotspot == true ||
        next?.hotspot == true || (next != null && sharing != null)) return false;
    final id = _revision;
    final reply = _shareReply = Completer<bool>();
    _enabling = next != null;
    _notify();
    try {
      if (next != null && !await next.network.present()) return false;
      if (id != _revision) return false;
      // The helper may already have consumed the command when XPC times out.
      // No accepted listener may outlive an ambiguous acknowledgement.
      if (!await _command(next?.command ?? 'UNSHARE')) throw TimeoutException('share');
      final ok = await reply.future.timeout(const Duration(seconds: 12));
      if (id != _revision) return false;
      if (!ok && next == null) throw TimeoutException('stop share');
      if (ok) {
        sharing = next;
        message = null;
      }
      return ok;
    } on TimeoutException {
      if (id == _revision) {
        message = 'وضعیت اشتراک تأیید نشد. اتصال برای حفظ حریم خصوصی متوقف شد.';
        unawaited(stop());
      }
      return false;
    } finally {
      if (_shareReply == reply) _shareReply = null;
      _notify();
    }
  }

  void _update(String line) {
    // Invalid optional telemetry never tears down a healthy tunnel.
    try {
      if (line.startsWith('APPS ')) {
        if (!apps.read(line.substring(5))) return;
        _lastCounters..reset()..start();
        final waiter = _baseline;
        if (waiter != null && !waiter.isCompleted) waiter.complete(true);
      } else if (line.startsWith('SHARE ')) {
        final data = jsonDecode(line.substring(6)) as Map;
        final reply = _shareReply;
        if (reply != null && !reply.isCompleted) {
          reply.complete(data['ok'] == true && data['enabled'] == _enabling);
        } else if (data['enabled'] == false && sharing?.hotspot == false) {
          sharing = null;
          message = 'اشتراک پروکسی متوقف شد.';
        }
      } else {
        exit.read(line);
      }
    } catch (_) {}
  }


  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> recover() async {
    try {
      // Only a confirmed temporary launch may use the user helper by default.
      // A later installation error must not silently switch authorization paths.
      _temporaryLaunch = needsInstallation = await control.invokeMethod<bool>('needsInstallation') == true;
    } catch (_) {
      // The native service also checks the running bundle before registration.
    }
    try {
      final stored = await control.invokeMethod<String>('preferences');
      if (stored != null) preferences = RoutePreferences.parse(stored);
    } catch (_) {
      message = 'تنظیمات ذخیره‌شده خوانده نشد. تنظیمات اتصال را بررسی کنید.';
    }
    try {
      final stored = await control.invokeMethod<String>('appCounters');
      if (stored != null) {
        final history = AppUsage();
        if (history.read(stored, restoring: true)) {
          apps.totals.addAll(history.totals);
        } else {
          _historyUnavailable = true;
        }
      }
    } catch (_) { _historyUnavailable = true; }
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
    if (account == null || !stillAllowed(account)) {
      if (phase != Phase.idle) unawaited(stop());
      _clearTemporaryProxy();
      _configuration++;
      _choices = const [];
      sharing = null;
    } else if (_choices.isNotEmpty) {
      final residential = _choices.first.residential;
      _choices = account.pools.where((p) => p.residential == residential).toList();
    }
    _username = account?.username;
    aiLinks = account?.aiLinks ?? const [];
  }

  Future<void> _health(int id) async {
    if (_checking || _sleeping || phase != Phase.connected || id != _revision) return;
    _checking = true;
    try {
      if (_environmentPending) unawaited(_forwardEnvironment());
      final net = sharing?.network;
      if (net != null && sharing!.hotspot && !await net.present()) {
        if (id == _revision) {
          message = 'شبکه تغییر کرد. برای اشتراک دوباره شبکه را انتخاب کنید.';
          await stop();
        }
        return;
      }
      if (id != _revision) return;
      if (mode == Mode.proxy) {
        final healthy = await core.proxyHealthy();
        if (id != _revision) return;
        if (!healthy) { _lost(); return; }
      }
      final lines = mode != Mode.proxy
          ? (await control.invokeMethod<String>('traffic') ?? '').split('\n')
          : core.takeUpdates();
      if (id != _revision) return;
      final sample = mode != Mode.proxy
          ? Traffic.parse(lines.removeAt(0)) : core.connected ? core.traffic : null;
      if (sample == null) { _lost(); return; }
      for (final line in lines) { _update(line); }
      traffic = sample;
      trafficAt = uptime.elapsed;
      if (uptime.elapsed.inSeconds - _lastSave >= 10) {
        _lastSave = uptime.elapsed.inSeconds;
        unawaited(saveUsage());
      }
      if (!_sleeping && !exit.requested) unawaited(locate());
      _notify();
    } catch (_) {
      if (id == _revision) _lost();
    } finally {
      _checking = false;
    }
  }

  void _lost() {
    if (_disposed || phase != Phase.connected) return;
    if (online) unawaited(Maintenance.report(Fault.core));
    _monitor?.cancel();
    uptime.stop();
    // A terminated session stays down until the user explicitly connects.
    message = sharing != null ? 'اتصال قطع شد. اشتراک را دوباره بررسی کنید.' : 'ارتباط قطع شد. دوباره تلاش کنید.';
    unawaited(stop());
  }

  Future<void> start(List<ServerPool> choices, ServerPool? manual, Mode selected) {
    if (phase != Phase.idle || _disposed || _sleeping) return Future.value();
    final temporaryOnce = selected == Mode.proxy && _useTemporaryProxyOnce;
    _clearTemporaryProxy();
    if (choices.isEmpty) return Future.value();
    if (needsInstallation && selected != Mode.proxy) {
      message = installationMessage;
      _notify();
      return Future.value();
    }
    if (!online || manual?.quotaExhausted == true || (manual == null && choices.any((p) => p.residential))) {
      message = !online ? 'در انتظار اینترنت' : manual == null ? 'یک موقعیت خانگی انتخاب کنید.' : 'حجم آی‌پی خانگی تمام شده است.';
      _notify();
      return Future.value();
    }
    if (selected == Mode.perApp && (preferences.apps.isEmpty || preferences.gaming)) {
      message = 'برنامه‌ها را انتخاب کنید و حالت بازی را خاموش کنید.';
      _notify();
      return Future.value();
    }
    if (selected == Mode.proxy && (preferences.requiresTunnel || sharing?.hotspot == true)) {
      message = 'با تنظیمات فعلی، اتصال کامل را انتخاب کنید.';
      _notify();
      return Future.value();
    }
    final id = ++_revision;
    _manual = manual?.id;
    _choices = choices;
    traffic = Traffic.zero;
    trafficAt = Duration.zero;
    mode = selected;
    phase = Phase.starting;
    message = null;
    _notify();
    return _operation = _attempt(id, temporaryOnce: temporaryOnce);
  }

  Future<void> _attempt(int id, {bool temporaryOnce = false}) async {
    try {
      final manual = _manual;
      var pool = manual == null ? catalog.fastest(_choices)
          : _choices.where((p) => p.id == manual).firstOrNull;
      if (pool == null && manual == null && _choices.isNotEmpty) {
        pool = await catalog.check(_choices, core.test, settleAfter: const Duration(milliseconds: 700));
      }
      if (_revision != id) return;
      if (pool == null) throw StateError('Unavailable');
      await catalog.cancel();
      final share = sharing;
      if (share != null && !await share.network.present()) throw const SocketChanged();
      if (_revision != id) return;
      if (pool.quotaExhausted) throw const QuotaExhausted();
      final links = manual == null ? catalog.automaticLinks(_choices) : catalog.preferredLinks(pool).take(512).toList();
      if (links.isEmpty) throw PlatformException(code: 'health');
      final policy = preferences.policy(aiLinks, share, perApp: mode == Mode.perApp);
      _activeLinks = links.toSet();
      _activeAI = preferences.smart ? aiLinks.take(256).toSet() : const {};
      if (mode != Mode.proxy) {
        final request = utf8.decode(encodePool(links, policy)).trimRight();
        if (await control.invokeMethod<bool>('start', request) != true) throw StateError('Unavailable');
      } else {
        if (_temporaryLaunch || temporaryOnce) {
          await core.connectTemporaryProxy(links, policy);
        } else {
          await core.connect(links, policy);
        }
        if (!core.connected) throw StateError('Unavailable');
      }
      if (id != _revision) return;
      active = pool;
      apps.begin();
      _lastCounters..stop()..reset();
      exit.clear();
      _lastSave = 0;
      uptime..reset()..start();
      phase = Phase.connected;
      unawaited(_forwardEnvironment());
      _monitor = Timer.periodic(interval, (_) => _health(id));
      if (!online) { _lost(); return; }
      _notify();
    } catch (error) {
      if (id != _revision) return;
      if (error is PlatformException && error.code == 'installation') needsInstallation = true;
      final reason = switch (error) {
        PlatformException(code: 'apps') => 'یک برنامه جابه‌جا یا حذف شده است. فهرست برنامه‌ها را دوباره انتخاب کنید.',
        PlatformException(code: 'approval') =>
          'در تنظیمات مک، اجازهٔ فعالیت IRSPEEDY در پس‌زمینه را تأیید کنید و دوباره وصل شوید.',
        PlatformException(code: 'installation') => installationMessage,
        PlatformException(code: 'registration') =>
          'مک نتوانست اتصال را فعال کند. برنامه را کامل ببندید و دوباره باز کنید.',
        PlatformException(code: 'oldService') =>
          'برای تکمیل به‌روزرسانی، مک را یک بار راه‌اندازی مجدد کنید.',
        PlatformException(code: 'handshake') =>
          'ارتباط با سرویس مک برقرار نشد. مک را یک بار راه‌اندازی مجدد کنید.',
        PlatformException(code: 'service') =>
          'پاسخ سرویس مک قطع شد. کمی صبر کنید و دوباره وصل شوید.',
        PlatformException(code: 'engine') =>
          'اتصال کامل راه‌اندازی نشد. برنامه را ببندید و دوباره باز کنید.',
        PlatformException(code: 'network') =>
          'شبکه آماده نیست. پس از برقراری اینترنت دوباره وصل شوید.',
        PlatformException(code: 'health') =>
          'پاسخی دریافت نشد. کمی بعد دوباره تلاش کنید یا موقعیت دیگری را انتخاب کنید.',
        PlatformException(code: 'incomplete') =>
          'فایل‌های برنامه کامل نیستند. نسخهٔ رسمی را دوباره نصب کنید.',
        PlatformException(code: 'coreLocation') =>
          'محل برنامه پیدا نشد. IRSPEEDY را کامل ببندید و از پوشهٔ Applications باز کنید.',
        PlatformException(code: 'coreAccess') =>
          'مک نتوانست فایل اتصال را بخواند. دسترسی به برنامه را بررسی کنید.',
        PlatformException(code: 'coreStaging') =>
          'آماده‌سازی اتصال انجام نشد. فضای خالی مک را بررسی کنید و دوباره تلاش کنید.',
        PlatformException(code: 'coreSignature') =>
          'اصالت فایل‌های برنامه تأیید نشد. نسخهٔ رسمی را دوباره نصب کنید.',
        PlatformException(code: 'coreLaunch') =>
          'مک نتوانست اتصال کامل را اجرا کند. برنامه را کامل ببندید و دوباره باز کنید.',
        QuotaExhausted() => 'حجم آی‌پی خانگی تمام شده است.',
        SocketChanged() => 'شبکهٔ انتخاب‌شده در دسترس نیست. اشتراک را دوباره تنظیم کنید.',
        ProxyUnavailable() => 'مجوز شبکه و تنظیمات پروکسی قبلی را بررسی کنید.',
        ProxyRestoreFailed() => 'قطع اتصال تأیید نشد. تنظیمات شبکه را بررسی کنید.',
        _ => null,
      };
      final released = await _release();
      if (id != _revision) return;
      final fault = Fault.startup(error);
      if (online && fault != null) unawaited(Maintenance.report(fault));
      _canTryTemporaryProxy = released && mode == Mode.proxy && !_temporaryLaunch && !temporaryOnce &&
          error is PlatformException && const {'handshake', 'oldService', 'registration'}.contains(error.code);
      if (released) message = reason ?? 'اتصال برقرار نشد. موقعیت یا تنظیمات اتصال را بررسی کنید.';
      _idle();
    }
  }

  void _idle() {
    phase = Phase.idle;
    active = null;
    sharing = null;
    _choices = const [];
    _activeLinks = _activeAI = const {};
    _manual = null;
    uptime.stop();
    _notify();
  }

  Future<bool> _release() async {
    _locateLimit?.cancel();
    _checkLimit?.cancel();
    final waiter = _baseline;
    if (waiter != null && !waiter.isCompleted) waiter.complete(false);
    final pending = _shareReply;
    if (pending != null && !pending.isCompleted) pending.complete(false);
    exit.clear();
    if (zoneBusy || zoneChanged) {
      bool restored = false;
      try { restored = await control.invokeMethod<bool>('timeZone', '') == true; } catch (_) {}
      if (!restored) message = 'بازگشت منطقهٔ زمانی تأیید نشد. ساعت مک را بررسی کنید.';
      zoneBusy = zoneChanged = false;
    }
    // Drain the latest pending cumulative frame before normal teardown.
    if (active != null && !_sleeping) {
      try {
        final frames = mode == Mode.proxy ? core.takeUpdates() :
            (await control.invokeMethod<String>('traffic').timeout(
                const Duration(milliseconds: 400)) ?? '').split('\n');
        for (final line in frames.where((line) => line.startsWith('APPS '))) {
          _update(line);
        }
      } catch (_) {}
    }
    await saveUsage();
    try {
      if (mode != Mode.proxy) {
        if (await control.invokeMethod<bool>('stop') != true) throw StateError('stop');
      } else {
        await core.disconnect();
        // A one-shot choice in an installed app also ends the authorization
        // session. Only a temporary launch may reuse its idle helper.
        if (!_temporaryLaunch) await core.closeProxySession();
      }
      return true;
    } catch (_) {
      message = 'قطع اتصال تأیید نشد. تنظیمات شبکه را بررسی کنید.';
      return false;
    }
  }

  Future<void> stop() {
    if (phase == Phase.stopping) return _operation ?? Future.value();
    if (phase == Phase.idle) return catalog.cancel();
    // Cancel recovery before waiting for time-zone and proxy restoration.
    // Closing the session pipe during teardown remains the final stop signal.
    if (phase == Phase.connected && _environment != null && !_sleeping) {
      unawaited(_command('ENV SLEEP 0'));
    }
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
    if (phase != Phase.idle) unawaited(stop());
    _monitor?.cancel();
    catalog.dispose();
    super.dispose();
  }
}

class SocketChanged implements Exception {
  const SocketChanged();
}

class QuotaExhausted implements Exception {
  const QuotaExhausted();
}
