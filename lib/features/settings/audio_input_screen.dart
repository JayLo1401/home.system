import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../../core/music_providers.dart' show musicSpectrumProvider;
import '../../core/theme.dart' show TvFocusHighlight;
import '../../data/services/audio_input_service.dart';
import '../../data/services/permissions_service.dart';
import '../../l10n/l10n.dart';
import '../setup/permissions_screen.dart' show permissionsServiceProvider;

final audioInputServiceProvider = Provider<AudioInputService>((ref) => AudioInputService());

/// Settings → System → Ton → "Audioeingang testen": whether a signal arrives
/// at an input (a USB sound card's line in, a microphone), as a level meter.
/// Only shows it: nothing is played back or stored. The input is only open
/// while this page is in front.
class AudioInputScreen extends ConsumerStatefulWidget {
  const AudioInputScreen({super.key});

  @override
  ConsumerState<AudioInputScreen> createState() => _AudioInputScreenState();
}

class _AudioInputScreenState extends ConsumerState<AudioInputScreen> with WidgetsBindingObserver {
  final _clock = Stopwatch()..start();
  final _meter = AudioLevelMeter();

  /// Counts the levels: only the meter is drawn again, not the page.
  final _levels = ValueNotifier<int>(0);

  StreamSubscription<AudioInputEvent>? _events;
  bool _resumed = true;
  bool _inFront = false;

  /// RECORD_AUDIO - null until it's known.
  bool? _permitted;
  bool _checking = false;
  bool _asked = false;

  /// Null until the device has told.
  List<AudioInput>? _inputs;

  /// Picked by the user (else the USB sound card is).
  int? _chosen;
  AudioInput? _input;
  AudioInputRunning? _running;
  AudioInputFailure? _failure;

  AudioInputService get _service => ref.read(audioInputServiceProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _resumed = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Another page over this one: the input isn't needed either.
    final inFront = ModalRoute.of(context)?.isCurrent ?? true;
    if (inFront == _inFront) return;
    _inFront = inFront;
    _update();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _update();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _events?.cancel();
    _levels.dispose();
    super.dispose();
  }

  /// Opens or releases the input as the page comes and goes.
  void _update() {
    if (!_resumed || !_inFront) {
      _release();
    } else if (_permitted == true) {
      _listen();
    } else {
      _checkPermission();
    }
  }

  /// Asks for the permission once by itself, then only with the button.
  Future<void> _checkPermission() async {
    if (_checking) return;
    _checking = true;
    try {
      final spectrum = ref.read(musicSpectrumProvider);
      var ok = await spectrum.hasPermission();
      if (!ok && !_asked && mounted) {
        _asked = true;
        ok = await spectrum.requestPermission();
      }
      if (!mounted) return;
      setState(() => _permitted = ok);
    } finally {
      _checking = false;
    }
    if (_permitted == true) _update();
  }

