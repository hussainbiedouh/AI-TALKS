
import 'dart:async';

import 'package:ai_talks/tts_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';

class FakeTts extends FlutterTts {
  final List<String> spoken = [];
  final List<Map<String, String>> voicesSet = [];
  final List<double> speechRates = [];
  int stopCalls = 0;
  bool failSetVoice = false;
  bool failGetVoices = false;
  Completer<void>? setVoiceGate;
  VoidCallback? onComplete;
  VoidCallback? onCancel;
  ErrorHandler? onError;

  static const Map<String, String> platformDefaultVoice = {
    'name': 'Default Voice',
    'locale': 'en-US',
  };

  @override
  Future<dynamic> speak(String text, {bool focus = false}) async {
    spoken.add(text);
    return 1;
  }

  @override
  Future<dynamic> setVoice(Map<String, String> voice) async {
    if (failSetVoice) throw Exception('voice unavailable');
    final gate = setVoiceGate;
    if (gate != null) await gate.future;
    voicesSet.add(voice);
    return 1;
  }

  @override
  Future<dynamic> setSpeechRate(double rate) async {
    speechRates.add(rate);
    return 1;
  }

  @override
  Future<dynamic> get getDefaultVoice async => platformDefaultVoice;

  @override
  Future<dynamic> get getVoices async {
    if (failGetVoices) throw Exception('voices unavailable');
    return [
      {'name': 'Voice B', 'locale': 'en-US'},
      {'name': 'Voice A', 'locale': 'en-GB'},
      {'name': 'Voice B', 'locale': 'en-US'},
      {'name': '', 'locale': 'xx'},
      {'locale': 'yy'},
    ];
  }

  @override
  Future<dynamic> stop() async {
    stopCalls++;
    return 1;
  }

  @override
  Future<dynamic> awaitSpeakCompletion(bool awaitCompletion) async => 1;

  @override
  void setCompletionHandler(VoidCallback callback) => onComplete = callback;

  @override
  void setCancelHandler(VoidCallback callback) => onCancel = callback;

  @override
  void setErrorHandler(ErrorHandler handler) => onError = handler;

  void finishUtterance() => onComplete?.call();
}

/// Platform voice queries that never answer.
/// speak() acknowledges nothing: only the timeout can free the queue.
class HangingSpeakTts extends FakeTts {
  @override
  Future<dynamic> speak(String text, {bool focus = false}) {
    spoken.add(text);
    return Completer<dynamic>().future;
  }
}

class HangingInitTts extends FakeTts {
  @override
  Future<dynamic> awaitSpeakCompletion(bool awaitCompletion) =>
      Completer<dynamic>().future;
}

class HangingVoicesTts extends FakeTts {
  @override
  Future<dynamic> get getDefaultVoice => Completer<dynamic>().future;

  @override
  Future<dynamic> get getVoices => Completer<dynamic>().future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeTts tts;
  late TtsService service;

  setUp(() {
    tts = FakeTts();
    service = TtsService(tts: tts);
  });

  tearDown(() => service.dispose());

