import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/maintenance.dart';

const _key = '00000000-0000-4000-8000-000000000001';
final _dsn = 'https://ingest.example|$_key|' + 'a' * 64;
const _channel = MethodChannel('com.irspeedy.client.mac/control');

void main() {
  test('CrashRelay rejects insecure destinations and malformed ingest keys', () {
    for (final value in [
      '', _dsn.replaceFirst('https:', 'http:'),
      _dsn.replaceFirst('ingest', 'name@ingest'),
      _dsn.replaceFirst('.example', '.example/private'),
      _dsn.replaceFirst('.example', '.example?query'),
      _dsn.replaceFirst(_key, 'INVALID'), _dsn + 'x',
    ]) {
      expect(CrashRelay.parse(value), isNull);
    }
  });

  test('only fixed, unexpected startup categories can reach CrashRelay', () async {
    for (final code in ['approval', 'network', 'health', 'installation', 'apps', 'private-data']) {
      expect(Fault.startup(PlatformException(code: code)), isNull);
    }
    expect(Fault.startup(StateError('private-data')), isNull);
    final events = <String>[];
    final relay = CrashRelay.parse(_dsn, post: (uri, headers, body) async {
      final data = utf8.decode(body);
      expect(data, isNot(contains('private-data')));
      final record = jsonDecode(data) as Map<String, dynamic>;
      expect(record['kind'], 'non_fatal');
      events.add(record['exception_type'] as String);
      return (code: 202, retry: null);
    })!;
    for (final code in ['handshake', 'coreSignature', 'engine', 'coreLaunch']) {
      final error = PlatformException(code: code, message: 'private-data', details: 'private-data');
      await relay.report(Fault.startup(error)!);
    }
    expect(events, ['Mac.serviceStart', 'Mac.corePreparation', 'Mac.coreStart']);
  });

  test('first fault is reported automatically with a fixed schema and duplicate suppression', () async {
    var count = 0;
    late Map<String, String> sentHeaders;
    late Map<String, dynamic> record;
    Uri? destination;
    final relay = CrashRelay.parse(_dsn, post: (uri, headers, body) async {
      count++;
      destination = uri;
      sentHeaders = headers;
      record = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      return (code: 202, retry: null);
    })!;
    await relay.report(Fault.flutter);
    expect(count, 1);
    await relay.report(Fault.flutter);
    expect(count, 1);
    expect(destination.toString(), 'https://ingest.example/v1/ingest/event');
    expect(sentHeaders['X-Project-Key'], _key);
    expect(sentHeaders['X-Signature'], matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(record.keys, unorderedEquals(['schema_version', 'event_id', 'timestamp',
      'kind', 'severity', 'app', 'exception_type']));
    expect(record['event_id'], matches(RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    expect(record['app']['platform'], 'macos');
    expect(record['exception_type'], 'Mac.flutter');
    await relay.report(Fault.core);
    expect(count, 2);
  });

  test('a service rate limit or unavailable platform suppresses other faults', () async {
    for (final status in [429, 422, 503]) {
      var count = 0;
      final relay = CrashRelay.parse(_dsn, post: (uri, headers, body) async {
        count++;
        return (code: status, retry: 300);
      })!;
      await relay.report(Fault.login);
      await relay.report(Fault.core);
      expect(count, 1);
    }
  });

  testWidgets('automatic reporting ignores old settings and has no user control', (tester) async {
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    const configured = String.fromEnvironment('IRSPEEDY_CRASHRELAY_DSN') != '';
    expect(Maintenance.configured, configured);
    var attempts = 0;
    // Intercept the transport before it can create a socket.
    await HttpOverrides.runZoned(() => Maintenance.report(Fault.flutter),
        createHttpClient: (_) {
      attempts++;
      throw const SocketException('offline test');
    });
    expect(attempts, configured ? 1 : 0);
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
      body: TextButton(onPressed: () => showMaintenance(context, onPassword: null),
          child: const Text('Open')),
    ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final label = find.text('گزارش خودکار خطا');
    expect(label, configured ? findsOneWidget : findsNothing);
    if (configured) {
      final tile = tester.widget<ListTile>(find.ancestor(of: label, matching: find.byType(ListTile)));
      expect(tile.onTap, isNull);
      expect(tile.trailing, isNull);
      expect(find.ancestor(of: label, matching: find.byType(SwitchListTile)), findsNothing);
    }
    expect(calls, isNot(contains('diagnosticsConsent')));
  });

  testWidgets('password dialog rejects mismatches and only resolves after success', (tester) async {
    final results = <String?>[];
    var posts = 0;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
      body: TextButton(onPressed: () async {
        final next = await showMaintenance(context, onPassword: (old, next) async {
          posts++;
        });
        results.add(next);
      }, child: const Text('Open')),
    ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تغییر رمز'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(3));
    expect(tester.widgetList<TextField>(fields).every((f) => f.obscureText), isTrue);
    await tester.enterText(fields.at(0), 'old');
    await tester.enterText(fields.at(1), '01234');
    await tester.enterText(fields.at(2), '01235');
    await tester.tap(find.byKey(const ValueKey('settings-save')));
    await tester.pumpAndSettle();
    expect(posts, 0);
    expect(results, isEmpty);
    await tester.enterText(fields.at(2), '01234');
    await tester.tap(find.byKey(const ValueKey('settings-save')));
    await tester.pumpAndSettle();
    expect(posts, 1);
    expect(results, ['01234']);
  });

  testWidgets('password-only route keeps each field hidden until explicitly revealed', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 610);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    var changed = false;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
      body: TextButton(onPressed: () => showMaintenance(context, passwordOnly: true,
        onPassword: (old, next) async { changed = true; }), child: const Text('Open')),
    ))));
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    await tap(find.text('Open'));
    expect(find.text('به‌روزرسانی'), findsNothing);
    final fields = find.byType(TextField);
    expect(tester.widgetList<TextField>(fields).every((f) => f.obscureText), isTrue);
    for (final (i, name) in ['رمز عبور فعلی', 'رمز عبور جدید', 'تکرار رمز عبور جدید'].indexed) {
      await tap(find.byTooltip('نمایش $name'));
      expect(tester.widget<TextField>(fields.at(i)).obscureText, isFalse);
      expect(tester.widgetList<TextField>(fields).where((f) => !f.obscureText), hasLength(1));
      await tap(find.byTooltip('پنهان کردن $name'));
    }
    await tap(find.byKey(const ValueKey('settings-close')));
    expect(fields, findsNothing);
    expect(changed, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unverified updates never offer installation', (tester) async {
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      return 'rejected';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
      body: TextButton(onPressed: () => showMaintenance(context, onPassword: null),
          child: const Text('Open')),
    ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('بررسی و باز کردن فایل به‌روزرسانی'));
    await tester.pumpAndSettle();
    expect(calls, ['verifyUpdate']);
    expect(find.textContaining('اصالت فایل تأیید نشد'), findsOneWidget);
    expect(find.textContaining('Applications'), findsNothing);
    await tester.tap(find.text('بستن'));
    await tester.pumpAndSettle();
  });
}
