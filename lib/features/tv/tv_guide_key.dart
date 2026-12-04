import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/music_providers.dart' show musicPlayerProvider;
import '../../core/system_providers.dart';
import '../launcher/launcher_navigation.dart' show ProviderReader, showLauncherWith;
import '../launcher/launcher_providers.dart' show RadioCommand, appNavigatorKey, launcherServiceProvider, radioCommandProvider;
import 'tv_reminder_providers.dart' show tvOpenProvider;
import 'tv_screen.dart';

// The remote's Guide key opens TV's programme guide from anywhere: TV's own
// pages handle it themselves; elsewhere in Home System (Home, Radio, the
// settings ...) app.dart's handler calls openTvGuideWith; in another app
// HomeButtonService catches it and brings Home System to the front
// (tvGuideKeyControllerProvider). The TCL Google TV would otherwise open its
// own TV app's guide wherever one is.

/// The start screen has opened the app (SplashScreen) - from then on a Guide
/// request is [tvGuideKeyControllerProvider]'s.
bool homeSystemStarted = false;

/// "The programme guide, please" for an open TV - the counter makes a second
/// press a change too.
class TvGuideRequestNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void request() => state++;
}

final tvGuideRequestProvider = NotifierProvider<TvGuideRequestNotifier, int>(TvGuideRequestNotifier.new);

/// TV's programme guide: an open TV shows it over the picture, else TV opens
/// with it (radio and music pause, as from the TV tile). False when TV is
/// switched off (Einstellungen → Teile) - nothing happens then.
bool openTvGuideWith(ProviderReader read) {
  if (!read(systemPartsProvider).tv) return false;
  if (read(tvOpenProvider)) {
    read(tvGuideRequestProvider.notifier).request();
    return true;
  }
  final nav = appNavigatorKey.currentState;
  if (nav == null) return false;
  showLauncherWith(read);
  try {
    read(radioCommandProvider.notifier).send(RadioCommand.pauseForApp);
  } catch (e) {
    debugPrint('Guide key: pause radio: $e');
  }
  try {
    unawaited(read(musicPlayerProvider).pauseForApp().catchError((Object e) => debugPrint('Guide key: pause music: $e')));
  } catch (e) {
    debugPrint('Guide key: pause music: $e');
  }
  unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const TvScreen(openGuide: true))));
  return true;
}

/// Home System came to the front by the Guide key in another app
/// (LauncherService.guideRequests) - right after a cold start the start
/// screen takes the request itself (SplashScreen). Also tells
/// HomeButtonService whether TV is on: without it other apps keep their
/// Guide key. app.dart watches it.
final tvGuideKeyControllerProvider = Provider<void>((ref) {
  final launcher = ref.read(launcherServiceProvider);
  ref.listen(
    systemPartsProvider.select((p) => p.tv),
    (_, tv) => unawaited(launcher.setGuideKeyTv(tv).catchError((Object e) => debugPrint('Guide key: $e'))),
    fireImmediately: true,
  );
  final sub = launcher.guideRequests.listen((_) async {
    try {
      // Still starting: the start screen opens it (or has taken it already).
      if (!homeSystemStarted) return;
      if (await launcher.takeGuideRequest()) openTvGuideWith(ref.read);
    } catch (e) {
      debugPrint('Guide key: $e');
    }
  });
  ref.onDispose(sub.cancel);
});
