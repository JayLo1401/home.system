import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// An audio input of the device: a USB sound card's line in, a microphone ...
@immutable
class AudioInput {
  const AudioInput({required this.id, required this.type, required this.name});

  /// Android's id - a new one each time the device is plugged in.
  final int id;

  /// AudioDeviceInfo.TYPE_...
  final int type;
  final String name;

  /// TYPE_USB_DEVICE, TYPE_USB_ACCESSORY, TYPE_USB_HEADSET.
  bool get isUsb => type == 11 || type == 12 || type == 22;

  @override
  bool operator ==(Object other) => other is AudioInput && other.id == id && other.type == type && other.name == name;

  @override
  int get hashCode => Object.hash(id, type, name);
}

/// The input to listen at: [chosen] as long as it's there, else the USB
/// sound card, else the first one - null without any.
AudioInput? pickAudioInput(List<AudioInput> inputs, {int? chosen}) =>
    inputs.where((i) => i.id == chosen).firstOrNull ?? inputs.where((i) => i.isUsb).firstOrNull ?? inputs.firstOrNull;

/// What AudioInputPlugin.kt reports.
sealed class AudioInputEvent {
  const AudioInputEvent();
}

/// The inputs there are now - again after one was plugged in or out.
class AudioInputsChanged extends AudioInputEvent {
  const AudioInputsChanged(this.inputs);

  final List<AudioInput> inputs;
}

/// What is really being captured - not necessarily what was asked for.
class AudioInputRunning extends AudioInputEvent {
  const AudioInputRunning({
    required this.input,
    required this.sampleRate,
    required this.channels,
    this.unprocessed = false,
    this.deviceSampleRate,
    this.deviceChannels,
    this.silenced = false,
  });

  /// The input Android took - null when it doesn't say.
  final AudioInput? input;
  final int sampleRate;
  final int channels;

  /// The source UNPROCESSED, else VOICE_RECOGNITION.
  final bool unprocessed;

  /// The hardware's own format, which Android converts (null: unknown).
  final int? deviceSampleRate;
  final int? deviceChannels;

  /// Android gives silence instead of the input (microphone access is off).
  final bool silenced;
}

/// RMS and peak in dBFS of the last 50 ms, one value per channel.
class AudioInputLevels extends AudioInputEvent {
  const AudioInputLevels({required this.rms, required this.peak});

  final List<double> rms;
  final List<double> peak;
}

enum AudioInputFailure {
  /// RECORD_AUDIO is missing.
  permission,

  /// The input can't be opened in any format.
  open,

  /// It is open but delivers nothing (any more).
  noData,

  /// It broke off, e.g. unplugged.
  broken,
}

class AudioInputFailed extends AudioInputEvent {
  const AudioInputFailed(this.reason);

  final AudioInputFailure reason;
}

/// "Audioeingang testen": measures an input's level (AudioInputPlugin.kt).
/// The sound itself never gets here - it's neither played nor stored.
class AudioInputService {
  static const _channel = MethodChannel('home_system/audio_input');
  static const _events = EventChannel('home_system/audio_input/events');

  static bool get supported => !kIsWeb && Platform.isAndroid;

  /// The inputs, then - after [start] - what's captured and its levels. No
  /// longer listened to, the input is released.
  Stream<AudioInputEvent> events() =>
      _events.receiveBroadcastStream().map(parse).where((e) => e != null).cast<AudioInputEvent>();

  /// Captures from the input [id] (instead of the one before).
  Future<void> start(int id) => _invoke('start', {'id': id});

  Future<void> stop() => _invoke('stop');

