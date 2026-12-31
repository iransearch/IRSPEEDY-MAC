import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pointycastle/api.dart' show KeyParameter;
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/macs/hmac.dart';

import 'account.dart';
import 'settings_chrome.dart';
import 'updater.dart';

const _version = String.fromEnvironment('APP_VERSION', defaultValue: '0.0.0');
const _build = String.fromEnvironment('BUILD_NUMBER', defaultValue: '0');
const _channel = MethodChannel('com.irspeedy.client.mac/control');

// No exception message, stack text, URLs, profile, account or device identifier
// enters the wire format. The ingest credential grants no read access.
enum Fault {
  flutter, asynchronous, core, login, serviceStart, corePreparation, coreStart;

  // Only unexpected service failures. Never forward a platform message,
  // arbitrary code, permission decision or an ordinary network timeout.
  static Fault? startup(Object error) => switch (error) {
    PlatformException(code: 'handshake' || 'registration' || 'service') => serviceStart,
    PlatformException(code: 'coreLocation' || 'coreAccess' || 'coreStaging' ||
        'coreSignature' || 'incomplete') => corePreparation,
    PlatformException(code: 'engine' || 'coreLaunch') => coreStart,
    _ => null,
  };
}

typedef RelayPost = Future<({int code, int? retry})> Function(
    Uri endpoint, Map<String, String> headers, Uint8List payload);

class CrashRelay {
  CrashRelay._(this._endpoint, this._key, this._secret, this._post);

  final Uri _endpoint;
  final String _key;
  final String _secret;
  final RelayPost? _post;
  final _last = <Fault, DateTime>{};
  DateTime? _blockedUntil;
  HttpClient? _active;
  bool _sending = false;
  bool _enabled = false;

  bool get enabled => _enabled;
  set enabled(bool value) {
    _enabled = value;
    if (!value) _active?.close(force: true);
  }

  static CrashRelay? parse(String dsn, {RelayPost? post}) {
    final parts = dsn.split('|');
    if (parts.length != 3 || !RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    ).hasMatch(parts[1]) || !RegExp(r'^[0-9a-f]{64}$').hasMatch(parts[2])) return null;
    final origin = Uri.tryParse(parts[0]);
    if (origin == null || origin.scheme != 'https' || origin.host.isEmpty ||
        origin.userInfo.isNotEmpty || origin.hasQuery || origin.hasFragment ||
        origin.port <= 0 || origin.port > 65535 ||
        (origin.path.isNotEmpty && origin.path != '/')) return null;
    return CrashRelay._(origin.resolve('/v1/ingest/event'), parts[1], parts[2], post);
  }

  static String _hex(List<int> bytes) =>
      bytes.map((n) => n.toRadixString(16).padLeft(2, '0')).join();

  static String _uuid() {
    final id = AccountClient.newDeviceToken().toLowerCase();
    final variant = '89ab'[int.parse(id[16], radix: 16) & 3];
    return [id.substring(0, 8), id.substring(8, 12), '4' + id.substring(13, 16),
      variant + id.substring(17, 20), id.substring(20)].join('-');
  }

  Future<void> report(Fault fault) async {
    final now = DateTime.now().toUtc();
    final previous = _last[fault];
    if (!enabled || _sending || (_blockedUntil?.isAfter(now) ?? false) ||
        (previous != null && now.difference(previous) < const Duration(minutes: 5))) return;
    _last[fault] = now;
    _sending = true;
    try {
      final fatal = fault == Fault.asynchronous;
      final data = utf8.encode(jsonEncode({
        'schema_version': 1,
        'event_id': _uuid(),
        'timestamp': now.toIso8601String(),
        'kind': fatal ? 'task_exception' : 'non_fatal',
        'severity': 'error',
        'app': {'platform': 'macos', 'identifier': 'com.irspeedy.client.mac',
          'version': _version, 'build': _build},
        'exception_type': 'Mac.' + fault.name,
      }));
      final timestamp = (now.millisecondsSinceEpoch ~/ 1000).toString();
      final hash = _hex(SHA256Digest().process(data));
      final line = [timestamp, 'POST', _endpoint.path, hash].join('\n');
      final mac = HMac(SHA256Digest(), 64)..init(KeyParameter(utf8.encode(_secret)));
      final send = _post ?? _send;
      final reply = await send(_endpoint, {
        'X-Timestamp': timestamp,
        'X-Project-Key': _key,
        'X-Signature': _hex(mac.process(utf8.encode(line))),
        'Content-Type': 'application/json',
      }, data);
      if (reply.code == 429 || reply.code == 503) {
        final seconds = (reply.retry ?? 300).clamp(60, 31536000).toInt();
        _blockedUntil = now.add(Duration(seconds: seconds));
      } else if (reply.code == 401 || reply.code == 403 || reply.code == 422) {
        _blockedUntil = now.add(const Duration(hours: 24));
      }
    } catch (_) {
      // Reporting is best effort. Never recurse, replay or fail login.
    } finally {
      _sending = false;
    }
  }

  Future<({int code, int? retry})> _send(
      Uri uri, Map<String, String> headers, Uint8List payload) async {
    const timeout = Duration(seconds: 8);
    final client = HttpClient()..connectionTimeout = timeout;
    _active = client;
    try {
      final request = await client.postUrl(uri).timeout(timeout);
      if (!enabled) throw StateError('disabled');
      request.followRedirects = false;
      headers.forEach((key, value) => request.headers.set(key, value));
      request.contentLength = payload.length;
      request.add(payload);
      final resp = await request.close().timeout(timeout);
      final delay = resp.headers.value('retry-after') ?? '';
      int? retry = int.tryParse(delay);
      if (retry == null && delay.isNotEmpty) {
        try {
          retry = HttpDate.parse(delay).difference(DateTime.now()).inSeconds;
        } catch (_) {}
      }
      return (code: resp.statusCode, retry: retry);
    } finally {
      client.close(force: true);
      _active = null;
    }
  }
}

