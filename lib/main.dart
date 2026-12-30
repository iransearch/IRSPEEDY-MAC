import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart' show LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'account.dart';
import 'connection.dart';
import 'maintenance.dart';
import 'views.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  Maintenance.initialize();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
        const ['Vazirmatn'], await rootBundle.loadString('branding/OFL.txt'));
  });
  runApp(const SpeedyApp());
}

class SpeedyApp extends StatelessWidget {
  const SpeedyApp({super.key});
  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(seedColor: blue).copyWith(
      primary: blue, onSurface: navy, surface: Colors.white,
    );
    return MaterialApp(
      title: 'IRSPEEDY',
      debugShowCheckedModeBanner: false,
      locale: const Locale('fa'),
      supportedLocales: const [Locale('fa')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        fontFamily: 'Vazirmatn',
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xfff6f9fe),
        inputDecorationTheme: InputDecorationTheme(
          filled: true, fillColor: Colors.white,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          enabledBorder: OutlineInputBorder(
            borderSide: const BorderSide(color: Color(0xffd9e2f2)),
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
          minimumSize: const Size(88, 52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
          textStyle: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 16, fontWeight: FontWeight.bold),
        )),
      ),
      home: const Home(),
    );
  }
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
  bool pending = true, remember = false, refreshing = false, ending = false;
  int generation = 0;
  bool get live => mounted && !ending;

  @override
  void initState() {
    super.initState();
    life = AppLifecycleListener(onExitRequested: () async {
      ending = true;
      generation++;
      api?.close();
      expiry?.cancel();
      refresh?.cancel();
      await connection.stop();
      return AppExitResponse.exit;
    }, onResume: () {
      if (live && session != null) unawaited(_validate());
    });
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    await connection.recover();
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
    setState(() { pending = true; notice = null; });
    try {
      api?.close();
      final client = await MacAccount.client();
      if (!live || id != generation) { client.close(); return; }
      api = client;
      AccountSession account;
      try {
        account = await client.login(name, pass);
      } on DeviceLimit catch (error) {
        if (!live || error.devices.isEmpty) rethrow;
        final device = await _choose(error);
        if (!live || id != generation || device == null) return;
        await client.removeDevice(name, pass, device);
        account = await client.login(name, pass);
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
      connection.updateAccount(account);
      _schedule(account);
    } on AccountException catch (error) {
      notice = error.message;
      if (error.rejected && remember) {
        try { await MacAccount.forget(); } catch (_) {}
      }
    } catch (_) {
      unawaited(Maintenance.report(Fault.login));
      notice = 'ورود انجام نشد. دوباره تلاش کنید.';
    } finally {
      if (live && id == generation) setState(() => pending = false);
    }
  }

  void _schedule(AccountSession account) {
    refresh?.cancel();
    expiry?.cancel();
    refresh = Timer(const Duration(minutes: 30), _validate);
    final remaining = account.remaining;
    if (remaining != null) {
      expiry = Timer(remaining, () => logout('اعتبار اشتراک تمام شده است.'));
    }
  }

  Future<void> _validate() async {
    if (!live || session == null || refreshing || pending) return;
    if (session!.expired) return logout('اعتبار اشتراک تمام شده است.');
    refreshing = true;
    final id = generation;
    bool retry = true;
    try {
      final updated = await api!.login(login.text.trim(), password.text);
      if (!live || generation != id) return;
      final active = connection.active;
      if (active != null && !updated.pools.any((p) => p.id == active.id)) {
        await connection.stop();
      }
      if (!live || generation != id) return;
      connection.updateAccount(updated);
      _schedule(updated);
      setState(() { session = updated; notice = null; });
      retry = false;
    } on AccountException catch (error) {
      if (generation == id && live && error.rejected) {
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

  Future<void> _maintenance() async {
    if (!live || pending || session == null) return;
    final id = generation;
    final saved = remember;
    final next = await showMaintenance(context, onPassword: (oldPassword, newPassword) async {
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
    life.dispose();
    api?.close();
    connection.dispose();
    login.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => session == null
        ? LoginView(username: login, password: password, busy: pending,
            message: notice ?? connection.message, remember: remember,
            onRemember: (v) => setState(() => remember = v), onLogin: signIn)
        : Dashboard(account: session!, link: connection, busy: pending, notice: notice,
            onLogout: () => logout(), onRefresh: _validate, onMaintenance: _maintenance);
}