  /// The button: where Android no longer asks, its settings page opens.
  Future<void> _requestPermission() async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final result = await ref.read(permissionsServiceProvider).request(PermissionKind.recordAudio);
    if (!mounted) return;
    if (result == PermissionRequestResult.denied) messenger.showSnackBar(SnackBar(content: Text(l.permissionsDenied)));
    if (result == PermissionRequestResult.blocked) {
      messenger.showSnackBar(SnackBar(content: Text(l.permissionsBlocked), duration: const Duration(seconds: 8)));
    }
    await _checkPermission();
  }

  void _listen() {
    if (_events != null) return;
    _events = _service.events().listen(
          _onEvent,
          onError: (Object e) {
            debugPrint('audio input: $e');
            if (mounted) setState(() => _failure = AudioInputFailure.open);
          },
        );
  }

  void _release() {
    if (_events == null) return;
    _events?.cancel();
    _events = null;
    _input = null;
    _running = null;
    _failure = null;
    _meter.reset(_clock.elapsed);
  }

  void _onEvent(AudioInputEvent event) {
    if (!mounted) return;
    switch (event) {
      case AudioInputsChanged(:final inputs):
        final input = pickAudioInput(inputs, chosen: _chosen);
        setState(() => _inputs = inputs);
        if (input == null) {
          _service.stop();
          _open(null);
        } else if (input != _input || _failure != null) {
          _open(input);
        }
      case AudioInputRunning():
        setState(() {
          _running = event;
          _failure = null;
        });
      case AudioInputLevels():
        _meter.add(event, _clock.elapsed);
        _levels.value++;
      case AudioInputFailed(:final reason):
        setState(() {
          _failure = reason;
          _running = null;
          if (reason == AudioInputFailure.permission) _permitted = false;
        });
        _meter.reset(_clock.elapsed);
    }
  }

  void _open(AudioInput? input) {
    setState(() {
      _input = input;
      _running = null;
      _failure = null;
    });
    _meter.reset(_clock.elapsed);
    if (input != null) _service.start(input.id);
  }

  /// Looks for the inputs once more and opens the one in use anew.
  void _retry() {
    _release();
    setState(() => _inputs = null);
    _update();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    const help = TextStyle(color: Colors.white60, fontSize: 14);
    final inputs = _inputs;
    return Scaffold(
      appBar: AppBar(title: Text(l.settingsAudioInput)),
      body: FocusTraversalGroup(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(l.settingsAudioInputIntro, style: help),
            const SizedBox(height: 16),
            if (_permitted == false) ...[
              _Message(l.settingsAudioInputNoPermission),
              const SizedBox(height: 12),
              _button(Icons.mic_none, l.settingsAudioInputAllow, _requestPermission),
            ] else if (inputs != null && inputs.isEmpty) ...[
              _Message(l.settingsAudioInputNone),
              const SizedBox(height: 12),
              _button(Icons.refresh, l.settingsAudioInputRetry, _retry),
            ] else if (inputs == null && _failure == null)
              const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
            else ...[
              ValueListenableBuilder(
                valueListenable: _levels,
                builder: (context, _, _) => _MeterView(meter: _meter, running: _running, failure: _failure),
              ),
              if (_failure != null) ...[
                const SizedBox(height: 12),
                _button(Icons.refresh, l.settingsAudioInputRetry, _retry),
              ],
              const SizedBox(height: 16),
              ..._details(l),
              const Divider(height: 32),
              Text(l.settingsAudioInputChoose, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              for (final i in inputs ?? const <AudioInput>[])
                _InputTile(
                  key: ValueKey(i.id),
                  input: i,
                  selected: i == _input,
                  onTap: () {
                    _chosen = i.id;
                    _open(i);
                  },
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _button(IconData icon, String label, VoidCallback onPressed) => Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(autofocus: true, onPressed: onPressed, icon: Icon(icon), label: Text(label)),
      );

  /// What is being captured, and what isn't as it should be.
  List<Widget> _details(AppLocalizations l) {
    final running = _running;
    final wanted = _input;
    final active = running?.input ?? wanted;
    if (active == null) return const [];
    final moved = running?.input != null && wanted != null && running!.input!.id != wanted.id;
    String format(int rate, int channels) => l.settingsAudioInputFormatValue(
          NumberFormat('0.#', l.localeName).format(rate / 1000),
          switch (channels) {
            1 => l.settingsAudioInputChannelsMono,
            2 => l.settingsAudioInputChannelsStereo,
            _ => l.settingsAudioInputChannels(channels),
          },
        );
    final deviceRate = running?.deviceSampleRate;
    final deviceChannels = running?.deviceChannels;
    return [
      _Detail(l.settingsAudioInputActive, '${audioInputLabel(l, active)} (${audioInputTypeLabel(l, active.type)})'),
      if (running != null) ...[
        _Detail(l.settingsAudioInputFormat, '${format(running.sampleRate, running.channels)} · 16 Bit'),
        if (deviceRate != null &&
            deviceChannels != null &&
            deviceRate > 0 &&
            deviceChannels > 0 &&
            (deviceRate != running.sampleRate || deviceChannels != running.channels))
          _Detail(l.settingsAudioInputDeviceFormat, format(deviceRate, deviceChannels)),
        _Detail(l.settingsAudioInputSource, running.unprocessed ? 'UNPROCESSED' : 'VOICE_RECOGNITION'),
        if (running.channels == 1) _Message(l.settingsAudioInputOnlyMono),
      ],
      if (moved) _Message(l.settingsAudioInputOther(audioInputLabel(l, wanted))),
      if (!(_inputs ?? const []).any((i) => i.isUsb)) _Message(l.settingsAudioInputNoUsb),
    ];
  }
}

/// The device's own name - its kind when it has none.
String audioInputLabel(AppLocalizations l, AudioInput input) =>
    input.name.isEmpty ? audioInputTypeLabel(l, input.type) : input.name;

/// AudioDeviceInfo.TYPE_... in words.
String audioInputTypeLabel(AppLocalizations l, int type) => switch (type) {
      11 || 12 => l.settingsAudioInputTypeUsb,
      22 => l.settingsAudioInputTypeUsbHeadset,
      15 => l.settingsAudioInputTypeMic,
      3 => l.settingsAudioInputTypeHeadset,
      5 || 6 || 19 => 'Line-In',
      7 || 26 => 'Bluetooth',
      9 || 10 || 29 => 'HDMI',
      16 || 17 => 'Tuner',
      _ => l.settingsAudioInputTypeOther(type),
    };

/// One input to choose - with the settings' own focus frame, like
/// everything there.
class _InputTile extends StatefulWidget {
  const _InputTile({super.key, required this.input, required this.selected, required this.onTap});

  final AudioInput input;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_InputTile> createState() => _InputTileState();
}

class _InputTileState extends State<_InputTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return TvFocusHighlight(
      focused: _focused,
      child: InkWell(
        autofocus: widget.selected,
        borderRadius: BorderRadius.circular(10),
        focusColor: Colors.transparent,
        hoverColor: Colors.white.withValues(alpha: 0.04),
        onFocusChange: (v) => setState(() => _focused = v),
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                widget.selected ? Icons.radio_button_checked : Icons.radio_button_off,
                color: widget.selected ? Theme.of(context).colorScheme.primary : Colors.white54,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(audioInputLabel(l, widget.input), style: const TextStyle(fontSize: 16)),
                    Text(
                      audioInputTypeLabel(l, widget.input.type),
                      style: const TextStyle(fontSize: 14, color: Colors.white60),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 170, child: Text(label, style: const TextStyle(fontSize: 16, color: Colors.white60))),
            Expanded(child: Text(value, style: const TextStyle(fontSize: 16))),
          ],
        ),
      );
}

/// Something isn't as it should be.
class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.error_outline, color: Colors.amber),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 16))),
          ],
        ),
      );
}

