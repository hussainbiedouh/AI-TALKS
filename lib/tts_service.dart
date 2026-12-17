import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, kIsWeb;
import 'package:flutter_tts/flutter_tts.dart';

/// A platform TTS voice, as listed by [TtsService.getVoices].
class TtsVoice {
  const TtsVoice({required this.name, required this.locale});

  final String name;
  final String locale;

  @override
  bool operator ==(Object other) =>
      other is TtsVoice && other.name == name && other.locale == locale;

  @override
  int get hashCode => Object.hash(name, locale);
}

/// Converts a user-facing speed multiplier into the platform speech rate.
/// flutter_tts: Android accepts 0-1.5 with 0.5 as normal, Windows maps
/// (rate - 0.5) * 15 to the SAPI rate (0.5 = normal), and web uses 1.0 as
/// normal.
double platformSpeechRate(double multiplier) {
  final base = kIsWeb ? 1.0 : 0.5;
  return (base * multiplier).clamp(0.1, 1.5);
}

class _SpeechItem {
  const _SpeechItem(
    this.text, {
    this.voiceName,
    this.voiceLocale,
    this.speed,
    this.displayLabel,
    this.isPreview = false,
  });

  final String text;
  final String? voiceName;
  final String? voiceLocale;
  final double? speed;

  /// Short UI label for what is being read, e.g. 'Alice: hello'.
  final String? displayLabel;
  // Previews may speak while read-aloud is off: they are explicit user actions.
  final bool isPreview;
}

/// Queued TTS wrapper. Callers never await speech: [enqueue] returns
/// immediately and utterances play FIFO in the background.
class TtsService {
  TtsService({
    FlutterTts? tts,
    Duration platformTimeout = const Duration(seconds: 3),
  })  : _tts = tts ?? FlutterTts(),
        _platformTimeout = platformTimeout;

  final FlutterTts _tts;

  /// Bound on best-effort platform calls: a hung engine must never keep TTS
  /// uninitialized or stall the speech queue forever.
  final Duration _platformTimeout;
  final Queue<_SpeechItem> _queue = Queue<_SpeechItem>();
  bool _enabled = false;
  bool _speaking = false;
  bool _initialized = false;
  bool _disposed = false;
  TtsVoice? _defaultVoice;
  bool _customVoiceSet = false;
  // Bumped by disable/dispose so an utterance awaiting a voice change does not
  // speak after the queue was stopped.
  int _generation = 0;

  bool get enabled => _enabled;

  final ValueNotifier<String?> _currentLabel = ValueNotifier<String?>(null);

  /// Label of the item currently being read; null when idle. Read-only: only
  /// the queue may change it.
  ValueListenable<String?> get currentLabel => _currentLabel;

  Future<void> init() async {
    if (_initialized) return;
    // Best effort: a failing or hanging platform call must not leave TTS
    // permanently dead. Items enqueued meanwhile wait in the queue and pump
    // once init completes.
    try {
      await _tts.awaitSpeakCompletion(false).timeout(_platformTimeout);
    } catch (_) {
      // The queue still works from the completion handlers below.
    }
    _tts.setCompletionHandler(_onUtteranceDone);
    _tts.setCancelHandler(_onUtteranceDone);
    _tts.setErrorHandler((dynamic message) => _onUtteranceDone());
    await _captureDefaultVoice();
    _initialized = true;
    _speakNext();
  }

  /// Platform voices for per-agent selection, sorted by locale then name.
  /// Returns [] when the platform cannot list them.
  Future<List<TtsVoice>> getVoices() async {
    try {
      final raw = await _tts.getVoices.timeout(_platformTimeout);
      if (raw is! List) return <TtsVoice>[];
      final seen = <String>{};
      final voices = <TtsVoice>[];
      for (final entry in raw) {
        if (entry is! Map) continue;
        final name = entry['name'];
        if (name is! String || name.isEmpty) continue;
        final locale = entry['locale'];
        final voice = TtsVoice(
          name: name,
          locale: locale is String ? locale : '',
        );
        if (seen.add('${voice.name}\u0000${voice.locale}')) {
          voices.add(voice);
        }
      }
      voices.sort((a, b) {
        final byLocale = a.locale.compareTo(b.locale);
        return byLocale != 0 ? byLocale : a.name.compareTo(b.name);
      });
      return voices;
    } catch (_) {
      return <TtsVoice>[];
    }
  }

