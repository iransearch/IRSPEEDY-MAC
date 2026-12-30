import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pointycastle/api.dart' show KeyParameter;
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/macs/hmac.dart';

import 'account.dart';

const _version = String.fromEnvironment('APP_VERSION', defaultValue: '0.0.0');
const _build = String.fromEnvironment('BUILD_NUMBER', defaultValue: '0');
const _channel = MethodChannel('com.irspeedy.client.mac/control');

// No exception message, stack text, URLs, profile, account or device identifier
// enters the wire format. The ingest credential grants no read access.
enum Fault { flutter, asynchronous, core, login }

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
  static final _relay = CrashRelay.parse(const String.fromEnvironment('IRSPEEDY_CRASHRELAY_DSN'));
  static bool _installed = false;
  static bool get configured => _relay != null;
  static bool get consent => _relay?.enabled ?? false;

  static void initialize() {
    if (_installed || !configured) return;
    _installed = true;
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
    unawaited(_restore());
  }

  static int _revision = 0;
  static Future<void> _restore() async {
    final id = _revision;
    try {
      final active = await _channel.invokeMethod<bool>('diagnosticsConsent');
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

  static Future<void> report(Fault fault) => _relay?.report(fault) ?? Future.value();
}

typedef ChangePassword = Future<void> Function(String current, String next);

/// Returns the queued password only after the shop has confirmed acceptance.
/// The caller re-authenticates once before offering to persist the change.
Future<String?> showMaintenance(BuildContext context, {required ChangePassword? onPassword}) =>
    showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _MaintenanceDialog(onPassword),
    );

class _MaintenanceDialog extends StatefulWidget {
  const _MaintenanceDialog(this.onPassword);
  final ChangePassword? onPassword;
  @override
  State<_MaintenanceDialog> createState() => _MaintenanceDialogState();
}

class _MaintenanceDialogState extends State<_MaintenanceDialog> {
  final old = TextEditingController();
  final next = TextEditingController();
  final confirmation = TextEditingController();
  bool editing = false, busy = false;
  String? notice;

  void _clear() {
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
    setState(() { busy = true; notice = null; });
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

  Future<String?> _verify() async {
    final outcome = await _channel.invokeMethod<String>('verifyUpdate');
    return switch (outcome) {
      'cancelled' => null,
      'older' => 'نسخهٔ انتخاب‌شده جدیدتر از نسخهٔ فعلی نیست.',
      'ready' => 'نسخه تأیید شد. اتصال را قطع کنید، از برنامه خارج شوید و برنامهٔ جدید را به Applications منتقل کنید.',
      _ => 'اصالت فایل تأیید نشد. نسخهٔ جدید را از صفحهٔ دریافت بگیرید.',
    };
  }

  Widget _secret(TextEditingController controller, String label) => TextField(
    controller: controller, obscureText: true, enabled: !busy,
    autocorrect: false, enableSuggestions: false, textDirection: TextDirection.ltr,
    decoration: InputDecoration(labelText: label),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      scrollable: true,
      title: Text(editing ? 'تغییر رمز' : 'حساب و برنامه'),
      content: SizedBox(width: 350, child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (editing) ...[
            _secret(old, 'رمز فعلی'),
            const SizedBox(height: 10),
            _secret(next, 'رمز جدید'),
            const SizedBox(height: 10),
            _secret(confirmation, 'تکرار رمز جدید'),
            const SizedBox(height: 10),
            const Text('پس از ثبت درخواست، دوباره با رمز جدید وارد می‌شوید. اعمال تغییر ممکن است کمی زمان ببرد.'),
          ] else ...[
            if (widget.onPassword != null)
              ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.lock_outline),
                title: const Text('تغییر رمز'), enabled: !busy,
                onTap: () => setState(() { editing = true; notice = null; })),
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.system_update_alt),
              title: const Text('دریافت نسخهٔ جدید'), subtitle: const Text('نسخهٔ فعلی ' + _version),
              enabled: !busy, onTap: () => _perform(_releases)),
            ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.verified_outlined),
              title: const Text('بررسی و باز کردن فایل به‌روزرسانی'),
              enabled: !busy, onTap: () => _perform(_verify)),
            if (Maintenance.configured)
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('گزارش خطا'),
                subtitle: const Text('ارسال نوع خطا، زمان و نسخهٔ برنامه، بدون اطلاعات حساب'),
                value: Maintenance.consent, onChanged: busy ? null : (value) => _perform(() async {
                  await Maintenance.setConsent(value);
                  return null;
                })),
          ],
          if (busy) const LinearProgressIndicator(),
          if (notice != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(notice!)),
        ],
      )),
      actions: [
        TextButton(onPressed: busy ? null : () {
          if (!editing) {
            Navigator.of(context).pop();
          } else {
            _clear();
            setState(() { editing = false; notice = null; });
          }
        }, child: Text(editing ? 'انصراف' : 'بستن')),
        if (editing) FilledButton(onPressed: busy ? null : () => _perform(_change),
          child: const Text('ثبت تغییر رمز')),
      ],
    ),
  );
}