class Maintenance {
  static final updates = MacUpdates();
  static bool Function()? canInstall;
  static final _relay = CrashRelay.parse(const String.fromEnvironment('IRSPEEDY_CRASHRELAY_DSN'));
  static bool _installed = false;
  static bool get configured => _relay != null;
  static bool get consent => _relay?.enabled ?? false;

  static void initialize() {
    if (_installed) return;
    _installed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(updates.start()));
    if (!configured) return;
    final framework = FlutterError.onError;
    FlutterError.onError = (details) {
      unawaited(report(Fault.flutter));
      framework?.call(details);
    };
    final previous = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(report(Fault.asynchronous));
      return previous?.call(error, stack) ?? false;
    };
    unawaited(loadReporting());
  }

  static int _revision = 0;
  static Future<void>? _restoring;
  static Future<void> loadReporting() => _restoring ??= _restore();

  static Future<void> _restore() async {
    if (!configured) return;
    final id = _revision;
    try {
      final active = await _channel.invokeMethod<bool>('diagnosticsConsent')
          .timeout(const Duration(seconds: 3));
      if (id == _revision) _relay?.enabled = active == true;
    } catch (_) {}
  }

  static Future<void> setConsent(bool value) async {
    if (!configured) return;
    final id = ++_revision;
    if (!value) _relay?.enabled = false;
    if (await _channel.invokeMethod<bool>('diagnosticsConsent', value) != value) {
      throw StateError('consent');
    }
    if (_revision == id) _relay?.enabled = value;
  }

  static Future<void> report(Fault fault) async {
    if (!configured) return;
    // Startup faults must wait for macOS to rule out a saved opt-out.
    await loadReporting();
    await _relay?.report(fault);
  }
}

typedef ChangePassword = Future<void> Function(String current, String next);

/// Returns the queued password only after the shop has confirmed acceptance.
/// The caller re-authenticates once before offering to persist the change.
Future<String?> showMaintenance(BuildContext context, {
  required ChangePassword? onPassword, bool passwordOnly = false,
}) =>
    showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _MaintenanceDialog(onPassword, passwordOnly && onPassword != null),
    );