  /// Remembers the platform default once, so default-voice items can restore
  /// it after a custom voice was applied. Best effort.
  Future<void> _captureDefaultVoice() async {
    try {
      final raw = await _tts.getDefaultVoice.timeout(_platformTimeout);
      if (raw is Map) {
        final name = raw['name'];
        if (name is String && name.isNotEmpty) {
          final locale = raw['locale'];
          _defaultVoice = TtsVoice(
            name: name,
            locale: locale is String ? locale : '',
          );
          return;
        }
      }
    } catch (_) {
      // getDefaultVoice is Android-only; fall back to the listed voices.
    }
    final voices = await getVoices();
    if (voices.isNotEmpty) _defaultVoice = voices.first;
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    if (!value) {
      _generation++;
      _queue.clear();
      _speaking = false;
      _currentLabel.value = null;
      await _tts.stop();
    } else {
      _speakNext();
    }
  }

  void enqueue(
    String text, {
    String? voiceName,
    String? voiceLocale,
    double? speed,
    String? displayLabel,
  }) {
    if (_disposed || !_enabled || text.trim().isEmpty) return;
    _queue.add(_SpeechItem(
      text,
      voiceName: voiceName,
      voiceLocale: voiceLocale,
      speed: speed,
      displayLabel: displayLabel,
    ));
    _speakNext();
  }

  /// Speaks [text] even while read-aloud is off: an explicit user action that
  /// never flips [enabled]. Joins the same FIFO queue as normal speech, so it
  /// never overlaps another utterance.
  void preview(
    String text, {
    String? voiceName,
    String? voiceLocale,
    double speed = 1.0,
  }) {
    if (_disposed || text.trim().isEmpty) return;
    _queue.add(_SpeechItem(
      text,
      voiceName: voiceName,
      voiceLocale: voiceLocale,
      speed: speed,
      isPreview: true,
    ));
    _speakNext();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _queue.clear();
    _currentLabel.dispose();
    _tts.stop().catchError((Object _) => 0);
  }

  void _speakNext() {
    if (!_initialized || _speaking || _queue.isEmpty || _disposed) {
      if (!_speaking && _queue.isEmpty && !_disposed) {
        _currentLabel.value = null;
      }
      return;
    }
    final item = _queue.first;
    if (!_enabled && !item.isPreview) return;
    _queue.removeFirst();
    _speaking = true;
    _speak(item);
  }

  Future<void> _speak(_SpeechItem item) async {
    final generation = _generation;
    _currentLabel.value = item.displayLabel;
    try {
      final voiceName = item.voiceName;
      if (voiceName != null) {
        if (await _trySetVoice(voiceName, item.voiceLocale ?? '')) {
          _customVoiceSet = true;
        }
      } else if (_customVoiceSet && _defaultVoice != null) {
        final fallback = _defaultVoice!;
        if (await _trySetVoice(fallback.name, fallback.locale)) {
          _customVoiceSet = false;
        }
      }
      final speed = item.speed;
      if (speed != null) await _trySetSpeechRate(platformSpeechRate(speed));
      if (generation != _generation || _disposed) return;
      if (!_enabled && !item.isPreview) return;
      await _tts.speak(item.text).timeout(_platformTimeout);
    } on TimeoutException {
      // A wedged engine would otherwise keep _speaking true forever.
      _onUtteranceDone();
    } catch (_) {
      _onUtteranceDone();
    }
  }

  /// A voice the platform rejects must never stall the queue.
  Future<bool> _trySetVoice(String name, String locale) async {
    try {
      await _tts
          .setVoice({'name': name, 'locale': locale})
          .timeout(_platformTimeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A rate the platform rejects must never stall the queue.
  Future<void> _trySetSpeechRate(double rate) async {
    try {
      await _tts.setSpeechRate(rate).timeout(_platformTimeout);
    } catch (_) {
      // A rejected rate falls back to the platform's current rate.
    }
  }

  void _onUtteranceDone() {
    if (_disposed || !_speaking) return;
    // shortcut: platform callbacks carry no utterance id, so a stale event
    // after stop() is indistinguishable from the current utterance's; upgrade
    // if real devices drop or reorder queued speech.
    _speaking = false;
    _speakNext();
  }
}
