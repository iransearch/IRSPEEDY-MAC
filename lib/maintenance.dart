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
  bool _sending = false;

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
    if (_sending || (_blockedUntil?.isAfter(now) ?? false) ||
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
    try {
      final request = await client.postUrl(uri).timeout(timeout);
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
    }
  }
}

class Maintenance {
  static final updates = MacUpdates();
  static bool Function()? canInstall;
  static final _relay = CrashRelay.parse(const String.fromEnvironment('IRSPEEDY_CRASHRELAY_DSN'));
  static bool _installed = false;
  static bool get configured => _relay != null;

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
  }

  static Future<void> report(Fault fault) => _relay?.report(fault) ?? Future.value();
}

typedef ChangePassword = Future<void> Function(String current, String next);

/// Returns the queued password only after the shop has confirmed acceptance.
/// The caller re-authenticates once before offering to persist the change.
Future<String?> showPasswordChange(BuildContext context, ChangePassword onPassword) =>
    Navigator.push<String>(context, MaterialPageRoute(
      builder: (_) => _PasswordPage(onPassword: onPassword),
    ));

class _PasswordPage extends StatefulWidget {
  const _PasswordPage({required this.onPassword});
  final ChangePassword onPassword;
  @override
  State<_PasswordPage> createState() => _PasswordPageState();
}

class _PasswordPageState extends State<_PasswordPage> {
  final old = TextEditingController();
  final next = TextEditingController();
  final confirmation = TextEditingController();
  bool busy = false;
  final _visible = <TextEditingController>{};
  String? notice;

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
    await widget.onPassword(old.text, accepted);
    if (mounted) Navigator.of(context).pop(accepted);
    return null;
  }

  Widget _secret(TextEditingController controller, String label, String hint) {
    final visible = _visible.contains(controller);
    final colors = Theme.of(context).colorScheme;
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.outlineVariant));
    return SettingsInset(Column(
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

  Widget _passwordForm(BuildContext context) => SettingsGroup(children: [
    _secret(old, 'رمز عبور فعلی', 'رمز عبور فعلی را وارد کنید'),
    _secret(next, 'رمز عبور جدید', 'رمز عبور جدید را وارد کنید'),
    _secret(confirmation, 'تکرار رمز عبور جدید', 'رمز عبور جدید را دوباره وارد کنید'),
    SettingsInset(Text('حداقل ۵ رقم انگلیسی. پس از ثبت با رمز جدید وارد می‌شوید.',
      textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: settingsMuted(context)))),
  ]);

  @override
  Widget build(BuildContext context) => Directionality(textDirection: TextDirection.rtl, child:
    SettingsPage(
      title: 'تغییر رمز عبور', subtitle: 'به‌روزرسانی رمز عبور حساب کاربری',
      saveLabel: 'تغییر رمز عبور', onSave: () => _perform(_change),
      busy: busy, notice: notice, child: _passwordForm(context),
    ),
  );
}

/// A check never opens Settings or downloads an update. Show a detected
/// version on the idle dashboard only, after any other route has closed.
class AutomaticUpdateNotice extends StatefulWidget {
  const AutomaticUpdateNotice({super.key, required this.updates, required this.enabled, required this.child});
  final MacUpdates updates;
  final bool enabled;
  final Widget child;

  @override
  State<AutomaticUpdateNotice> createState() => _AutomaticUpdateNoticeState();
}

class _AutomaticUpdateNoticeState extends State<AutomaticUpdateNotice> {
  bool _presenting = false;

  bool get _eligible => mounted && widget.enabled && (Maintenance.canInstall?.call() ?? false) &&
      ModalRoute.of(context)?.isCurrent == true;

  Future<bool> _ask(String title, String body, String accept) async =>
      await showDialog<bool>(
        context: context, barrierDismissible: false,
        builder: (context) => AlertDialog(
          scrollable: true, title: Text(title), content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('بعداً')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(accept)),
          ],
        ),
      ) ?? false;

  Future<void> _offer() async {
    if (_presenting || !_eligible) return;
    final updates = widget.updates;
    if (updates.rolledBack) {
      updates.rolledBack = false;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('اجرای نسخهٔ جدید انجام نشد و به نسخهٔ قبلی برگشتید.')));
      return;
    }
    final version = updates.takeOffer();
    if (version == null) return;
    _presenting = true;
    try {
      final accepted = await _ask('نسخهٔ جدید برنامه',
          'نسخهٔ $version در دسترس است. آن را دریافت کنیم؟', 'دریافت و بررسی نسخه');
      if (!accepted || !_eligible || updates.available != version) return;
      final result = await updates.install(
        canInstall: () => _eligible && updates.available == version,
        confirm: (verified) => _ask('نصب نسخهٔ جدید',
          'نسخهٔ $verified تأیید شد. برای نصب، برنامه بسته می‌شود و دوباره باز خواهد شد. ادامه می‌دهید؟',
          'نصب و اجرای مجدد'),
      );
      if (!mounted) return;
      final message = switch (result) {
        'cancelled' || 'installing' => null,
        'blocked' => 'نصب نسخهٔ جدید به زمان دیگری موکول شد.',
        'older' => 'نسخهٔ دریافت‌شده جدیدتر از نسخهٔ فعلی نیست.',
        'ready' => 'نسخه تأیید شد. از برنامه خارج شوید و برنامهٔ جدید را به Applications منتقل کنید.',
        'failed' => 'به‌روزرسانی انجام نشد.',
        _ => 'اصالت فایل تأیید نشد.',
      };
      if (message != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      _presenting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = ModalRoute.isCurrentOf(context) == true;
    return ListenableBuilder(
      listenable: widget.updates, child: widget.child,
      builder: (context, child) {
        if (current && widget.enabled && !_presenting && !widget.updates.busy &&
            (widget.updates.rolledBack || widget.updates.available != null)) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _offer());
        }
        return child!;
      },
    );
  }
}
