import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/launcher_tile.dart';
import 'desktop/windows_apps.dart';

/// An app installed on the device, as the launcher lists it.
class InstalledApp {
  const InstalledApp({required this.package, required this.label, required this.tv});

  final String package;
  final String label;

  /// Has a TV launcher entry (Android TV / Fire TV app), not only a phone one.
  final bool tv;
}

/// One of the TV set's inputs (HDMI 1, AV ...), see LauncherPlugin.tvInputs.
class TvInput {
  const TvInput({required this.id, required this.label, required this.kind, required this.connected});

  /// Android's TvInputInfo id, e.g. com.tcl.tvinput/.TvPassThroughService/HW17.
  final String id;

  /// The TV's name for it (its own custom name if the user set one there).
  final String label;

  /// 'hdmi', 'composite', 'component', 'scart', 'vga', 'svideo', 'dvi',
  /// 'displayport' or 'other'.
  final String kind;

  /// A device is plugged in (and on, or in standby).
  final bool connected;
}

/// An app's picture for its tile: the 16:9 TV banner, or its icon.
class AppImage {
  const AppImage(this.bytes, {required this.banner});

  final Uint8List bytes;
  final bool banner;
}

/// State of the Home key redirect (see HomeButtonService.kt).
class HomeButtonStatus {
  const HomeButtonStatus({
    required this.serviceEnabled,
    required this.canEnable,
    required this.redirect,
    this.serviceRunning = false,
  });

  /// Switched on in the device's accessibility settings.
  final bool serviceEnabled;

  /// Actually running: Android can leave it switched on but not run it
  /// (after the app's process died).
  final bool serviceRunning;

  /// WRITE_SECURE_SETTINGS was granted over adb - the app can switch the
  /// service on by itself.
  final bool canEnable;

  /// "Home-Taste öffnet Home System" - the service only acts while this is on.
  final bool redirect;
}

/// What the remote's Guide key does while another app is in front - caught
/// by HomeButtonService, which gives it to Home System while that is in
/// front (except with [device]).
enum GuideKeyMode {
  /// Home System opens with TV's programme guide.
  guide('epg'),

  /// Nothing happens (the TCL would open its own TV app's guide).
  blocked('block'),

  /// Not caught: the device does what it does with it - also over Home System.
  device('system');

  const GuideKeyMode(this.native);

  /// The name HomeButtonService keeps it under.
  final String native;
}

/// The device side of Home System's launcher on Android (LauncherPlugin.kt):
/// installed apps, starting them, icon packs and the Home key. The launcher
/// itself (Radio, TV) is there on every platform; elsewhere
/// [supported] is false and everything here answers "nothing" - except the
/// installed apps on Windows ([appsSupported], see WindowsApps).
class LauncherService {
  LauncherService() {
    if (supported) _channel.setMethodCallHandler(_onCall);
  }

  static const _channel = MethodChannel('home_system/launcher');

  /// The Home key, the device's settings, icon packs, App-Info - Android only.
  static bool get supported => !kIsWeb && Platform.isAndroid;

  static bool get _windows => !kIsWeb && Platform.isWindows;

  /// Installed apps as tiles (favourites, groups, "Alle Apps"): Android and
  /// Windows.
  static bool get appsSupported => supported || _windows;

  /// Whether an app tile's [package] belongs to this platform - tiles from a
  /// backup of the other one (an Android package on the PC, a Windows app on
  /// the TV box) are left out.
  static bool ownsApp(String package) => appIdBelongsHere(package, android: supported, windows: _windows);

  /// Whether [tile] can be shown here: Home System's own parts always, apps
  /// of this platform ([ownsApp]), the device's settings on Android.
  static bool keepsTile(LauncherTile tile) {
    if (tile.isBuiltIn) return true;
    if (tile.isApp) return ownsApp(tile.package ?? '');
    return supported;
  }

  WindowsApps? _windowsApps;
  WindowsApps get _win => _windowsApps ??= WindowsApps();

  /// Windows: reads the installed apps in the background, so the first tile
  /// started doesn't wait for the list.
  void warmUpApps() {
    if (_windows) _win.warmUp();
  }

  final _showRequests = StreamController<void>.broadcast();

  /// The Home key was pressed while the app runs.
  Stream<void> get showRequests => _showRequests.stream;

  final _guideRequests = StreamController<void>.broadcast();

  /// The Guide key in another app brought Home System to the front
  /// (HomeButtonService) - [takeGuideRequest] says whether it's still to do.
  Stream<void> get guideRequests => _guideRequests.stream;

  Future<dynamic> _onCall(MethodCall call) async {
    if (call.method == 'showLauncher') _showRequests.add(null);
    if (call.method == 'openGuide') _guideRequests.add(null);
  }