const _green = Color(0xFF4CAF50);
const _yellow = Color(0xFFFFC107);
const _red = Color(0xFFF44336);

/// The state in one line, and a bar per channel.
class _MeterView extends StatelessWidget {
  const _MeterView({required this.meter, required this.running, required this.failure});

  final AudioLevelMeter meter;
  final AudioInputRunning? running;
  final AudioInputFailure? failure;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final (icon, color, text) = switch (failure) {
      AudioInputFailure.noData => (Icons.error_outline, _yellow, l.settingsAudioInputNoData),
      AudioInputFailure.broken => (Icons.error_outline, _yellow, l.settingsAudioInputBroken),
      AudioInputFailure.open || AudioInputFailure.permission => (
          Icons.error_outline,
          _yellow,
          l.settingsAudioInputOpenFailed,
        ),
      null when running?.silenced ?? false => (Icons.mic_off, _yellow, l.settingsAudioInputSilenced),
      null when !meter.hasLevels => (Icons.hourglass_empty, Colors.white60, l.settingsAudioInputOpening),
      null when meter.noSignal => (Icons.volume_off, _yellow, l.settingsAudioInputNoSignal),
      null when meter.signal => (Icons.check_circle, _green, l.settingsAudioInputSignal),
      null => (Icons.hourglass_empty, Colors.white60, l.settingsAudioInputWaiting),
    };
    final channels = meter.hasLevels ? meter.rms.length : (running?.channels ?? 2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, color: color, size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: color)),
            ),
            if (meter.clipped)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(color: _red, borderRadius: BorderRadius.circular(8)),
                child: Text(
                  l.settingsAudioInputClipped,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        for (var c = 0; c < channels; c++)
          _bar(
            context,
            channels == 1 ? l.settingsAudioInputMono : (c == 0 ? l.settingsAudioInputLeft : l.settingsAudioInputRight),
            meter.hasLevels ? meter.rms[c] : null,
            meter.hasLevels ? meter.peaks[c] : null,
          ),
        const Row(
          children: [
            SizedBox(width: _labelWidth),
            Expanded(child: _Scale()),
            SizedBox(width: _valueWidth),
          ],
        ),
      ],
    );
  }

  static const _labelWidth = 70.0;
  static const _valueWidth = 190.0;

  Widget _bar(BuildContext context, String label, double? rms, double? peak) {
    final l = context.l10n;
    final number = NumberFormat('0.0', l.localeName);
    String db(double? v) => v == null
        ? '–'
        : (v < AudioLevelMeter.floor ? '< ${AudioLevelMeter.floor.round()}' : number.format(v));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(width: _labelWidth, child: Text(label, style: const TextStyle(fontSize: 16))),
          Expanded(
            child: RepaintBoundary(
              child: CustomPaint(
                size: const Size.fromHeight(28),
                painter: _BarPainter(rms: rms ?? AudioLevelMeter.floor, peak: peak ?? AudioLevelMeter.floor),
              ),
            ),
          ),
          SizedBox(
            width: _valueWidth,
            child: Text(
              l.settingsAudioInputValue(db(rms), db(peak)),
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 14, color: Colors.white70),
            ),
          ),
        ],
      ),
    );
  }
}

