import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_system/core/music_providers.dart';
import 'package:home_system/core/theme.dart';
import 'package:home_system/data/services/audio_input_service.dart';
import 'package:home_system/data/services/music_spectrum.dart';
import 'package:home_system/features/settings/audio_input_screen.dart';
import 'package:home_system/l10n/l10n.dart';

const _usb = AudioInput(id: 31, type: 11, name: 'USB-Audio - SB X-Fi Surround 5.1 Pro');
const _mic = AudioInput(id: 7, type: 15, name: 'MiTV-AFMU0');
const _stereo = AudioInputRunning(input: _usb, sampleRate: 48000, channels: 2);

AudioInputLevels _level(double rms, [double? peak]) =>
    AudioInputLevels(rms: [rms, rms], peak: [peak ?? rms, peak ?? rms]);

class _FakeService extends AudioInputService {
  final started = <int>[];
  int listening = 0;
  late StreamController<AudioInputEvent> controller;

  @override
  Stream<AudioInputEvent> events() {
    controller = StreamController(sync: true, onListen: () => listening++, onCancel: () => listening--);
    return controller.stream;
  }

  @override
  Future<void> start(int id) async => started.add(id);

  @override
  Future<void> stop() async => started.add(-1);
}

class _FakePermission extends MusicSpectrum {
  _FakePermission(this.granted, {this.grants = false});

  bool granted;
  final bool grants;
  int asked = 0;

  @override
  Future<bool> hasPermission() async => granted;

  @override
  Future<bool> requestPermission() async {
    asked++;
    return granted = grants;
  }
}

Future<void> _pump(WidgetTester tester, _FakeService service, _FakePermission permission) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [
      audioInputServiceProvider.overrideWithValue(service),
      musicSpectrumProvider.overrideWithValue(permission),
    ],
    child: MaterialApp(
      locale: const Locale('de'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const AudioInputScreen(),
    ),
  ));
  await tester.pump();
  await tester.pump();
}