  Future<T?> _invoke<T>(String method, [Map<String, Object?>? args]) async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      debugPrint('launcher $method: $e');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Whether the app was started by the Home key (shown with the launcher
  /// then, whatever the start setting says). Answers true only once.
  Future<bool> takeLaunchRequest() async => await _invoke<bool>('takeLaunchRequest') ?? false;

  /// Whether the Guide key in another app asked for TV's programme guide
  /// (a cold start by it, or [guideRequests]). Answers true only once.
  Future<bool> takeGuideRequest() async => await _invoke<bool>('takeGuideRequest') ?? false;

  /// What the Guide key does in other apps (HomeButtonService).
  Future<GuideKeyMode> guideKeyMode() async {
    final name = await _invoke<String>('guideKeyMode');
    return GuideKeyMode.values.where((m) => m.native == name).firstOrNull ?? GuideKeyMode.guide;
  }

  Future<void> setGuideKeyMode(GuideKeyMode mode) => _invoke<void>('setGuideKeyMode', {'mode': mode.native});

  /// TV switched on or off (Einstellungen → Teile): without it other apps
  /// keep their Guide key.
  Future<void> setGuideKeyTv(bool enabled) => _invoke<void>('setGuideKeyTv', {'enabled': enabled});

  Future<List<InstalledApp>> listApps() async {
    if (_windows) return _win.list();
    final list = await _invoke<List<Object?>>('listApps') ?? const [];
    return [
      for (final e in list.whereType<Map<Object?, Object?>>())
        InstalledApp(
          package: e['package'] as String,
          label: e['label'] as String? ?? e['package'] as String,
          tv: e['tv'] == true,
        ),
    ];
  }

  Future<AppImage?> appImage(String package) async {
    if (_windows) return _win.icon(package);
    if (!ownsApp(package)) return null;
    final m = await _invoke<Map<Object?, Object?>>('appImage', {'package': package});
    final bytes = m?['bytes'];
    if (bytes is! Uint8List) return null;
    return AppImage(bytes, banner: m?['banner'] == true);
  }

  /// Installed icon packs (ADW/Nova format) - package and name.
  Future<List<({String package, String label})>> listIconPacks() async {
    final list = await _invoke<List<Object?>>('listIconPacks') ?? const [];
    return [
      for (final e in list.whereType<Map<Object?, Object?>>())
        (package: e['package'] as String, label: e['label'] as String? ?? e['package'] as String),
    ];
  }

  /// The icon [pack] has for [package], null if it has none.
  Future<AppImage?> iconPackImage(String pack, String package) async {
    final m = await _invoke<Map<Object?, Object?>>('iconPackImage', {'pack': pack, 'package': package});
    final bytes = m?['bytes'];
    if (bytes is! Uint8List) return null;
    return AppImage(bytes, banner: false);
  }

  Future<bool> launchApp(String package) async {
    if (_windows) return _win.launch(package);
    if (!ownsApp(package)) return false;
    return await _invoke<bool>('launchApp', {'package': package}) ?? false;
  }

  Future<bool> openSystemSettings() async => await _invoke<bool>('openSystemSettings') ?? false;

  /// The system's sound for a step with the D-Pad ([direction]: up, down,
  /// left, right) - Android only, and only with the device's "Systemtöne"
  /// on. Fire and forget.
  void playNavigationSound(String direction) {
    unawaited(_invoke<void>('navigationSound', {'direction': direction}));
  }

  /// The TV set's inputs (HDMI, AV ...) - empty on boxes and sticks.
  Future<List<TvInput>> listTvInputs() async {
    final list = await _invoke<List<Object?>>('tvInputs') ?? const [];
    return [
      for (final e in list.whereType<Map<Object?, Object?>>())
        if (e['id'] case final String id)
          TvInput(
            id: id,
            label: e['label'] as String? ?? id,
            kind: e['kind'] as String? ?? 'other',
            connected: e['connected'] == true,
          ),
    ];
  }

  /// Whether the TV has its own input selection to open ([openTvInputPicker]).
  Future<bool> hasTvInputPicker() async => await _invoke<bool>('hasTvInputPicker') ?? false;

  /// The TV shows input [id] (its own TV app takes over the screen).
  Future<bool> openTvInput(String id) async => await _invoke<bool>('openTvInput', {'id': id}) ?? false;

  /// The TV's own input popup.
  Future<bool> openTvInputPicker() async => await _invoke<bool>('openTvInputPicker') ?? false;

  /// The system's page for [package]: force stop, uninstall, storage.
  Future<bool> openAppInfo(String package) async => await _invoke<bool>('openAppInfo', {'package': package}) ?? false;

  Future<bool> isFireTv() async => await _invoke<bool>('isFireTv') ?? false;

  Future<bool> isDefaultHome() async => await _invoke<bool>('isDefaultHome') ?? false;

  Future<bool> openHomeSettings() async => await _invoke<bool>('openHomeSettings') ?? false;

  Future<HomeButtonStatus> homeButtonStatus() async {
    final m = await _invoke<Map<Object?, Object?>>('homeButtonStatus');
    return HomeButtonStatus(
      serviceEnabled: m?['serviceEnabled'] == true,
      serviceRunning: m?['serviceRunning'] == true,
      canEnable: m?['canEnable'] == true,
      redirect: m?['redirect'] != false,
    );
  }

  Future<bool> enableHomeButtonService() async => await _invoke<bool>('enableHomeButtonService') ?? false;

  Future<bool> openAccessibilitySettings() async => await _invoke<bool>('openAccessibilitySettings') ?? false;

  Future<void> setHomeRedirect(bool enabled) => _invoke<void>('setHomeRedirect', {'enabled': enabled});
}