/// The RMS as a bar (green, yellow from -12, red from -3 dBFS), the held
/// peak as a line.
class _BarPainter extends CustomPainter {
  const _BarPainter({required this.rms, required this.peak});

  final double rms;
  final double peak;

  static Color _color(double db) =>
      db >= AudioLevelMeter.redFrom ? _red : (db >= AudioLevelMeter.yellowFrom ? _yellow : _green);

  @override
  void paint(Canvas canvas, Size size) {
    final frame = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(5));
    canvas.save();
    canvas.clipRRect(frame);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white10);
    double x(double db) => AudioLevelMeter.position(db) * size.width;
    final end = x(rms);
    for (final (from, to) in const [
      (AudioLevelMeter.floor, AudioLevelMeter.yellowFrom),
      (AudioLevelMeter.yellowFrom, AudioLevelMeter.redFrom),
      (AudioLevelMeter.redFrom, 0.0),
    ]) {
      if (end <= x(from)) break;
      canvas.drawRect(Rect.fromLTRB(x(from), 0, end < x(to) ? end : x(to), size.height), Paint()..color = _color(from));
    }
    for (final db in _Scale.marks) {
      canvas.drawRect(Rect.fromLTWH(x(db), 0, 1, size.height), Paint()..color = Colors.black38);
    }
    if (peak > AudioLevelMeter.floor) {
      final at = x(peak).clamp(0.0, size.width - 4);
      canvas.drawRect(Rect.fromLTWH(at, 0, 4, size.height), Paint()..color = _color(peak));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BarPainter old) => old.rms != rms || old.peak != peak;
}

/// The figures under the bars.
class _Scale extends StatelessWidget {
  const _Scale();

  static const marks = [-48.0, -36.0, -24.0, -12.0, -3.0];

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 18,
        child: Stack(
          children: [
            for (final db in const [AudioLevelMeter.floor, ...marks, 0.0])
              Align(
                alignment: Alignment(AudioLevelMeter.position(db) * 2 - 1, 0),
                child: Text('${db.round()}', style: const TextStyle(fontSize: 12, color: Colors.white54)),
              ),
          ],
        ),
      );
}