class _MaintenanceDialog extends StatefulWidget {
  const _MaintenanceDialog(this.onPassword, this.passwordOnly);
  final bool passwordOnly;
  final ChangePassword? onPassword;
  @override
  State<_MaintenanceDialog> createState() => _MaintenanceDialogState();
}

class _MaintenanceDialogState extends State<_MaintenanceDialog> {
  final old = TextEditingController();
  final next = TextEditingController();
  final confirmation = TextEditingController();
  late bool editing = widget.passwordOnly;
  bool busy = false;
  final _visible = <TextEditingController>{};
  String? notice;

  void _clear() {
    _visible.clear();
    old.clear();
    next.clear();
    confirmation.clear();
  }

  @override
  void dispose() {
    old.dispose();
    next.dispose();
    confirmation.dispose();
    super.dispose();
  }

  Future<void> _perform(Future<String?> Function() task) async {
    if (busy) return;
    setState(() { busy = true; notice = null; _visible.clear(); });
    String? message;
    try {
      message = await task();
    } on AccountException catch (error) {
      message = error.message;
    } catch (_) {
      message = 'عملیات انجام نشد. دوباره تلاش کنید.';
    } finally {
      if (mounted) setState(() { busy = false; notice = message; });
    }
  }

  Future<String?> _change() async {
    if (old.text.isEmpty) return 'رمز فعلی را وارد کنید.';
    if (next.text.length < 5 || next.text.contains(RegExp('[^0-9]'))) {
      return 'رمز جدید باید دست‌کم ۵ رقم انگلیسی باشد.';
    }
    if (next.text != confirmation.text) return 'تکرار رمز با رمز جدید یکسان نیست.';
    final accepted = next.text;
    await widget.onPassword!(old.text, accepted);
    if (mounted) Navigator.of(context).pop(accepted);
    return null;
  }

  Future<String?> _releases() async {
    if (await _channel.invokeMethod<bool>('openReleases') != true) {
      return 'صفحهٔ دریافت نسخه باز نشد.';
    }
    return 'پس از دریافت نسخهٔ جدید، فایل را اینجا انتخاب کنید.';
  }

  final updates = Maintenance.updates;

  Future<String?> _verify() async =>
      _outcome(await _channel.invokeMethod<String>('verifyUpdate'));

  String? _outcome(String? outcome) => switch (outcome) {
    'cancelled' => null,
    'blocked' => 'اتصال را قطع کنید و پس از پایان کارهای در جریان، دوباره تلاش کنید.',
    'older' => 'نسخهٔ انتخاب‌شده جدیدتر از نسخهٔ فعلی نیست.',
    'ready' => 'نسخه تأیید شد. اتصال را قطع کنید، از برنامه خارج شوید و برنامهٔ جدید را به Applications منتقل کنید.',
    'failed' => 'به‌روزرسانی انجام نشد. دوباره تلاش کنید یا فایل را از مرورگر بگیرید.',
    'installing' => 'برنامه برای نصب نسخهٔ جدید بسته می‌شود.',
    _ => 'اصالت فایل تأیید نشد. نسخهٔ جدید را از صفحهٔ دریافت بگیرید.',
  };

