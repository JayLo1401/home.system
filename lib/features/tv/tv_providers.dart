import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dashboard_providers.dart' show displayServiceProvider;
import '../../core/providers.dart';
import '../../core/system_providers.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/services/display_service.dart';
import '../../data/services/enigma2_service.dart';
import 'tv_channel_order.dart';

/// The Enigma2 receiver TV uses (Einstellungen → TV).
class Enigma2ConfigNotifier extends Notifier<Enigma2Config?> {
  @override
  Enigma2Config? build() {
    _load();
    return null; // not loaded yet
  }

  Future<void> _load() async {
    state = await ref.read(settingsRepositoryProvider).getEnigma2Config();
  }

  Future<void> set(Enigma2Config config) async {
    state = config;
    await ref.read(settingsRepositoryProvider).setEnigma2Config(config);
  }
}

final enigma2ConfigProvider = NotifierProvider<Enigma2ConfigNotifier, Enigma2Config?>(Enigma2ConfigNotifier.new);

typedef TvNextUp = ({bool enabled, int leadMinutes, int showSeconds});

/// The "Als Nächstes" note (Einstellungen → TV).
class TvNextUpNotifier extends Notifier<TvNextUp> {
  @override
  TvNextUp build() {
    ref.read(settingsRepositoryProvider).getTvNextUp().then((v) => state = v);
    return (enabled: true, leadMinutes: 5, showSeconds: 30);
  }

  Future<void> set(TvNextUp value) async {
    state = value;
    await ref
        .read(settingsRepositoryProvider)
        .setTvNextUp(enabled: value.enabled, leadMinutes: value.leadMinutes, showSeconds: value.showSeconds);
  }
}

final tvNextUpProvider = NotifierProvider<TvNextUpNotifier, TvNextUp>(TvNextUpNotifier.new);

/// "Verschlüsselte Sender: Receiver umschalten" (Einstellungen → TV).
class TvZapEncryptedNotifier extends Notifier<bool> {
  @override
  bool build() {
    ref.read(settingsRepositoryProvider).getTvZapEncrypted().then((v) => state = v);
    return true;
  }

  Future<void> set(bool value) async {
    state = value;
    await ref.read(settingsRepositoryProvider).setTvZapEncrypted(value);
  }
}

final tvZapEncryptedProvider = NotifierProvider<TvZapEncryptedNotifier, bool>(TvZapEncryptedNotifier.new);

/// The info bar's time after switching and the channel list's writing
/// (Einstellungen → TV).
class TvViewNotifier extends Notifier<TvViewSettings> {
  @override
  TvViewSettings build() {
    ref.read(settingsRepositoryProvider).getTvView().then((v) => state = v);
    return TvViewSettings.defaults;
  }

  Future<void> set(TvViewSettings value) async {
    state = value;
    await ref.read(settingsRepositoryProvider).setTvView(value);
  }
}

final tvViewProvider = NotifierProvider<TvViewNotifier, TvViewSettings>(TvViewNotifier.new);

/// The screen's refresh rate (Android; see [TvFrameRate]): 50 Hz as long as
/// Home System is in front with "Immer 50 Hz" (TV on), only while TV plays a
/// receiver channel with "Beim Fernsehen" ([tvPlaying], set by TvScreen),
/// otherwise the device's own. Asks only when it changes - every switch can
/// turn the picture black for a moment.
class ScreenFrameRate {
  ScreenFrameRate(this._display);

  final DisplayService _display;
  TvFrameRate _mode = TvFrameRate.off;
  bool _tvOn = false;
  bool _tvPlaying = false;

  /// The settings are read - before, nothing is switched (no 50 Hz from
  /// the defaults that the device's settings turn off again a moment later).
  bool _ready = false;
  double _asked = 0;

  void start({required TvFrameRate mode, required bool tvOn}) {
    _mode = mode;
    _tvOn = tvOn;
    _ready = true;
    _apply();
  }

  set mode(TvFrameRate value) {
    _mode = value;
    _apply();
  }

  set tvOn(bool value) {
    _tvOn = value;
    _apply();
  }

  /// A receiver channel shows (true) - TV left (false).
  set tvPlaying(bool value) {
    _tvPlaying = value;
    _apply();
  }

  void _apply() {
    if (!_ready) return;
    final fps = switch (_mode) {
      TvFrameRate.always => _tvOn ? 50.0 : 0.0,
      TvFrameRate.tv => _tvPlaying ? 50.0 : 0.0,
      TvFrameRate.off => 0.0,
    };
    if (fps == _asked) return;
    _asked = fps;
    unawaited(_display.setFrameRate(fps).catchError((Object e) {
      debugPrint('Screen frame rate: $e');
      return 0.0;
    }));
  }
}

/// app.dart watches it from the start - "Immer 50 Hz" switches once there.
final screenFrameRateProvider = Provider<ScreenFrameRate>((ref) {
  final rate = ScreenFrameRate(ref.read(displayServiceProvider));
  ref.listen(tvViewProvider.select((v) => v.frameRate), (_, mode) => rate.mode = mode);
  ref.listen(systemPartsProvider.select((p) => p.tv), (_, on) => rate.tvOn = on);
  final repo = ref.read(settingsRepositoryProvider);
  unawaited(() async {
    try {
      rate.start(mode: (await repo.getTvView()).frameRate, tvOn: await repo.getTvEnabled());
    } catch (e) {
      debugPrint('Screen frame rate: settings not read: $e');
    }
  }());
  return rate;
});

