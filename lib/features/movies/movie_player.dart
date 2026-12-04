import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;
import 'package:video_player/video_player.dart';

import '../tv/tv_player.dart' show TvAudioTrack, TvPlayer, audioDetails, audioTrackName;
import '../tv/video_underlay.dart';

/// Where the film is and what it does.
@immutable
class MoviePlaybackState {
  const MoviePlaybackState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.error,
    this.menu = false,
    this.mainTitle = true,
  });

  final Duration position;

  /// Zero while unknown.
  final Duration duration;
  final bool playing;
  final bool buffering;
  final bool completed;
  final String? error;

  /// A DVD's menu shows (libVLC): the D-pad and OK steer it.
  final bool menu;

  /// The DVD plays the film itself, not an extra or a trailer (libVLC) -
  /// only its place is kept for next time.
  final bool mainTitle;

  MoviePlaybackState copyWith({
    Duration? position,
    Duration? duration,
    bool? playing,
    bool? buffering,
    bool? completed,
    String? error,
  }) =>
      MoviePlaybackState(
        position: position ?? this.position,
        duration: duration ?? this.duration,
        playing: playing ?? this.playing,
        buffering: buffering ?? this.buffering,
        completed: completed ?? this.completed,
        error: error ?? this.error,
        menu: menu,
        mainTitle: mainTitle,
      );
}

/// A step in a DVD's menu (libVLC).
enum DvdNavigation { up, down, left, right, activate }

/// Which player plays a film.
enum MovieEngine {
  /// Android's ExoPlayer (video_player, the copy with the MP2 decoder - same
  /// picture output as TV): the smoothest on weak boxes for MP4/MKV/TS with
  /// H.264/HEVC/MPEG-2.
  exoPlayer,

  /// libmpv (media_kit, FFmpeg inside): plays what ExoPlayer can't - WMV,
  /// FLV, DivX 3, Ogg/Theora, DVD sound in DTS/LPCM ... Always on the PC.
  mpv,

  /// libVLC (Android, VlcPlayerPlugin.kt): DVD images (ISO) as VLC plays
  /// them - with the DVD's menus, all its titles, sound tracks and
  /// subtitles.
  vlc,
}

/// Film files ExoPlayer can't open (container) or whose usual video it has
/// no decoder for - they go to libmpv straight on Android, without a failed
/// first try: RealMedia (rm, rmvb, ra - RealVideo, Cook, Sipr), Windows
/// Media (wmv, asf), Flash video (flv, f4v - Sorenson / VP6 picture, F4V
/// brand ExoPlayer doesn't sniff), DivX 3 (.divx), Ogg video (Theora), raw
/// MPEG-1/2 video, DV, Windows Media Center recordings (wtv).
/// 3GP/3G2 try ExoPlayer first (H.264/AAC from newer phones plays there) and
/// come to libmpv if the box has no H.263 or AMR decoder.
const mpvFirstMovieExtensions = {
  'rm', 'rmvb', 'ra', 'wmv', 'asf', 'flv', 'f4v', 'divx', 'ogm', 'ogv', 'm1v', 'm2v', 'dv', 'wtv', //
};

/// The player a film starts with: on the PC always libmpv; on Android
/// ExoPlayer - unless the file's [extension] is one of
/// [mpvFirstMovieExtensions] or it's a DVD stream with no sound ExoPlayer
/// can play ([exoPlayableAudio] false: only DTS / LPCM tracks). A DVD
/// image ([dvdImage]) plays with libVLC on Android - with its menus.
MovieEngine firstMovieEngine({
  required bool android,
  required String extension,
  bool exoPlayableAudio = true,
  bool dvdImage = false,
}) {
  if (!android) return MovieEngine.mpv;
  if (dvdImage) return MovieEngine.vlc;
  if (mpvFirstMovieExtensions.contains(extension.toLowerCase())) return MovieEngine.mpv;
  if (!exoPlayableAudio) return MovieEngine.mpv;
  return MovieEngine.exoPlayer;
}