  Future<String?> _update() async {
    if (updates.available == null) {
      await updates.check();
      return null;
    }
    final result = await updates.install(
      canInstall: () => mounted && (Maintenance.canInstall?.call() ?? false),
      confirm: (version) async {
        if (!mounted) return false;
        return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            scrollable: true,
            title: const Text('نصب نسخهٔ جدید'),
            content: Text('نسخهٔ $version تأیید شد. برای نصب، برنامه بسته می‌شود و دوباره باز خواهد شد. ادامه می‌دهید؟'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('بعداً')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('نصب و اجرای مجدد')),
            ],
          ),
        ) ?? false;
      },
    );
    return _outcome(result);
  }

  String get _status {
    if (updates.installing) return 'در حال آماده‌سازی نصب…';
    if (updates.confirming) return 'نسخهٔ جدید تأیید شد.';
    if (updates.downloading) return 'در حال دریافت و تأیید نسخه…';
    if (updates.checking) return 'در حال بررسی نسخه‌ها…';
    if (updates.available case final String version) return 'نسخهٔ $version در دسترس است.';
    return switch (updates.status) {
      'current' => 'برنامه به‌روز است.',
      'manual' => 'در این مک می‌توانید نسخه را از مرورگر بگیرید.',
      'unavailable' => 'دسترسی به نسخه‌ها برقرار نشد. از مرورگر هم می‌توانید دریافت کنید.',
      _ => 'بررسی نسخهٔ جدید برنامه',
    };
  }

  Widget _secret(TextEditingController controller, String label, String hint) {
    final visible = _visible.contains(controller);
    final colors = Theme.of(context).colorScheme;
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.outlineVariant));
    return Padding(padding: const EdgeInsets.only(bottom: 8), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(label, style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11,
            height: 1.4, fontWeight: FontWeight.bold)),
        const SizedBox(height: 3),
        SizedBox(height: 42, child: TextField(
          controller: controller, obscureText: !visible, enabled: !busy,
          autocorrect: false, enableSuggestions: false, enableIMEPersonalizedLearning: false,
          smartDashesType: SmartDashesType.disabled, smartQuotesType: SmartQuotesType.disabled,
          textAlign: TextAlign.right, textDirection: TextDirection.ltr,
          textInputAction: controller == confirmation ? TextInputAction.done : TextInputAction.next,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: hint, hintTextDirection: TextDirection.rtl,
            hintStyle: TextStyle(color: settingsMuted(context), fontSize: 13),
            filled: true, fillColor: colors.surface, isDense: true,
            enabledBorder: border, border: border,
            focusedBorder: border.copyWith(borderSide: BorderSide(color: colors.primary)),
            contentPadding: const EdgeInsets.symmetric(vertical: 11),
            prefixIconConstraints: const BoxConstraints.tightFor(width: 36),
            prefixIcon: const Icon(Icons.lock_outline, size: 14),
            suffixIconConstraints: const BoxConstraints.tightFor(width: 46),
            suffixIcon: IconButton(
              tooltip: '${visible ? 'پنهان کردن' : 'نمایش'} $label',
              icon: Icon(visible ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                size: 15, color: settingsMuted(context)),
              onPressed: busy ? null : () => setState(() {
                if (visible) { _visible.remove(controller); } else { _visible.add(controller); }
              }),
            ),
          ),
        )),
      ]));
  }

  Widget _passwordForm(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 10),
      Text('رمز عبور خود را برای افزایش امنیت حساب به‌روزرسانی کنید',
        style: TextStyle(fontSize: 11, height: 1.4, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const SizedBox(height: 17),
      _secret(old, 'رمز عبور فعلی', 'رمز عبور فعلی را وارد کنید'),
      _secret(next, 'رمز عبور جدید', 'رمز عبور جدید را وارد کنید'),
      _secret(confirmation, 'تکرار رمز عبور جدید', 'رمز عبور جدید را دوباره وارد کنید'),
      Text('حداقل ۵ رقم انگلیسی. پس از ثبت با رمز جدید وارد می‌شوید.',
        style: TextStyle(fontSize: 10.5, color: settingsMuted(context))),
    ],
  );

  Widget _row(IconData symbol, String label, VoidCallback? tap) {
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      dense: true,
      enabled: tap != null,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      minLeadingWidth: 18, horizontalTitleGap: 10,
      leading: Icon(symbol, color: colors.primary, size: 20),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
      trailing: const Icon(Icons.chevron_left, size: 17),
      onTap: tap,
    );
  }

  Widget _overview(ColorScheme colors, bool locked) {
    final canCheck = !locked && !updates.checking;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (widget.onPassword != null)
        _row(Icons.key_outlined, 'تغییر رمز',
            locked ? null : () => setState(() { editing = true; notice = null; })),
      const SizedBox(height: 8),
      DecoratedBox(
        decoration: BoxDecoration(color: colors.primaryContainer.withValues(alpha: .42),
            borderRadius: BorderRadius.circular(17)),
        child: Padding(padding: const EdgeInsets.all(14), child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(Icons.system_update_alt_rounded, color: colors.primary, size: 20),
              const SizedBox(width: 8),
              const Expanded(child: Text('به‌روزرسانی', style: TextStyle(fontWeight: FontWeight.bold))),
              const Text('v' + _version, textDirection: TextDirection.ltr,
                  style: TextStyle(fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 8),
            if (updates.rolledBack)
              Text('اجرای نسخهٔ جدید انجام نشد و به نسخهٔ قبلی برگشتید.', style: TextStyle(color: colors.error)),
            Text(_status, style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant)),
            const SizedBox(height: 10),
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size(72, 39),
                  textStyle: const TextStyle(fontFamily: 'Vazirmatn', fontWeight: FontWeight.w600, fontSize: 13)),
              onPressed: canCheck ? () => _perform(_update) : null,
              icon: Icon(updates.available == null ? Icons.refresh : Icons.download_outlined, size: 18),
              label: Text(updates.available == null ? 'بررسی نسخهٔ جدید' : 'دریافت و بررسی نسخه'),
            ),
            const SizedBox(height: 5),
            Row(children: [
              const Expanded(child: Text('بررسی خودکار هر ۳۰ دقیقه', style: TextStyle(fontSize: 13))),
              Switch.adaptive(
                value: updates.automatic,
                onChanged: !canCheck ? null : (value) => _perform(() async {
                  await updates.setAutomatic(value);
                  return null;
                }),
              ),
            ]),
          ],
        )),
      ),
      const SizedBox(height: 6),
      _row(Icons.open_in_browser_outlined, 'دریافت از مرورگر', locked ? null : () => _perform(_releases)),
      _row(Icons.verified_outlined, 'بررسی و باز کردن فایل به‌روزرسانی',
          !canCheck ? null : () => _perform(_verify)),
      if (Maintenance.configured) ...[
        Divider(color: colors.outlineVariant),
        SwitchListTile.adaptive(contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          title: const Text('گزارش خطا', style: TextStyle(fontSize: 14)),
          subtitle: const Text('ارسال نوع خطا، زمان و نسخهٔ برنامه، بدون اطلاعات حساب',
              style: TextStyle(fontSize: 12)),
          value: Maintenance.consent, onChanged: locked ? null : (value) => _perform(() async {
            await Maintenance.setConsent(value);
            return null;
          })),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updates,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final locked = busy || updates.installing;
      void close() {
        if (locked) return;
        if (!editing || widget.passwordOnly) {
          Navigator.of(context).pop();
        } else {
          _clear();
          setState(() { editing = false; notice = null; });
        }
      }
      return Dialog(
        backgroundColor: colors.surface, insetPadding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        clipBehavior: Clip.antiAlias,
        child: Directionality(textDirection: TextDirection.rtl, child: SizedBox(
          width: 420, height: editing ? 460 : 570,
          child: TickerMode(enabled: !updates.confirming, child: SettingsPage(
            title: editing ? 'تغییر رمز عبور' : 'حساب و برنامه',
            subtitle: editing ? 'به‌روزرسانی رمز عبور حساب کاربری' : 'بررسی و دریافت نسخهٔ جدید',
            saveLabel: editing ? 'تغییر رمز عبور' : 'بستن',
            onSave: editing ? () => _perform(_change) : close, onClose: close, busy: locked,
            notice: notice,
            child: SingleChildScrollView(
              key: ValueKey(editing),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!editing && updates.checking) const LinearProgressIndicator(minHeight: 2),
                  if (editing) _passwordForm(context) else _overview(colors, locked),
                ]),
            ),
          )),
        )),
      );
    },
  );
}
