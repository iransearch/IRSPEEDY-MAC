import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:irspeedy_mac/main.dart' as app;

import 'package:irspeedy_mac/connection.dart';
import 'package:irspeedy_mac/views.dart';

final window = GlobalKey();
final output = Directory(Platform.environment['IRSPEEDY_PICTURES']!);

Element? visible(bool Function(Widget) matches) {
  Element? result;
  void visit(Element element) {
    if (element.widget is Offstage && (element.widget as Offstage).offstage) return;
    if (matches(element.widget)) result = element;
    element.visitChildren(visit);
  }
  visit(window.currentContext! as Element);
  return result;
}

Future<void> pause([int ms = 750]) async {
  await Future<void>.delayed(Duration(milliseconds: ms));
  await WidgetsBinding.instance.endOfFrame;
}

Future<Element> waitFor(bool Function(Widget) matches) async {
  for (var n = 0; n < 160; n++) {
    await pause(100);
    final hit = visible(matches);
    if (hit != null) return hit;
  }
  throw StateError('Missing control');
}

Future<void> press(Element control, {bool settle = true}) async {
  await Scrollable.ensureVisible(control);
  await pause(70);
  final box = control.findRenderObject()! as RenderBox;
  final where = box.localToGlobal(box.size.center(Offset.zero));
  WidgetsBinding.instance.handlePointerEvent(PointerDownEvent(pointer: 5, position: where));
  await Future<void>.delayed(const Duration(milliseconds: 70));
  WidgetsBinding.instance.handlePointerEvent(PointerUpEvent(pointer: 5, position: where));
  if (settle) await pause();
}

Future<void> pressKey(String name) async =>
    press(await waitFor((w) => w.key == ValueKey(name)));

Connection? link;
String stage = 'startup';
final login = Platform.environment['IRSPEEDY_UI_USERNAME']!.trim();
final password = Platform.environment['IRSPEEDY_UI_PASSWORD']!;
final connect = Platform.environment['IRSPEEDY_UI_CONNECT'] == '1';

bool sensitive(Widget w) {
  if (w is LoginView || w is SimpleDialog || w is AlertDialog) return true;
  if (w is EditableText && w.controller.text.isNotEmpty && !w.readOnly) return true;
  if (w is TextField && (w.controller?.text.isNotEmpty ?? false)) return true;
  final text = w is Text ? w.data : w is SelectableText ? w.data : null;
  if (text == null) return false;
  return text.contains('://') || text.contains(login) || text.contains(password) ||
      RegExp(r'\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b').hasMatch(text);
}

Future<bool> photo(String name, Phase expected) async {
  await WidgetsBinding.instance.endOfFrame;
  final session = link!;
  if (session.phase != expected || session.sharing != null || session.zoneChanged) return false;
  if (expected == Phase.connected && (!session.core.connected || session.exit.ip != null)) return false;
  if (visible(sensitive) != null) throw StateError('Private data');
  final surface = window.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final frame = await surface.toImage(pixelRatio: 2);
  try {
    final png = await frame.toByteData(format: ui.ImageByteFormat.png);
    await File('${output.path}/$name.png').writeAsBytes(png!.buffer.asUint8List(), flush: true);
    stdout.writeln('Captured $name ${frame.width}x${frame.height}');
    return true;
  } finally { frame.dispose(); }
}

Future<void> idlePhoto(String name) async {
  stage = name;
  await pause(300);
  if (!await photo(name, Phase.idle)) throw StateError('Unexpected state');
}

Future<Dashboard> authenticate() async {
  if (login.isEmpty || password.isEmpty) throw StateError('Account unavailable');
  runApp(RepaintBoundary(key: window, child: app.initializeApp()));
  await press(await waitFor((w) => w is Text && w.data == 'فعلاً نه'));
  final theme = await waitFor((w) => w.key == const ValueKey('appearance'));
  if (Theme.of(theme).brightness == Brightness.dark) await press(theme);
  stage = 'sign-in';
  final form = (await waitFor((w) => w is LoginView && !w.busy)).widget as LoginView;
  if (form.remember || form.password.text.isNotEmpty) throw StateError('Unexpected session');
  form.username.text = login;
  form.password.text = password;
  await pressKey('login');
  for (var n = 0; n < 720; n++) {
    await pause(250);
    final hit = visible((w) => w is Dashboard);
    if (hit != null) return hit.widget as Dashboard;
    if (visible((w) => w is SimpleDialog) != null) {
      stage = 'device-limit';
      break;
    }
    final failed = visible((w) => w is LoginView && !w.busy && w.message != null);
    if (failed != null) {
      stage = switch ((failed.widget as LoginView).message) {
        'ورود به حساب تأیید نشد.' => 'sign-in-rejected',
        'حساب غیرفعال است.' => 'account-inactive',
        'اعتبار اشتراک تمام شده است.' => 'account-expired',
        'فهرست سرورها در دسترس نیست. دوباره تلاش کنید.' => 'catalog-unavailable',
        'اطلاعات حساب دریافت نشد. دوباره تلاش کنید.' => 'account-reply-invalid',
        'ارتباط با سرویس برقرار نشد. دوباره تلاش کنید.' => 'service-unavailable',
        'ورود در این نسخه در دسترس نیست.' => 'client-configuration',
        _ => 'sign-in-unavailable',
      };
      break;
    }
  }
  throw StateError('Sign-in did not complete');
}