  test('init finishes and speech works when voice queries hang', () async {
    final hanging = HangingVoicesTts();
    final fast = TtsService(
      tts: hanging,
      platformTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(fast.dispose);

    await fast.init().timeout(const Duration(seconds: 2));
    await fast.setEnabled(true);
    fast.enqueue('hello');

    expect(hanging.spoken, ['hello']);
  });

  test('init survives a hanging speak-completion setup', () async {
    final hanging = HangingInitTts();
    final fast = TtsService(
      tts: hanging,
      platformTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(fast.dispose);

    await fast.init().timeout(const Duration(seconds: 2));
    await fast.setEnabled(true);
    fast.enqueue('hello');

    expect(hanging.spoken, ['hello']);
  });

  test('a hung speak does not silence the queue', () async {
    final hanging = HangingSpeakTts();
    final fast = TtsService(
      tts: hanging,
      platformTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(fast.dispose);
    await fast.init();
    await fast.setEnabled(true);

    fast.enqueue('a');
    fast.enqueue('b');
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(hanging.spoken, ['a', 'b']); // 'a' timed out, 'b' got its turn
  });

  test('getVoices returns empty when the platform hangs', () async {
    final fast = TtsService(
      tts: HangingVoicesTts(),
      platformTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(fast.dispose);
    expect(await fast.getVoices(), isEmpty);
  });

  test('enqueue does nothing while disabled', () async {
    await service.init();
    service.enqueue('hello');
    expect(tts.spoken, isEmpty);
  });

  test('speaks items one at a time in FIFO order', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a');
    service.enqueue('b');
    expect(tts.spoken, ['a']);
    tts.finishUtterance();
    expect(tts.spoken, ['a', 'b']);
  });

  test('getVoices filters, dedupes and sorts by locale then name', () async {
    final voices = await service.getVoices();
    expect(
      voices.map((voice) => '${voice.locale} - ${voice.name}'),
      ['en-GB - Voice A', 'en-US - Voice B'],
    );
  });

  test('getVoices returns empty when the platform fails', () async {
    tts.failGetVoices = true;
    expect(await service.getVoices(), isEmpty);
  });

  test('applies each item voice in FIFO order', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a', voiceName: 'Voice A', voiceLocale: 'en-GB');
    service.enqueue('b', voiceName: 'Voice B', voiceLocale: 'en-US');
    await pumpEventQueue();
    expect(tts.spoken, ['a']);
    expect(tts.voicesSet, [
      {'name': 'Voice A', 'locale': 'en-GB'},
    ]);

    tts.finishUtterance();
    await pumpEventQueue();
    expect(tts.spoken, ['a', 'b']);
    expect(tts.voicesSet, [
      {'name': 'Voice A', 'locale': 'en-GB'},
      {'name': 'Voice B', 'locale': 'en-US'},
    ]);
  });

  test('restores the platform default after a custom voice', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a', voiceName: 'Voice A', voiceLocale: 'en-GB');
    service.enqueue('b');
    await pumpEventQueue();
    tts.finishUtterance();
    await pumpEventQueue();
    expect(tts.voicesSet, [
      {'name': 'Voice A', 'locale': 'en-GB'},
      {'name': 'Default Voice', 'locale': 'en-US'},
    ]);
  });

  test('a failing setVoice does not block the queue', () async {
    await service.init();
    await service.setEnabled(true);
    tts.failSetVoice = true;
    service.enqueue('a', voiceName: 'Broken', voiceLocale: 'xx');
    service.enqueue('b');
    await pumpEventQueue();
    expect(tts.spoken, ['a']);
    tts.finishUtterance();
    await pumpEventQueue();
    expect(tts.spoken, ['a', 'b']);
  });

  test('disabling while a voice is applied skips the pending utterance',
      () async {
    await service.init();
    await service.setEnabled(true);
    final gate = Completer<void>();
    tts.setVoiceGate = gate;
    service.enqueue('a', voiceName: 'Voice A', voiceLocale: 'en-GB');
    service.enqueue('b');
    await pumpEventQueue();
    expect(tts.spoken, isEmpty);

    await service.setEnabled(false);
    gate.complete();
    await pumpEventQueue();
    expect(tts.spoken, isEmpty);
  });

  test('platformSpeechRate maps the multiplier onto the platform normal',
      () {
    expect(platformSpeechRate(1.0), 0.5);
    expect(platformSpeechRate(2.0), 1.0);
    expect(platformSpeechRate(0.5), 0.25);
    expect(platformSpeechRate(10.0), 1.5);
    expect(platformSpeechRate(0.1), 0.1);
  });

  test('applies the speech rate per queued item', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a', speed: 2.0);
    service.enqueue('b', speed: 0.5);
    await pumpEventQueue();
    expect(tts.speechRates, [platformSpeechRate(2.0)]);

    tts.finishUtterance();
    await pumpEventQueue();
    expect(tts.speechRates, [platformSpeechRate(2.0), platformSpeechRate(0.5)]);
  });

  test('preview speaks while disabled and keeps enabled false', () async {
    await service.init();
    service.preview('sample', voiceName: 'Voice A', voiceLocale: 'en-GB');
    await pumpEventQueue();
    expect(service.enabled, isFalse);
    expect(tts.spoken, ['sample']);

    tts.finishUtterance();
    await pumpEventQueue();
    expect(tts.spoken, ['sample']);
    expect(service.enabled, isFalse);
  });

  test('preview is a no-op after dispose', () async {
    await service.init();
    service.dispose();
    service.preview('sample');
    await pumpEventQueue();
    expect(tts.spoken, isEmpty);
  });

  test('currentLabel follows the queue and clears when idle', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a', displayLabel: 'Alice: a');
    expect(service.currentLabel.value, 'Alice: a');
    service.enqueue('b', displayLabel: 'Bob: b');
    tts.finishUtterance();
    expect(service.currentLabel.value, 'Bob: b');
    tts.finishUtterance();
    expect(service.currentLabel.value, isNull);
  });

  test('disabling read-aloud clears the current label', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a', displayLabel: 'Alice: a');
    expect(service.currentLabel.value, 'Alice: a');
    await service.setEnabled(false);
    expect(service.currentLabel.value, isNull);
  });

  test('error advances to the next item', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a');
    service.enqueue('b');
    tts.onError?.call('engine error');
    expect(tts.spoken, ['a', 'b']);
  });

  test('queued items pump after init completes', () async {
    await service.setEnabled(true);
    service.enqueue('early');
    expect(tts.spoken, isEmpty); // handlers not registered yet
    await service.init();
    expect(tts.spoken, ['early']);
  });

  test('disabling clears the queue and stops speech', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a');
    service.enqueue('b');
    await service.setEnabled(false);
    expect(tts.stopCalls, 1);
    tts.finishUtterance(); // stale callback from the stopped utterance
    expect(tts.spoken, ['a']);
    await service.setEnabled(true);
    expect(tts.spoken, ['a']); // queue was cleared
  });

  test('dispose stops speech and ignores later enqueues', () async {
    await service.init();
    await service.setEnabled(true);
    service.enqueue('a');
    service.dispose();
    service.enqueue('b');
    tts.finishUtterance();
    expect(tts.spoken, ['a']);
    expect(tts.stopCalls, 1);
  });
}
