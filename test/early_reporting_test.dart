import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/maintenance.dart';

void main() {
  testWidgets('a startup fault waits for the saved opt-out before reporting', (tester) async {
    const channel = MethodChannel('com.irspeedy.client.mac/control');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final choice = Completer<bool>();
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'diagnosticsConsent' || call.arguments != null) throw StateError('unexpected');
      reads++;
      return choice.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(Maintenance.configured, isTrue);
    final ready = Maintenance.loadReporting();
    var finished = false;
    final event = Maintenance.report(Fault.flutter).then((_) { finished = true; });
    await tester.pump();
    expect(reads, 1);
    expect(finished, isFalse);
    expect(Maintenance.consent, isFalse);
    choice.complete(false);
    await tester.pump();
    await ready;
    await event;
    expect(finished, isTrue);
    expect(reads, 1);
    expect(Maintenance.consent, isFalse);
  });
}
