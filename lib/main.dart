import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart' show LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'account.dart';
import 'appearance.dart';
import 'connection.dart';
import 'maintenance.dart';
import 'settings_chrome.dart';
import 'views.dart';
import 'traffic.dart';

void main() => runApp(initializeApp());

@pragma('vm:entry-point')
void trafficMain() => runApp(const TrafficWindow());

Widget initializeApp() {
  WidgetsFlutterBinding.ensureInitialized();
  Maintenance.initialize();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
        const ['Vazirmatn'], await rootBundle.loadString('branding/OFL.txt'));
    yield LicenseEntryWithLineBreaks(
        const ['Flag icons'], await rootBundle.loadString('branding/FlagsLicense.txt'));
  });
  return const SpeedyApp();
}

class SpeedyApp extends StatelessWidget {
  const SpeedyApp({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ThemeMode>(
    valueListenable: appearance,
    builder: (_, mode, home) => MaterialApp(
      title: 'IRSPEEDY', debugShowCheckedModeBanner: false,
      locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      themeMode: mode, theme: desktopTheme(Brightness.light), darkTheme: desktopTheme(Brightness.dark),
      builder: (_, child) => SettingsWindow(child: child!),
      // Navigator still lays out the covered dashboard on very short settings
      // pages. Preserve its normal minimum until the window is restored.
      home: LayoutBuilder(builder: (_, bounds) {
        final height = bounds.maxHeight < 610 ? 610.0 : bounds.maxHeight;
        return OverflowBox(alignment: Alignment.topCenter,
          minHeight: height, maxHeight: height, child: home);
      }),
    ),
    child: const Home(),
  );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final login = TextEditingController();
  final password = TextEditingController();
  final connection = Connection();
  late final AppLifecycleListener life;
  AccountClient? api;
  AccountSession? session;
  Timer? refresh, expiry;
  String? notice;
  Uri? shop;
  bool expired = false, opening = false;
  Phase? _displayed;
  LoginStep? _step;
  bool _online = true;

  bool _usageVisible = false;

  void _sendUsage() {
    if (!live || !_usageVisible || connection.phase != Phase.connected) return;
    unawaited(control.invokeMethod<void>('usageSnapshot', {
      'rows': connection.apps.save(), 'status': connection.usageStatus, 'theme': appearance.value.name,
    }).catchError((_) {}));
  }

  void _syncDesktop() {
    if (!live) return;
    if (_displayed != connection.phase) {
      _displayed = connection.phase;
      unawaited(_setStatus(connection.phase.name));
    }
    if (connection.phase != Phase.connected) _usageVisible = false;
    _sendUsage();
    if (_online == connection.online) return;
    _online = connection.online;
    setState(() {});
    if (_online && !pending && session != null) unawaited(_validate());
  }

  Future<void> _setStatus(String name) async {
    try { await control.invokeMethod<void>('status', name); } catch (_) {}
  }

  Future<void> _renew() async {
    if (!live || opening || pending) return;
    opening = true;
    final id = generation;
    AccountClient? temporary;
    try {
      Uri? target = session?.renewalUrl ?? shop;
      if (target == null) {
        temporary = await MacAccount.client();
        target = await temporary.fetchRenewalUrl();
      }
      if (!live || generation != id) return;
      if (target == null || await control.invokeMethod<bool>('renew', target.toString()) != true) {
        throw StateError('unavailable');
      }
    } catch (_) {
      if (live && id == generation) setState(() => notice = 'صفحهٔ تمدید در دسترس نیست.');
    } finally {
      temporary?.close();
      opening = false;
    }
  }

  Future<void> _quota() async {
    final account = session;
    if (!live || account == null || pending || refreshing || !account.hasResidential) return;
    await api!.refreshUsage(account);
    if (live && identical(session, account)) setState(() {});
  }
  bool pending = true, remember = false, refreshing = false, ending = false;
  int generation = 0;
  bool get live => mounted && !ending;

  @override
  void initState() {
    super.initState();
    Maintenance.canInstall = () => live && !pending && !refreshing && connection.phase == Phase.idle;
    connection.addListener(_syncDesktop);
    appearance.addListener(_sendUsage);
    control.setMethodCallHandler((call) async {
      if (!live) return null;
      if (call.method == 'usageVisible') {
        _usageVisible = call.arguments == true && connection.phase == Phase.connected;
        _sendUsage();
      }
      if (call.method == 'resetUsage' && _usageVisible) return await connection.resetUsage();
      if (call.method == 'environment') connection.setEnvironment(call.arguments);
      if (call.method == 'disconnect') await connection.stop();
      return null;
    });
    life = AppLifecycleListener(onExitRequested: () async {
      ending = true;
      generation++;
      api?.close();
      expiry?.cancel();
      refresh?.cancel();
      await connection.stop();
      await connection.core.closeProxySession();
      return AppExitResponse.exit;
    }, onResume: () {
      if (live && session != null) unawaited(_validate());
    });
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    try {
      final mode = await control.invokeMethod<String>('desktopReady');
      appearance.value = ThemeMode.values.where((item) => item.name == mode).firstOrNull ?? ThemeMode.system;
    } catch (_) {}
    await connection.recover();
    if (!mounted || ending) return;
    // Let the installed copy handle sign-in when the user chooses to reopen.
    if (connection.needsInstallation && await offerInstallation(context)) return;
    if (!live) return;
    try {
      final saved = await MacAccount.read();
      if (saved != null && live) {
        remember = true;
        login.text = saved.$1;
        password.text = saved.$2;
      }
    } catch (_) {
      notice = 'اطلاعات ذخیره‌شده خوانده نشد. دوباره وارد شوید.';
    }
    if (!live) return;
    setState(() => pending = false);
    if (remember) await signIn();
  }

  Future<AccountDevice?> _choose(DeviceLimit limit) async {
    final device = await showDialog<AccountDevice>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('برای ورود، یک دستگاه را حذف کنید'),
        children: [
          for (final item in limit.devices)
            SimpleDialogOption(onPressed: () => Navigator.pop(context, item),
              child: Row(children: [const Icon(Icons.devices_outlined), const SizedBox(width: 10),
                Expanded(child: Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis))])),
          SimpleDialogOption(onPressed: () => Navigator.pop(context), child: const Text('انصراف')),
        ],
      ),
    );
    if (!live || device == null) return null;
    final ok = await confirm(context, 'حذف دستگاه', 'دسترسی «' + device.name + '» از این حساب حذف شود؟', 'حذف');
    return ok ? device : null;
  }

  Future<void> signIn() async {
    if (pending || !live) return;
    final name = login.text.trim(), pass = password.text;
    if (name.isEmpty || pass.isEmpty) {
      setState(() => notice = 'نام کاربری و رمز عبور را وارد کنید.');
      return;
    }
    final id = ++generation;
    setState(() { pending = true; notice = null; _step = LoginStep.account; });
    void progress(LoginStep step) {
      if (live && generation == id) setState(() => _step = step);
    }
    try {
      api?.close();
      final client = await MacAccount.client();
      if (!live || id != generation) { client.close(); return; }
      api = client;
      AccountSession account;
      try {
        account = await client.login(name, pass, onStep: progress);
      } on DeviceLimit catch (error) {
        if (!live || error.devices.isEmpty) rethrow;
        final device = await _choose(error);
        if (!live || id != generation || device == null) return;
        await client.removeDevice(name, pass, device);
        account = await client.login(name, pass, onStep: progress);
      }
      if (!live || id != generation) return;
      try {
        if (remember) {
          await MacAccount.save(name, pass);
        } else {
          await MacAccount.forget();
        }
      } catch (_) {
        notice = 'تنظیم ذخیرهٔ حساب در مک انجام نشد.';
      }
      if (!live || id != generation) return;
      session = account;
      expired = false;
      shop = account.renewalUrl;
      connection.updateAccount(account);
      _schedule(account);
    } on AccountException catch (error) {
      notice = error.message;
      expired = error.expired;
      shop = error.renewalUrl;
      if (error.rejected && remember) {
        try { await MacAccount.forget(); } catch (_) {}
      }
    } catch (_) {
      unawaited(Maintenance.report(Fault.login));
      notice = 'ورود انجام نشد. دوباره تلاش کنید.';
    } finally {
      if (live && id == generation) setState(() { pending = false; _step = null; });
    }
  }

  void _schedule(AccountSession account) {
    refresh?.cancel();
    expiry?.cancel();
    refresh = Timer(const Duration(minutes: 30), _validate);
    final remaining = account.remaining;
    if (remaining != null) {
      expiry = Timer(remaining, () => _expire());
    }
  }

  Future<void> _expire() {
    expired = true;
    shop = session?.renewalUrl ?? shop;
    return logout('اعتبار اشتراک تمام شده است.');
  }

  Future<void> _validate() async {
    if (!live || session == null || refreshing || pending) return;
    if (session!.expired) return _expire();
    refreshing = true;
    final id = generation;
    bool retry = true;
    try {
      final updated = await api!.login(login.text.trim(), password.text);
      if (!live || generation != id) return;
      if (!connection.stillAllowed(updated)) {
        await connection.stop();
        connection.message = 'موقعیت‌های حساب تغییر کردند. دوباره وصل شوید.';
      }
      if (!live || generation != id) return;
      connection.updateAccount(updated);
      _schedule(updated);
      setState(() { session = updated; notice = null; });
      retry = false;
    } on AccountException catch (error) {
      if (generation == id && live && error.rejected) {
        expired = error.expired;
        shop = error.renewalUrl ?? session?.renewalUrl;
        await logout(error.message);
      }
    } finally {
      if (id == generation && live) {
        refreshing = false;
        if (retry) {
          refresh?.cancel();
          refresh = Timer(const Duration(minutes: 1), _validate);
          setState(() => notice = 'به‌روزرسانی حساب انجام نشد. دوباره تلاش می‌کنیم.');
        }
      }
    }
  }

  Future<void> _maintenance({bool passwordOnly = false}) async {
    if (!live || pending || session == null) return;
    final id = generation;
    final saved = remember;
    final next = await showMaintenance(context, passwordOnly: passwordOnly, onPassword: (oldPassword, newPassword) async {
      if (!live || refreshing || pending || generation != id || oldPassword != password.text) {
        throw const AccountException('رمز فعلی یا وضعیت حساب را بررسی کنید.');
      }
      await api!.changePassword(login.text.trim(), oldPassword, newPassword);
    });
    if (next == null || !live || id != generation) return;
    await logout('درخواست تغییر رمز ثبت شد.');
    if (!live || generation != id + 1 || session != null) return;
    password.text = next;
    remember = saved;
    await signIn();
  }

  Future<void> logout([String? reason]) async {
    if (!live || pending) return;
    generation++;
    refresh?.cancel();
    expiry?.cancel();
    api?.close();
    setState(() { pending = true; refreshing = false; });
    await connection.stop();
    await connection.core.closeProxySession();
    await connection.catalog.clear();
    connection.updateAccount(null);
    if (live) Navigator.of(context).popUntil((route) => route.isFirst);
    try {
      await MacAccount.forget();
    } catch (_) {
      reason = 'اطلاعات ذخیره‌شده از مک حذف نشد. آن را در Keychain بررسی کنید.';
    }
    if (!live) return;
    setState(() {
      session = null;
      pending = false;
      notice = reason;
      password.clear();
      remember = false;
    });
  }

  @override
  void dispose() {
    ending = true;
    refresh?.cancel();
    expiry?.cancel();
    Maintenance.canInstall = null;
    appearance.removeListener(_sendUsage);
    control.setMethodCallHandler(null);
    connection.removeListener(_syncDesktop);
    life.dispose();
    api?.close();
    connection.dispose();
    login.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => session == null
        ? LoginView(step: _step, username: login, password: password, busy: pending,
            message: connection.online ? notice ?? connection.message : 'در انتظار اینترنت',
            onRenew: expired ? _renew : null, remember: remember,
            onRemember: (v) => setState(() => remember = v), onLogin: signIn)
        : Dashboard(account: session!, link: connection, busy: pending, notice: notice,
            onRenew: _renew, onUsage: _quota, onLogout: () => logout(), onRefresh: _validate, onMaintenance: _maintenance,
            onPassword: () => _maintenance(passwordOnly: true));
}