/// Whether a film [engine] couldn't open or play goes on with libmpv: from
/// ExoPlayer always (unknown container, no decoder for the picture, no
/// picture at all, timeout, an error while playing) - libmpv (FFmpeg)
/// plays far more, like VLC. libmpv itself has nothing after it.
bool movieFallsBackToMpv(MovieEngine engine) => engine == MovieEngine.exoPlayer;

/// The player that takes a film on when [engine] can't open or play it:
/// libVLC → ExoPlayer (a DVD image's film alone, without menus) → libmpv;
/// null after libmpv.
MovieEngine? movieFallbackEngine(MovieEngine engine) => switch (engine) {
      MovieEngine.vlc => MovieEngine.exoPlayer,
      MovieEngine.exoPlayer => MovieEngine.mpv,
      MovieEngine.mpv => null,
    };

/// Whether the [length] a player found for a film can be its length: more
/// than nothing, and near [expected] (what a DVD's IFO says) if known.
/// ExoPlayer takes an MPEG program stream's length from its first and last
/// timestamp - with timestamps that start anew it got a few seconds or
/// none (negative), and the plugin, which keeps the position within the
/// length, said "watched to the end" at once.
bool plausibleMovieLength(Duration length, {Duration? expected}) {
  if (length <= Duration.zero) return false;
  if (expected == null || expected < const Duration(minutes: 1)) return true;
  return length >= expected * 0.5 && length <= expected * 2 + const Duration(minutes: 10);
}

/// A player couldn't show the film (ExoPlayer: no picture; libmpv: an
/// error while opening).
class MovieEngineException implements Exception {
  const MovieEngineException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// The films' player - TV's players ([TvPlayer]) with what a film needs on
/// top: pause, seeking, position. [MovieEngine] says which one runs; the
/// screen treats both alike.
abstract class MoviePlayer {
  factory MoviePlayer(Uri uri, {MovieEngine engine = MovieEngine.mpv}) {
    if (engine == MovieEngine.exoPlayer) return _ExoMoviePlayer(uri);
    if (engine == MovieEngine.vlc) return _VlcMoviePlayer(uri);
    // On the PC main() did it already; on Android the first film with
    // libmpv loads it.
    mk.MediaKit.ensureInitialized();
    return _MpvMoviePlayer(uri);
  }

  /// Android - ExoPlayer is there (see [firstMovieEngine]).
  static bool get isAndroid => !kIsWeb && Platform.isAndroid;

  MovieEngine get engine;

  /// Opens the film at [start] and plays; throws if it doesn't open within
  /// [timeout] - or [MovieEngineException] if the player can't show it (or
  /// finds no usable length - see [plausibleMovieLength], [expectedLength]:
  /// a DVD's from its IFO).
  Future<void> open({
    Duration start = Duration.zero,
    Duration timeout = const Duration(seconds: 45),
    Duration? expectedLength,
  });

  Widget view();

  ValueListenable<MoviePlaybackState> get state;

  Future<void> play();

  Future<void> pause();

  Future<void> seekTo(Duration position);

  /// The film's own sound tracks (not a DVD's - those come by the stream).
  Future<List<TvAudioTrack>> audioTracks();

  Future<void> selectAudio(String id);

  /// The film's own subtitles (a DVD's, libVLC) - the off choice not among
  /// them.
  Future<List<TvAudioTrack>> subtitleTracks();

  /// [id] of [subtitleTracks], or null: off.
  Future<void> selectSubtitle(String? id);

  /// A DVD with menus (libVLC): [navigate], [openDvdMenu], [chapter].
  bool get hasDvdMenu;

  /// A step in the DVD's menu (see MoviePlaybackState.menu).
  Future<void> navigate(DvdNavigation action);

