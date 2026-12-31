import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/repositories/settings_repository.dart';
import '../data/services/display_service.dart';
import 'foreground_part.dart' show foregroundPartObserver;
import 'providers.dart';
import 'system_providers.dart';

final displayServiceProvider = Provider<DisplayService>((ref) => DisplayService());

/// "Gleichbleibende Lautstärke": passed on to the native side when it's read
/// (the app's start, also after a restored backup) and when it changes.
class SteadyVolumeNotifier extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(settingsRepositoryProvider).getSteadyVolume().then((v) {
      if (!ref.mounted) return;
      state = v;
      unawaited(ref.read(displayServiceProvider).setSteadyVolume(v));
    });
    return false;
  }

  Future<void> set(bool value) async {
    state = value;
    await ref.read(settingsRepositoryProvider).setSteadyVolume(value);
    await ref.read(displayServiceProvider).setSteadyVolume(value);
  }
}

final steadyVolumeProvider = NotifierProvider<SteadyVolumeNotifier, bool>(SteadyVolumeNotifier.new);

/// "Startlautstärke": passed on to the native side like [steadyVolumeProvider],
/// which sets it at the next start - changing it here doesn't change the volume.
class StartVolumeNotifier extends Notifier<StartVolume> {
  @override
  StartVolume build() {
    ref.watch(settingsRepositoryProvider).getStartVolume().then((v) {
      if (!ref.mounted) return;
      state = v;
      unawaited(ref.read(displayServiceProvider).setStartVolume(on: v.on, percent: v.percent));
    });
    return SettingsRepository.defaultStartVolume;
  }

  Future<void> set({bool? on, int? percent}) async {
    final next = (on: on ?? state.on, percent: (percent ?? state.percent).clamp(0, 100));
    state = next;
    await ref.read(settingsRepositoryProvider).setStartVolume(next);
    await ref.read(displayServiceProvider).setStartVolume(on: next.on, percent: next.percent);
  }
}

final startVolumeProvider = NotifierProvider<StartVolumeNotifier, StartVolume>(StartVolumeNotifier.new);

/// The display stays on while a part (Radio, TV, Filme ...) is in front -
/// only on Home the device's screensaver and standby may come.
final keepAwakeInPartsProvider = Provider<void>((ref) {
  final display = ref.read(displayServiceProvider);
  void changed() => display.setPartOpen(foregroundPartObserver.part.value != null);
  foregroundPartObserver.part.addListener(changed);
  changed();
  ref.onDispose(() => foregroundPartObserver.part.removeListener(changed));
});

/// The Haussteuerung's dashboard address ('' = not set up).
class DashboardUrlNotifier extends Notifier<String> {
  @override
  String build() {
    ref.read(settingsRepositoryProvider).getDashboardUrl().then((v) => state = v);
    return '';
  }

  Future<void> set(String url) async {
    state = url.trim();
    await ref.read(settingsRepositoryProvider).setDashboardUrl(url);
  }
}

final dashboardUrlProvider = NotifierProvider<DashboardUrlNotifier, String>(DashboardUrlNotifier.new);

/// Display on/off by motion (camera), see [DashboardDisplaySettings].
class DashboardDisplayNotifier extends Notifier<DashboardDisplaySettings> {
  @override
  DashboardDisplaySettings build() {
    ref.read(settingsRepositoryProvider).getDashboardDisplay().then((v) => state = v);
    return const DashboardDisplaySettings();
  }

  Future<void> set(DashboardDisplaySettings value) async {
    state = value;
    await ref.read(settingsRepositoryProvider).setDashboardDisplay(value);
  }
}

final dashboardDisplayProvider =
    NotifierProvider<DashboardDisplayNotifier, DashboardDisplaySettings>(DashboardDisplayNotifier.new);

/// The playback popup over the Haussteuerung (Settings → Haussteuerung).
class DashboardPopupNotifier extends Notifier<DashboardPopupSettings> {
  @override
  DashboardPopupSettings build() {
    ref.read(settingsRepositoryProvider).getDashboardPopup().then((v) => state = v);
    return const DashboardPopupSettings();
  }

  Future<void> set(DashboardPopupSettings value) async {
    state = value;
    await ref.read(settingsRepositoryProvider).setDashboardPopup(value);
  }
}

final dashboardPopupProvider =
    NotifierProvider<DashboardPopupNotifier, DashboardPopupSettings>(DashboardPopupNotifier.new);

/// The display's brightness (Settings → Haussteuerung).
class DisplayBrightnessNotifier extends Notifier<DisplayBrightness> {
  @override
  DisplayBrightness build() {
    ref.read(settingsRepositoryProvider).getDisplayBrightness().then((v) => state = v);
    return const DisplayBrightness();
  }

  Future<void> set(DisplayBrightness value) async {
    state = value;
    await ref.read(settingsRepositoryProvider).setDisplayBrightness(value);
  }
}

final displayBrightnessProvider =
    NotifierProvider<DisplayBrightnessNotifier, DisplayBrightness>(DisplayBrightnessNotifier.new);

/// Hands the brightness setting to Android (app.dart watches it).
final brightnessControllerProvider = Provider<void>((ref) {
  if (!DisplayService.supported) return;
  final b = ref.watch(displayBrightnessProvider);
  ref.read(displayServiceProvider).setBrightness(
        mode: b.mode.name,
        level: b.level,
        min: b.min,
        max: b.max,
        luxForMax: b.luxForMax,
      );
});

/// Runs display-by-motion while the Haussteuerung is on and motion is
/// switched on - started with the app (app.dart), while it's in front, as
/// Android wants for a camera service.
final motionControllerProvider = Provider<void>((ref) {
  if (!DisplayService.supported) return;
  final on = ref.watch(systemPartsProvider.select((p) => p.dashboard));
  final display = ref.watch(dashboardDisplayProvider);
  final device = ref.watch(deviceNameProvider);
  final service = ref.read(displayServiceProvider);
  if (on && display.motion) {
    service
        .startMotion(
          sensitivity: display.sensitivity,
          timeoutMinutes: display.timeoutMinutes,
          webhookUrl: display.webhookUrl,
          deviceName: device,
          dimOnly: display.dimOnly,
        )
        .then((ok) => ok ? null : debugPrint('motion: not started (camera permission?)'))
        .catchError((Object e) => debugPrint('motion: $e'));
  } else {
    service.stopMotion();
  }
});
