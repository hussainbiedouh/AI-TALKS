import 'dart:async';

import 'package:ai_talks/background_keep_alive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('ai_talks/keep_alive');
  late List<String> calls;
  late TestDefaultBinaryMessenger messenger;
  Completer<void>? permissionGate;

  setUp(() {
    calls = [];
    permissionGate = null;
    messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'requestNotificationPermission') {
        final gate = permissionGate;
        if (gate != null) await gate.future;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('a stop during the permission round-trip cancels the start', () async {
    permissionGate = Completer<void>();
    final keepAlive = AndroidBackgroundKeepAlive();
    final start = keepAlive.start();
    await Future<void>.delayed(Duration.zero); // let start reach the await
    final stop = keepAlive.stop();
    permissionGate!.complete();
    await Future.wait([start, stop]);
    expect(calls, ['requestNotificationPermission', 'stop']);
  });

  test('updates are queued after start', () async {
    final keepAlive = AndroidBackgroundKeepAlive();
    final start = keepAlive.start();
    final update = keepAlive.update(text: 'hello', isPlaying: true);
    await Future.wait([start, update]);
    expect(calls, ['requestNotificationPermission', 'start', 'update']);
  });

  test('forwards the notification toggle to the callback', () async {
    final keepAlive = AndroidBackgroundKeepAlive();
    var toggles = 0;
    keepAlive.onTogglePlayPause = () => toggles++;
    await messenger.handlePlatformMessage(
      'ai_talks/keep_alive',
      const StandardMethodCodec()
          .encodeMethodCall(const MethodCall('onTogglePlayPause')),
      (_) {},
    );
    expect(toggles, 1);
  });
}
