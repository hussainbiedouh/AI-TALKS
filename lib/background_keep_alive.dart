import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the simulation alive while the app is minimized.
abstract class BackgroundKeepAlive {
  Future<void> start();

  Future<void> stop();

  /// Refreshes the ongoing notification text and its Pause/Play action.
  Future<void> update({required String text, required bool isPlaying});

  /// Invoked when the notification's Pause/Play action is tapped.
  void Function()? onTogglePlayPause;
}

/// Desktop needs nothing (Windows keeps timers running while minimized) and
/// web tabs are throttled by the browser, which is out of scope.
class NoopBackgroundKeepAlive implements BackgroundKeepAlive {
  @override
  void Function()? onTogglePlayPause;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> update({required String text, required bool isPlaying}) async {}
}

/// Runs an Android dataSync foreground service so timers and HTTP keep going
/// while the app is in the background.
class AndroidBackgroundKeepAlive implements BackgroundKeepAlive {
  AndroidBackgroundKeepAlive() {
    _channel.setMethodCallHandler(_handleCall);
  }

  static const MethodChannel _channel = MethodChannel('ai_talks/keep_alive');

  @override
  void Function()? onTogglePlayPause;

  // Serializes start/stop/update: a stop issued while start awaits the
  // permission round-trip must win, and updates must not overtake start.
  Future<void> _pending = Future<void>.value();
  int _generation = 0;

  Future<void> _chain(Future<void> Function() action) {
    final next = _pending.then((_) => action());
    // The chain itself must survive a failure, the caller still sees it.
    _pending = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<void> start() {
    final generation = ++_generation;
    return _chain(() async {
      if (generation != _generation) return;
      await _requestNotificationPermission();
      if (generation != _generation) return;
      await _channel.invokeMethod<void>('start');
    });
  }

  @override
  Future<void> stop() {
    _generation++;
    return _chain(() => _channel.invokeMethod<void>('stop'));
  }

  @override
  Future<void> update({required String text, required bool isPlaying}) =>
      _chain(() => _channel.invokeMethod<void>('update', {
            'text': text,
            'isPlaying': isPlaying,
          }));

  Future<void> _handleCall(MethodCall call) async {
    if (call.method == 'onTogglePlayPause') onTogglePlayPause?.call();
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
    return NoopBackgroundKeepAlive();
  }
  return AndroidBackgroundKeepAlive();
}