Future<void> primaryPages(Dashboard dashboard) async {
  final session = dashboard.link;
  stage = 'server-list';
  final pools = dashboard.account.pools.where((p) => !p.residential).toList();
  await pause();
  for (var i = 0; i < 180 && session.catalog.busy; i++) {
    if (pools.where((p) => session.catalog.latency(p) != null).length >= 6) break;
    await pause(250);
  }
  await waitFor((w) => w.key == const ValueKey('open-settings'));
  await idlePhoto('01-servers');
  await pressKey('open-settings');
  await waitFor((w) => w.key == const ValueKey('settings-methods'));
  await idlePhoto('02-settings');
  await pressKey('settings-methods');
  await waitFor((w) => w.key == const ValueKey('mode-proxy'));
  await idlePhoto('03-connection-methods');
  if (connect && pools.isNotEmpty) {
    await pressKey('mode-proxy');
    await pressKey('settings-save');
    await waitFor((w) => w.key == const ValueKey('settings-methods'));
  } else {
    await pressKey('settings-close');
  }
  await pressKey('settings-close');
  if (!connect) return;
  stage = 'available-pool';
  if (pools.isEmpty) throw StateError('No VPN pool');
  for (var i = 0; i < 180 && session.catalog.busy && session.catalog.fastest(pools) == null; i++) {
    await pause(250);
  }
  if (session.catalog.fastest(pools) == null) throw StateError('No success');
  stage = 'connect';
  final button = await waitFor((w) => w is Text && w.data == 'اتصال');
  await press(button, settle: false);
  await pause(35);
  if (session.phase == Phase.starting && visible((w) => w is Text && w.data == 'لغو اتصال') != null) {
    await photo('04-connecting', Phase.starting);
  }
  for (var n = 0; n < 1250 && session.phase == Phase.starting; n++) {
    await pause(100);
  }
  stage = session.message == 'مجوز شبکه و تنظیمات پروکسی قبلی را بررسی کنید.'
      ? 'proxy-unavailable' : 'connected-screen';
  if (session.phase != Phase.connected || session.mode != Mode.proxy ||
      !session.core.connected) throw StateError('Connection not verified');
  await pause(450);
  if (visible((w) => w is Text && w.data == 'قطع اتصال') == null ||
      !await photo('05-connected', Phase.connected)) throw StateError('Connected frame unavailable');
}

Future<void> settingsPages(Dashboard dashboard) async {
  final session = dashboard.link;
  if (session.phase != Phase.idle || session.core.connected) return;
  await pause(500);
  if (visible((w) => w.key == const ValueKey('open-settings')) == null) return;
  await pressKey('open-settings');
  await waitFor((w) => w.key == const ValueKey('settings-methods'));
  for (final (button, check, name) in [
    ('settings-shield', 'تنظیمات شیلد', '06-shield'),
    ('settings-share', 'اشتراک با پراکسی', '07-sharing'),
    ('settings-password', 'رمز عبور فعلی', '08-password'),
  ]) {
    await pressKey(button);
    await waitFor((w) => w is Text && w.data == check);
    await idlePhoto(name);
    await pressKey('settings-close');
  }
  await pressKey('settings-methods');
  await pressKey('settings-split');
  await waitFor((w) => w.key == const ValueKey('split-enable'));
  await idlePhoto('09-split-tunnel');
  await pressKey('settings-close');
  await pressKey('settings-close');
  await pressKey('settings-close');
  if (dashboard.account.pools.any((p) => p.residential) &&
      dashboard.account.pools.any((p) => !p.residential)) {
    await press(await waitFor((w) => w is Text && w.data == 'RESIDENTIAL'));
    for (var n = 0; n < 60 && session.catalog.busy; n++) {
      await pause(250);
    }
    if (visible((w) => w.key == const ValueKey(true)) != null) {
      await idlePhoto('10-residential');
    }
  }
}

Future<void> capture() async {
  final dashboard = await authenticate();
  link = dashboard.link;
  try {
    await primaryPages(dashboard);
  } finally {
    final last = stage;
    await dashboard.link.stop();
    await dashboard.link.core.recover();
    try {
      await settingsPages(dashboard);
    } catch (_) {
      stderr.writeln('Optional pages stopped');
    }
    stage = last;
  }
}

Future<void> main() async {
  var status = 0;
  try {
    await capture();
  } catch (_) {
    stderr.writeln('Capture stopped at $stage');
    status = 1;
  } finally {
    final session = link;
    if (session != null) {
      try {
        await session.stop();
        await session.catalog.clear();
        await session.core.recover();
        if (session.phase != Phase.idle || session.core.connected) throw StateError('Active');
        stdout.writeln('Network cleanup complete');
      } catch (_) {
        stderr.writeln('Network cleanup needs review');
        status = 1;
      }
    }
  }
  exit(status);
}