/// The channels (service references) whose stream came scrambled - the
/// receiver is switched to them right away next time, without waiting for
/// the stream to show it. Kept in the settings.
/// Listenable: the lock beside encrypted channels (TvEncryptedLock)
/// appears as soon as a channel turns out to be one.
class TvStreamKnowledge extends ChangeNotifier {
  TvStreamKnowledge(this._repo) {
    _repo.getTvEncryptedChannels().then((refs) {
      if (refs.isEmpty) return;
      _encrypted.addAll(refs);
      notifyListeners();
    }).catchError((Object e) {
      debugPrint('TV encrypted channels: $e');
    });
  }

  final SettingsRepository _repo;
  final _encrypted = <String>{};

  bool isEncrypted(String serviceRef) => _encrypted.contains(serviceRef);

  void markEncrypted(String serviceRef) {
    if (_encrypted.add(serviceRef)) {
      _repo.setTvEncryptedChannels(_encrypted);
      notifyListeners();
    }
  }
}

final tvStreamKnowledgeProvider = Provider<TvStreamKnowledge>(
  (ref) => TvStreamKnowledge(ref.read(settingsRepositoryProvider)),
);

final enigma2ServiceProvider = Provider<Enigma2Service?>((ref) {
  final config = ref.watch(enigma2ConfigProvider);
  return config == null || !config.configured ? null : Enigma2Service(config);
});

final tvBouquetsProvider = FutureProvider<List<E2Bouquet>>((ref) async {
  final service = ref.watch(enigma2ServiceProvider);
  if (service == null) return const [];
  return service.bouquets();
});

/// The bouquet TV shows (its reference), stored; null = the first one.
class TvBouquetNotifier extends Notifier<String?> {
  @override
  String? build() {
    ref.read(settingsRepositoryProvider).getTvBouquet().then((v) {
      if (v != null) state = v;
    });
    return null;
  }

  Future<void> set(String ref_) async {
    state = ref_;
    await ref.read(settingsRepositoryProvider).setTvBouquet(ref_);
  }
}

final tvBouquetProvider = NotifierProvider<TvBouquetNotifier, String?>(TvBouquetNotifier.new);

/// The bouquet actually shown: the chosen one if the box still has it,
/// else the first.
final tvCurrentBouquetProvider = FutureProvider<E2Bouquet?>((ref) async {
  final bouquets = await ref.watch(tvBouquetsProvider.future);
  if (bouquets.isEmpty) return null;
  final chosen = ref.watch(tvBouquetProvider);
  return bouquets.where((b) => b.ref == chosen).firstOrNull ?? bouquets.first;
});

/// The TV channels of the bouquet shown - in the order set in the channel
/// list ("Verschieben", see tv_channel_order.dart), numbered in it.
final tvChannelsProvider = FutureProvider<List<E2Channel>>(orderedTvChannels);

/// Now and next per channel (service reference -> events, by start) of the
/// whole bouquet, in one query - kept loaded while TV is open (TvScreen
/// watches it from the start), so the info bar and the channel list show
/// what's on without asking the receiver at a channel switch. Refreshed
/// shortly after a programme of the bouquet ends (see [nowNextRefreshIn]);
/// while refreshing, the last answer stays.
final tvNowNextProvider = FutureProvider<Map<String, List<E2Event>>>((ref) async {
  final service = ref.watch(enigma2ServiceProvider);
  final bouquet = await ref.watch(tvCurrentBouquetProvider.future);
  if (service == null || bouquet == null) return const {};
  Timer? timer;
  ref.onDispose(() => timer?.cancel());
  final List<E2Event> events;
  try {
    events = await service.nowNext(bouquet.ref);
  } catch (_) {
    timer = Timer(const Duration(minutes: 1), ref.invalidateSelf);
    rethrow;
  }
  final map = <String, List<E2Event>>{};
  for (final e in events) {
    (map[serviceKey(e.serviceRef)] ??= []).add(e);
  }
  for (final list in map.values) {
    list.sort((a, b) => a.begin.compareTo(b.begin));
  }
  timer = Timer(nowNextRefreshIn(events, DateTime.now()), ref.invalidateSelf);
  return map;
});

/// When to ask for now and next again: a few seconds after the first of
/// [events] running at [t] ends (its successor becomes "now", the one
/// after it is new) - at least 20 s, at most 3 minutes apart.
Duration nowNextRefreshIn(List<E2Event> events, DateTime t) {
  DateTime? first;
  for (final e in events) {
    if (!e.end.isAfter(t)) continue;
    if (first == null || e.end.isBefore(first)) first = e.end;
  }
  const min = Duration(seconds: 20), max = Duration(minutes: 3);
  if (first == null) return max;
  final wait = first.difference(t) + const Duration(seconds: 5);
  return wait < min ? min : (wait > max ? max : wait);
}

/// The full EPG of one channel.
final tvChannelEpgProvider = FutureProvider.family<List<E2Event>, String>((ref, serviceRef) async {
  final service = ref.watch(enigma2ServiceProvider);
  if (service == null) return const [];
  return service.channelEpg(serviceRef);
});

/// Service references compared without the trailing ':' and case.
String serviceKey(String serviceRef) => serviceRef.replaceAll(RegExp(r':+$'), '').toUpperCase();

/// Now and next for [channel] from [tvNowNextProvider]'s map.
({E2Event? now, E2Event? next}) nowNextFor(Map<String, List<E2Event>> map, E2Channel channel, DateTime t) {
  final events = map[serviceKey(channel.ref)] ?? const [];
  final now = events.where((e) => e.runsAt(t)).firstOrNull;
  final next = events.where((e) => e.begin.isAfter(t) || (now != null && !e.begin.isBefore(now.end))).firstOrNull;
  return (now: now, next: next);
}