  /// To the DVD's menu - false without one.
  Future<bool> openDvdMenu();

  /// The DVD's next ([delta] > 0) or previous chapter - false if the
  /// player has none (the screen jumps by the IFO's chapters then).
  Future<bool> chapter(int delta);

  Future<void> dispose();
}

/// ExoPlayer and libmpv: no DVD menus, no subtitles of their own here.
mixin _NoDvdMenu implements MoviePlayer {
  @override
  bool get hasDvdMenu => false;

  @override
  Future<void> navigate(DvdNavigation action) async {}

  @override
  Future<bool> openDvdMenu() async => false;

  @override
  Future<bool> chapter(int delta) async => false;

  @override
  Future<List<TvAudioTrack>> subtitleTracks() async => const [];

  @override
  Future<void> selectSubtitle(String? id) async {}
}

class _ExoMoviePlayer with _NoDvdMenu implements MoviePlayer {
  _ExoMoviePlayer(Uri uri)
      : _controller = VideoPlayerController.networkUrl(
          uri,
          // As TV (see _ExoTvPlayer): a SurfaceView from Android 10 on, the
          // texture on older ones (Fire TV Stick).
          viewType: TvPlayer.androidSdk >= 29 ? VideoViewType.platformView : VideoViewType.textureView,
        );

  final VideoPlayerController _controller;
  final _state = ValueNotifier(const MoviePlaybackState());
  bool _disposed = false;

  @override
  MovieEngine get engine => MovieEngine.exoPlayer;

  @override
  ValueListenable<MoviePlaybackState> get state => _state;

  @override
  Future<void> open({
    Duration start = Duration.zero,
    Duration timeout = const Duration(seconds: 45),
    Duration? expectedLength,
  }) async {
    // A video no decoder here takes comes as an error (see
    // packages/video_player_android/HOME_MEDIA.md) - initialize throws.
    await _controller.initialize().timeout(timeout);
    // video_player keeps the position within the length and calls the film
    // finished when it reaches it: with a wrong length it ended at once.
    final length = _controller.value.duration;
    if (!plausibleMovieLength(length, expected: expectedLength)) {
      throw MovieEngineException('ExoPlayer: no usable length ($length)');
    }
    await _waitForPicture();
    await _checkSound();
    if (start > Duration.zero) await _controller.seekTo(start);
    await _controller.play();
    _controller.addListener(_publish);
    _publish();
  }

  /// Size 0x0: no video format - the file has no picture ExoPlayer shows.
  /// (The texture output may report the size a moment later - a short
  /// wait first.)
  Future<void> _waitForPicture() async {
    if (!_controller.value.size.isEmpty) return;
    final sized = Completer<void>();
    void listener() {
      if (!_controller.value.size.isEmpty && !sized.isCompleted) sized.complete();
    }

    _controller.addListener(listener);
    try {
      await sized.future.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      throw const MovieEngineException('ExoPlayer: no picture');
    } finally {
      _controller.removeListener(listener);
    }
  }

  /// Sound tracks but none of them selected: no decoder here (AMR of old
  /// 3GP phone videos, RealAudio ...) - ExoPlayer would play the picture
  /// without sound.
  Future<void> _checkSound() async {
    if (!_controller.isAudioTrackSupportAvailable()) return;
    List<VideoAudioTrack> tracks;
    try {
      tracks = await _controller.getAudioTracks();
    } catch (_) {
      return;
    }
    if (tracks.isNotEmpty && !tracks.any((t) => t.isSelected)) {
      throw MovieEngineException('ExoPlayer: no decoder for the sound (${tracks.first.codec ?? '?'})');
    }
  }

  void _publish() {
    if (_disposed) return;
    final v = _controller.value;
    _state.value = MoviePlaybackState(
      position: v.position,
      duration: v.duration,
      playing: v.isPlaying,
      buffering: v.isBuffering,
      // Without a length "completed" means nothing (see open).
      completed: v.isCompleted && v.duration > Duration.zero,
      error: v.hasError ? (v.errorDescription ?? 'error') : null,
    );
  }

