// Mac runner only. Capture the live Flutter surface of the normal application.
// No fake session, no seeded user defaults, no lookup of test credentials.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:irspeedy_mac/main.dart' as app;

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

Future<void> press(Element control) async {
  await Scrollable.ensureVisible(control);
  await pause(70);
  final box = control.findRenderObject()! as RenderBox;
  final where = box.localToGlobal(box.size.center(Offset.zero));
  WidgetsBinding.instance.handlePointerEvent(PointerDownEvent(pointer: 5, position: where));
  await Future<void>.delayed(const Duration(milliseconds: 70));
  WidgetsBinding.instance.handlePointerEvent(PointerUpEvent(pointer: 5, position: where));
  await pause();
}

Future<void> pressKey(String name) async =>
    press(await waitFor((w) => w.key == ValueKey(name)));

Future<void> photo(String name) async {
  await pause();
  if (visible((w) => w is TextField && (w.controller?.text.isNotEmpty ?? false)) != null) {
    throw StateError('Non-empty field');
  }
  final layer = window.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final frame = await layer.toImage(pixelRatio: 2);
  try {
    final png = await frame.toByteData(format: ui.ImageByteFormat.png);
    await File('${output.path}/$name.png').writeAsBytes(png!.buffer.asUint8List(), flush: true);
    stdout.writeln('Captured $name ${frame.width}x${frame.height}');
  } finally { frame.dispose(); }
}

Future<void> capture() async {
  runApp(RepaintBoundary(key: window, child: app.initializeApp()));
  await waitFor((w) => w is Text && w.data == 'فعلاً نه');
  await photo('01-install');
  await press(await waitFor((w) => w is Text && w.data == 'فعلاً نه'));
  final toggle = await waitFor((w) => w.key == const ValueKey('appearance'));
  if (Theme.of(toggle).brightness == Brightness.dark) await press(toggle);
  await waitFor((w) => w is TextField && w.enabled == true);
  await photo('02-login-light');
  await pressKey('appearance');
  if (Theme.of(toggle).brightness != Brightness.dark) throw StateError('Appearance');
  await photo('03-login-dark');
  await pressKey('appearance');
  await pressKey('login');
  await waitFor((w) => w is Text && w.data == 'نام کاربری و رمز عبور را وارد کنید.');
  await photo('04-login-validation');
}

Future<void> main() async {
  try {
    await capture().timeout(const Duration(seconds: 105));
    exit(0);
  } catch (error, stack) {
    stderr.writeln('Window capture failed: ${error.runtimeType}');
    stderr.writeln(stack);
    exit(1);
  }
}