  Future<void> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } catch (e) {
      debugPrint('audio input: $method failed: $e');
    }
  }

  /// One of the plugin's messages - null for one that isn't known.
  @visibleForTesting
  static AudioInputEvent? parse(Object? raw) {
    if (raw is! Map) return null;
    AudioInput? input(Object? m) => m is Map && m['id'] is int
        ? AudioInput(id: m['id'] as int, type: m['type'] as int? ?? 0, name: '${m['name'] ?? ''}'.trim())
        : null;
    List<double> levels(Object? v) => [if (v is List) for (final x in v) (x as num).toDouble()];
    switch (raw['event']) {
      case 'inputs':
        return AudioInputsChanged([for (final m in raw['inputs'] as List? ?? const []) ?input(m)]);
      case 'running':
        return AudioInputRunning(
          input: input(raw['input']),
          sampleRate: raw['sampleRate'] as int? ?? 0,
          channels: raw['channels'] as int? ?? 1,
          unprocessed: raw['unprocessed'] == true,
          deviceSampleRate: raw['deviceSampleRate'] as int?,
          deviceChannels: raw['deviceChannels'] as int?,
          silenced: raw['silenced'] == true,
        );
      case 'levels':
        final rms = levels(raw['rms']);
        final peak = levels(raw['peak']);
        return rms.isEmpty || rms.length != peak.length ? null : AudioInputLevels(rms: rms, peak: peak);
      case 'failed':
        return AudioInputFailed(
          AudioInputFailure.values.where((f) => f.name == raw['reason']).firstOrNull ?? AudioInputFailure.open,
        );
    }
    return null;
  }
}

/// The level display's memory: the peaks held for a moment, and since when
/// there's been no signal. Times are any steadily running clock's.
class AudioLevelMeter {
  /// The scale's lower end (0 is its upper one).
  static const floor = -60.0;

  /// Green below, yellow from here, red from [redFrom].
  static const yellowFrom = -12.0;
  static const redFrom = -3.0;

  /// A peak from here on counts as overdriven.
  static const clipFrom = -0.5;

  /// Below that for [silentAfter]: no signal.
  static const silentBelow = -55.0;
  static const silentAfter = Duration(seconds: 3);
  static const peakHold = Duration(milliseconds: 1500);

  List<double> _rms = const [];
  List<double> _peaks = const [];
  List<Duration> _peakAt = const [];
  Duration _startedAt = Duration.zero;
  Duration _now = Duration.zero;
  Duration? _signalAt;

  /// Per channel, in dBFS: the bar and the held peak.
  List<double> get rms => _rms;
  List<double> get peaks => _peaks;

  bool get hasLevels => _rms.isNotEmpty;

  /// A new input is being opened.
  void reset(Duration now) {
    _rms = const [];
    _peaks = const [];
    _peakAt = const [];
    _startedAt = _now = now;
    _signalAt = null;
  }

  void add(AudioInputLevels levels, Duration now) {
    final fresh = _peaks.length != levels.peak.length;
    // The three seconds count from the first levels on, not while opening.
    if (!hasLevels) _startedAt = now;
    _now = now;
    _rms = levels.rms;
    final peaks = <double>[];
    final at = <Duration>[];
    for (var c = 0; c < levels.peak.length; c++) {
      final hold = !fresh && levels.peak[c] < _peaks[c] && now - _peakAt[c] < peakHold;
      peaks.add(hold ? _peaks[c] : levels.peak[c]);
      at.add(hold ? _peakAt[c] : now);
    }
    _peaks = peaks;
    _peakAt = at;
    if (_rms.any((v) => v >= silentBelow)) _signalAt = now;
  }

  /// There is one, or was within the last [silentAfter].
  bool get signal => _signalAt != null && _now - _signalAt! < silentAfter;

  /// Too quiet for [silentAfter] - before that it's still open.
  bool get noSignal => hasLevels && !signal && _now - (_signalAt ?? _startedAt) >= silentAfter;

  /// Overdriven just now (as long as the peak is held).
  bool get clipped => _peaks.any((v) => v >= clipFrom);

  /// [db] on the scale: 0 (= [floor]) to 1 (= 0 dBFS).
  static double position(double db) => ((db - floor) / -floor).clamp(0.0, 1.0);
}