  @override
  Future<void> play() => _controller.play();

  @override
  Future<void> pause() => _controller.pause();

  @override
  Future<void> seekTo(Duration position) => _controller.seekTo(position);

  @override
  Future<List<TvAudioTrack>> audioTracks() async {
    if (_disposed || !_controller.isAudioTrackSupportAvailable()) return const [];
    try {
      final tracks = await _controller.getAudioTracks();
      return [
        for (final (i, t) in tracks.indexed)
          TvAudioTrack(
            id: t.id,
            label: audioTrackName(t.language, t.label, i),
            details: audioDetails(t.codec, t.channelCount),
            selected: t.isSelected,
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> selectAudio(String id) => _controller.selectAudioTrack(id);

  @override
  Widget view() => Center(
        child: AspectRatio(aspectRatio: _controller.value.aspectRatio, child: VideoPlayer(_controller)),
      );

  @override
  Future<void> dispose() async {
    _disposed = true;
    _controller.removeListener(_publish);
    _state.dispose();
    await _controller.dispose();
  }
}

class _MpvMoviePlayer with _NoDvdMenu implements MoviePlayer {
  _MpvMoviePlayer(this._uri);

  final Uri _uri;
  final _player = mk.Player(
    configuration: mk.PlayerConfiguration(
      title: 'Film',
      // Android boxes have 1-2 GB: a smaller cache ahead (the film comes
      // from the NAS through this device's own server, quick to refill).
      bufferSize: MoviePlayer.isAndroid ? _androidCacheBytes : 32 << 20,
    ),
  );
  // Android: libmpv's defaults through media_kit_video - picture output
  // "gpu" (OpenGL ES), hardware decoding "auto-safe" (MediaCodec for H.264,
  // HEVC, MPEG-2/4, VP8/9, AV1); the old codecs (WMV, DivX 3, FLV ...) are
  // decoded by FFmpeg in software.
  late final _video = mkv.VideoController(_player);
  final _state = ValueNotifier(const MoviePlaybackState());
  final _subscriptions = <StreamSubscription<Object?>>[];
  bool _disposed = false;

  static const _androidCacheBytes = 24 << 20;

  mk.NativePlayer? get _native => _player.platform is mk.NativePlayer ? _player.platform as mk.NativePlayer : null;

  @override
  MovieEngine get engine => MovieEngine.mpv;

  @override
  ValueListenable<MoviePlaybackState> get state => _state;

  void _set(MoviePlaybackState Function(MoviePlaybackState s) change) {
    if (!_disposed) _state.value = change(_state.value);
  }

  @override
  Future<void> open({
    Duration start = Duration.zero,
    Duration timeout = const Duration(seconds: 45),
    Duration? expectedLength,
  }) async {
    final s = _player.stream;
    // Open: the first picture - or, for a file without picture, its sound.
    // An error before that (no format, no decoder) ends it after a moment
    // (libmpv reports some it gets over).
    final ready = Completer<void>();
    Timer? failing;
    void done([Object? error]) {
      failing?.cancel();
      if (ready.isCompleted) return;
      error == null ? ready.complete() : ready.completeError(error);
    }

    _subscriptions
      ..add(s.position.listen((v) => _set((x) => x.copyWith(position: v))))
      ..add(s.duration.listen((v) => _set((x) => x.copyWith(duration: v))))
      ..add(s.playing.listen((v) => _set((x) => x.copyWith(playing: v))))
      ..add(s.buffering.listen((v) => _set((x) => x.copyWith(buffering: v))))
      ..add(s.completed.listen((v) => _set((x) => x.copyWith(completed: v))))
      ..add(s.tracks.listen((t) {
        bool real(String id) => id != 'auto' && id != 'no';
        if (t.audio.any((a) => real(a.id)) && !t.video.any((v) => real(v.id))) done();
      }))
      ..add(s.error.listen((v) {
        debugPrint('MoviePlayer: $v');
        if (!ready.isCompleted) failing ??= Timer(const Duration(seconds: 4), () => done(MovieEngineException(v)));
      }));
    unawaited(_video.waitUntilFirstFrameRendered.then((_) => done(), onError: (Object _) {}));
    final native = _native;
    if (native != null) {
      try {
        // The film comes from this device's own server - in memory only.
        await native.setProperty('cache-on-disk', 'no');
        // A NAS may take a few seconds to start a transfer (seeking).
        await native.setProperty('network-timeout', '20');
        if (MoviePlayer.isAndroid) {
          // What was played stays in memory a little only.
          await native.setProperty('demuxer-max-back-bytes', '${8 << 20}');
          // Seeking lands on key frames - decoding up to the exact second
          // takes too long on the boxes with software-decoded old codecs.
          await native.setProperty('hr-seek', 'no');
        }
      } catch (e) {
        debugPrint('MoviePlayer: $e');
      }
    }
    await _player.open(mk.Media(_uri.toString(), start: start > Duration.zero ? start : null));
    try {
      await ready.future.timeout(timeout);
    } finally {
      failing?.cancel();
    }
    // DVDs are interlaced: the system's libmpv on Linux has deinterlacers
    // (Windows' and Android's have none - on Android MediaCodec usually
    // deinterlaces MPEG-2 itself).
    if (native != null && Platform.isLinux) {
      try {
        if (await native.getProperty('video-frame-info/interlaced') == 'yes') {
          await native.setProperty('deinterlace', 'yes');
        }
      } catch (_) {}
    }
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seekTo(Duration position) => _player.seek(position);

  @override
  Future<List<TvAudioTrack>> audioTracks() async {
    final selected = _player.state.track.audio.id;
    final tracks = _player.state.tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    return [
      for (final (i, t) in tracks.indexed)
        TvAudioTrack(
          id: t.id,
          label: audioTrackName(t.language, t.title, i),
          details: audioDetails(t.codec, t.channelscount),
          selected: t.id == selected,
        ),
    ];
  }

  @override
  Future<void> selectAudio(String id) async {
    final track = _player.state.tracks.audio.where((t) => t.id == id).firstOrNull;
    if (track != null) await _player.setAudioTrack(track);
  }

  @override
  Widget view() => mkv.Video(
        controller: _video,
        controls: mkv.NoVideoControls,
        fill: Colors.black,
        filterQuality: FilterQuality.medium,
        pauseUponEnteringBackgroundMode: false,
      );

  @override
  Future<void> dispose() async {
    _disposed = true;
    for (final s in _subscriptions) {
      await s.cancel();
    }
    _state.dispose();
    await _player.dispose();
  }
}

/// libVLC (VlcPlayerPlugin.kt): a DVD image from the stream server, with
/// its menus. Opens with the first picture (the DVD's first menu or
/// trailer) - a DVD always has one: without it the next player takes over.
class _VlcMoviePlayer implements MoviePlayer {
  _VlcMoviePlayer(this._uri);

  static const _channel = MethodChannel('home_system/vlc');

  /// One listener on the Android side - shared by every player here.
  static final Stream<Object?> _events = const EventChannel('home_system/vlc/events').receiveBroadcastStream();

  final Uri _uri;
  final _state = ValueNotifier(const MoviePlaybackState());
  StreamSubscription<Object?>? _subscription;
  bool _disposed = false;

  @override
  MovieEngine get engine => MovieEngine.vlc;

  @override
  bool get hasDvdMenu => true;

  @override
  ValueListenable<MoviePlaybackState> get state => _state;

  Future<T?> _invoke<T>(String method, [Map<String, Object?>? args]) async {
    if (_disposed && method != 'dispose') return null;
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      debugPrint('VLC $method: $e');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> open({
    Duration start = Duration.zero,
    Duration timeout = const Duration(seconds: 45),
    Duration? expectedLength,
  }) async {
    final opened = Completer<void>();
    void done([Object? error]) {
      if (opened.isCompleted) return;
      error == null ? opened.complete() : opened.completeError(error);
    }

    _subscription = _events.listen(
      (event) {
        if (event is! Map || _disposed) return;
        final error = event['error'] as String?;
        final length = (event['length'] as num?)?.toInt() ?? 0;
        final playing = event['playing'] == true;
        _state.value = MoviePlaybackState(
          position: Duration(milliseconds: (event['time'] as num?)?.toInt() ?? 0),
          duration: Duration(milliseconds: length > 0 ? length : 0),
          playing: playing,
          buffering: event['buffering'] == true,
          completed: event['ended'] == true,
          // Before it opened an error ends the opening instead.
          error: opened.isCompleted ? error : null,
          menu: event['menu'] == true,
          mainTitle: event['mainTitle'] != false,
        );
        if (error != null) return done(MovieEngineException(error));
        if (((event['vout'] as num?)?.toInt() ?? 0) > 0) done();
      },
      onError: (Object e) => done(MovieEngineException('VLC: $e')),
    );
    try {
      final id = await _channel.invokeMethod<int>('create', {
        'uri': _uri.toString(),
        'dvd': true,
        'start': start.inMilliseconds,
      });
      if (id == null) throw const MovieEngineException('VLC: no player');
    } on PlatformException catch (e) {
      throw MovieEngineException('VLC: ${e.message ?? e.code}');
    } on MissingPluginException {
      throw const MovieEngineException('VLC: not available');
    }
    await opened.future.timeout(timeout);
  }

  @override
  Future<void> play() => _invoke<void>('play');

  @override
  Future<void> pause() => _invoke<void>('pause');

  @override
  Future<void> seekTo(Duration position) => _invoke<void>('seekTo', {'ms': position.inMilliseconds});

  List<TvAudioTrack> _tracks(List<Object?>? list) => [
        for (final (i, t) in (list ?? const []).whereType<Map<Object?, Object?>>().indexed)
          // -1: VLC's "Disable".
          if (((t['id'] as num?)?.toInt() ?? -1) >= 0)
            TvAudioTrack(
              id: '${t['id']}',
              label: (t['name'] as String?)?.trim().isNotEmpty == true ? (t['name'] as String).trim() : audioTrackName(null, null, i),
              selected: t['selected'] == true,
            ),
      ];

  @override
  Future<List<TvAudioTrack>> audioTracks() async => _tracks(await _invoke<List<Object?>>('audioTracks'));

  @override
  Future<void> selectAudio(String id) => _invoke<void>('selectAudio', {'id': int.tryParse(id) ?? 0});

  @override
  Future<List<TvAudioTrack>> subtitleTracks() async => _tracks(await _invoke<List<Object?>>('spuTracks'));

  @override
  Future<void> selectSubtitle(String? id) => _invoke<void>('selectSpu', {'id': id == null ? -1 : int.tryParse(id) ?? -1});

  @override
  Future<void> navigate(DvdNavigation action) => _invoke<void>('navigate', {'action': action.name});

  @override
  Future<bool> openDvdMenu() async => await _invoke<bool>('menu') ?? false;

  @override
  Future<bool> chapter(int delta) async {
    await _invoke<void>('chapter', {'delta': delta});
    return true;
  }

  /// libVLC scales the picture itself (its own aspect ratio) into the
  /// whole place.
  @override
  Widget view() => const ColoredBox(
        color: Colors.black,
        child: VideoUnderlay(playerId: 1, channel: 'home_system/vlc'),
      );

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription?.cancel();
    _state.dispose();
    await _invoke<void>('dispose');
  }
}
