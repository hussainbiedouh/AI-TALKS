import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the simulation alive while the app is minimized.
abstract class BackgroundKeepAlive {
  Future<void> start();

  Future<void> stop();
}

/// Desktop needs nothing (Windows keeps timers running while minimized) and
/// web tabs are throttled by the browser, which is out of scope.
class NoopBackgroundKeepAlive implements BackgroundKeepAlive {
  const NoopBackgroundKeepAlive();

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}
}

/// Runs an Android dataSync foreground service so timers and HTTP keep going
/// while the app is in the background.
class AndroidBackgroundKeepAlive implements BackgroundKeepAlive {
  static const MethodChannel _channel = MethodChannel('ai_talks/keep_alive');

  // A stop issued while start awaits the permission round-trip must win.
  int _generation = 0;

  @override
  Future<void> start() async {
    final generation = ++_generation;
    await _requestNotificationPermission();
    if (generation != _generation) return;
    await _channel.invokeMethod<void>('start');
  }

  @override
  Future<void> stop() async {
    _generation++;
    await _channel.invokeMethod<void>('stop');
  }

  Future<void> _requestNotificationPermission() async {
    try {
      await _channel.invokeMethod<void>('requestNotificationPermission');
    } catch (_) {
      // Pre-Android 13 needs no notification permission.
    }
  }
}

BackgroundKeepAlive createBackgroundKeepAlive() {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return const NoopBackgroundKeepAlive();
  }
  return AndroidBackgroundKeepAlive();
}