void main() {
  group('the input', () {
    test('USB first, a chosen one as long as it is there', () {
      expect(pickAudioInput(const []), isNull);
      expect(pickAudioInput(const [_mic]), _mic);
      expect(pickAudioInput(const [_mic, _usb]), _usb);
      expect(pickAudioInput(const [_mic, _usb], chosen: _mic.id), _mic);
      expect(pickAudioInput(const [_usb], chosen: _mic.id), _usb);
    });

    test('messages of the native side', () {
      final list = AudioInputService.parse({
        'event': 'inputs',
        'inputs': [
          {'id': 31, 'type': 11, 'name': 'USB-Audio - SB X-Fi Surround 5.1 Pro'},
          {'type': 11},
        ],
      });
      expect((list! as AudioInputsChanged).inputs, [_usb]);
      final running = AudioInputService.parse({
        'event': 'running',
        'input': null,
        'sampleRate': 48000,
        'channels': 1,
        'unprocessed': true,
        'deviceSampleRate': null,
        'deviceChannels': null,
        'silenced': false,
      })! as AudioInputRunning;
      expect((running.input, running.channels, running.unprocessed), (null, 1, true));
      expect(AudioInputService.parse({'event': 'failed', 'reason': 'noData'}),
          isA<AudioInputFailed>().having((f) => f.reason, 'reason', AudioInputFailure.noData));
      expect(AudioInputService.parse({'event': 'levels', 'rms': <double>[], 'peak': <double>[]}), isNull);
      expect(AudioInputService.parse({'event': 'new'}), isNull);
      expect(AudioInputService.parse(null), isNull);
    });
  });

  group('the meter', () {
    Duration ms(int v) => Duration(milliseconds: v);

    test('holds a peak for 1.5 s, a higher one takes over at once', () {
      final m = AudioLevelMeter()..reset(Duration.zero);
      m.add(_level(-20, -6), ms(0));
      m.add(_level(-20, -18), ms(1450));
      expect(m.peaks, [-6, -6]);
      m.add(_level(-20, -18), ms(1500));
      expect(m.peaks, [-18, -18]);
      m.add(_level(-20, -4), ms(1550));
      expect(m.peaks, [-4, -4]);
    });

    test('overdriven from -0.5 dBFS', () {
      final m = AudioLevelMeter()..reset(Duration.zero);
      m.add(_level(-10, -0.6), ms(0));
      expect(m.clipped, isFalse);
      m.add(_level(-10, -0.5), ms(50));
      expect(m.clipped, isTrue);
      m.add(_level(-10, -9), ms(1600));
      expect(m.clipped, isFalse);
    });

    test('no signal only after 3 s below -55 dBFS, one channel is enough for one', () {
      final m = AudioLevelMeter()..reset(Duration.zero);
      // Opening took a while: that doesn't count.
      m.add(_level(-80), ms(5000));
      expect((m.signal, m.noSignal), (false, false));
      m.add(_level(-80), ms(7950));
      expect(m.noSignal, isFalse);
      m.add(_level(-80), ms(8000));
      expect(m.noSignal, isTrue);
      m.add(const AudioInputLevels(rms: [-90, -40], peak: [-90, -30]), ms(8050));
      expect((m.signal, m.noSignal), (true, false));
      m.add(_level(-56), ms(11000));
      expect((m.signal, m.noSignal), (true, false));
      m.add(_level(-56), ms(11050));
      expect((m.signal, m.noSignal), (false, true));
    });

    test('scale from -60 to 0', () {
      expect(AudioLevelMeter.position(-120), 0);
      expect(AudioLevelMeter.position(-30), 0.5);
      expect(AudioLevelMeter.position(0), 1);
    });
  });

  testWidgets('opens the USB card, shows its format and the signal', (tester) async {
    final service = _FakeService();
    await _pump(tester, service, _FakePermission(true));
    service.controller.add(const AudioInputsChanged([_mic, _usb]));
    await tester.pump();
    expect(service.started, [_usb.id]);
    expect(find.text('Eingang wird geöffnet …'), findsOneWidget);
    // The same list again (an output came): nothing starts anew.
    service.controller.add(const AudioInputsChanged([_mic, _usb]));
    expect(service.started, [_usb.id]);

    service.controller.add(_stereo);
    service.controller.add(_level(-20, -0.2));
    await tester.pump();
    expect(find.text('Signal kommt an'), findsOneWidget);
    expect(find.text('ÜBERSTEUERT'), findsOneWidget);
    expect(find.text('48 kHz · 2 Kanäle (Stereo) · 16 Bit'), findsOneWidget);
    expect(find.text('-20,0 · Spitze -0,2'), findsNWidgets(2));
    expect(find.text('Links'), findsOneWidget);
    expect(find.text('Rechts'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mono, another input than wanted and silence are said', (tester) async {
    final service = _FakeService();
    await _pump(tester, service, _FakePermission(true));
    service.controller.add(const AudioInputsChanged([_usb, _mic]));
    service.controller.add(const AudioInputRunning(input: _mic, sampleRate: 48000, channels: 1, silenced: true));
    service.controller.add(const AudioInputLevels(rms: [-120], peak: [-120]));
    await tester.pump();
    expect(find.text('Mono'), findsOneWidget);
    expect(find.text('Links'), findsNothing);
    expect(find.textContaining('gemessen wird in Mono'), findsOneWidget);
    expect(find.textContaining('nicht den gewählten Eingang (USB-Audio - SB X-Fi'), findsOneWidget);
    expect(find.textContaining('Android liefert nur Stille'), findsOneWidget);
  });

  testWidgets('with the remote: the focus is on the input in use, OK on another one switches', (tester) async {
    final service = _FakeService();
    await _pump(tester, service, _FakePermission(true));
    service.controller.add(const AudioInputsChanged([_usb, _mic]));
    await tester.pumpAndSettle();
    // The frame that is drawn, not only the focus itself.
    bool focused(AudioInput i) => tester
        .widget<TvFocusHighlight>(find.descendant(of: find.byKey(ValueKey(i.id)), matching: find.byType(TvFocusHighlight)))
        .focused;
    expect(focused(_usb), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(focused(_mic), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(service.started, [_usb.id, _mic.id]);
    // Still the chosen one when something else changes; gone: the USB card.
    service.controller.add(const AudioInputsChanged([_usb, _mic]));
    expect(service.started, [_usb.id, _mic.id]);
    service.controller.add(const AudioInputsChanged([_usb]));
    expect(service.started, [_usb.id, _mic.id, _usb.id]);
  });

  testWidgets('unplugged: says so and has a focused button, plugged in again it goes on', (tester) async {
    final service = _FakeService();
    await _pump(tester, service, _FakePermission(true));
    service.controller.add(const AudioInputsChanged([_usb]));
    service.controller.add(const AudioInputFailed(AudioInputFailure.broken));
    await tester.pumpAndSettle();
    expect(find.text('Die Verbindung zum Eingang ist abgebrochen.'), findsOneWidget);
    service.controller.add(const AudioInputsChanged([]));
    await tester.pumpAndSettle();
    expect(find.textContaining('Kein Audioeingang gefunden'), findsOneWidget);
    expect(Focus.of(tester.element(find.text('Erneut versuchen'))).hasPrimaryFocus, isTrue);
    const again = AudioInput(id: 44, type: 11, name: 'USB-Audio');
    service.controller.add(const AudioInputsChanged([again]));
    await tester.pumpAndSettle();
    expect(service.started, [_usb.id, -1, again.id]);
  });

  testWidgets('releases the input in the background, under another page and when left', (tester) async {
    final service = _FakeService();
    await _pump(tester, service, _FakePermission(true));
    service.controller.add(const AudioInputsChanged([_usb]));
    await tester.pump();
    expect(service.listening, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(service.listening, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(service.listening, 1);
    service.controller.add(const AudioInputsChanged([_usb]));
    expect(service.started, [_usb.id, _usb.id]);

    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())));
    await tester.pumpAndSettle();
    expect(service.listening, 0);
    nav.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(service.listening, 1);

    await tester.pumpWidget(const SizedBox());
    expect(service.listening, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('asks for the permission once, then only shows what is missing', (tester) async {
    final service = _FakeService();
    final permission = _FakePermission(false);
    await _pump(tester, service, permission);
    expect(permission.asked, 1);
    expect(find.textContaining('Die Berechtigung „Audio aufnehmen“ fehlt'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('Berechtigung erteilen'))).hasPrimaryFocus, isTrue);
    // Back from Android's dialog or settings: looked at again, not asked again.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(permission.asked, 1);
    expect(service.listening, 0);
    permission.granted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(service.listening, 1);
    // The button is gone, its focus is on the input now.
    service.controller.add(const AudioInputsChanged([_mic, _usb]));
    await tester.pumpAndSettle();
    expect(tester.widgetList<TvFocusHighlight>(find.byType(TvFocusHighlight)).map((w) => w.focused), [false, true]);
  });

  testWidgets('allowed in the dialog: goes on by itself', (tester) async {
    final service = _FakeService();
    await _pump(tester, service, _FakePermission(false, grants: true));
    expect(service.listening, 1);
  });
}
