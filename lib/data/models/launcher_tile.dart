import 'dart:convert';

import '../../l10n/l10n.dart';

/// What Home System shows on start: the launcher, straight Radio with
/// the autostart station (as before the launcher existed), TV with
/// its start channel - e.g. a TV set that should simply show TV -, the
/// Haussteuerung (a wall tablet), or another app (see getStartApp).
enum StartScreen { launcher, radio, tv, dashboard, app }

/// Where the launcher's background pictures come from.
/// - [builtin]: colour gradients that come with the app (offline).
/// - [photos]: landscape photos from the internet (Bing's pictures of the day).
/// - [server]: the user's own server, see LauncherBackgroundService.
enum LauncherBackgroundSource { builtin, photos, server }

/// One tile in the launcher's row.
class LauncherTile {
  const LauncherTile._(this.type, {this.package, this.label, this.image, this.input});

  const LauncherTile.radio({String? image}) : this._(radioType, image: image);
  const LauncherTile.tv({String? image}) : this._(tvType, image: image);
  const LauncherTile.dashboard({String? image}) : this._(dashboardType, image: image);
  const LauncherTile.pictures({String? image}) : this._(picturesType, image: image);
  const LauncherTile.movies({String? image}) : this._(moviesType, image: image);
  const LauncherTile.music({String? image}) : this._(musicType, image: image);
  const LauncherTile.browser({String? image}) : this._(browserType, image: image);
  const LauncherTile.systemSettings({String? image}) : this._(settingsType, image: image);
  const LauncherTile.app({required String package, required String label, String? image})
      : this._(appType, package: package, label: label, image: image);

  /// One of the TV set's inputs (HDMI 3 ...) under the name the user gave it.
  const LauncherTile.tvInput({required String input, required String label, String? image})
      : this._(tvInputType, input: input, label: label, image: image);

  /// The TV set's own input selection (its popup).
  const LauncherTile.tvInputs({String? image}) : this._(tvInputsType, image: image);

  static const radioType = 'radio';
  static const tvType = 'tv';
  static const dashboardType = 'dashboard';
  static const picturesType = 'pictures';
  static const moviesType = 'movies';
  static const musicType = 'music';
  static const browserType = 'browser';
  static const settingsType = 'settings';
  static const appType = 'app';
  static const tvInputType = 'input';
  static const tvInputsType = 'inputs';

  /// [image] values besides a URL: the app's own banner/icon even with an
  /// icon pack set. Null = automatic (icon pack if it has one, else the
  /// app's own picture).
  static const originalImage = 'original';

  final String type;
  final String? package;
  final String? label;

  /// A [tvInputType] tile's input: Android's TvInputInfo id.
  final String? input;

  /// The tile's own picture: null (automatic), [originalImage], or an image
  /// URL (http/https) - e.g. a nicer logo on the user's own server.
  final String? image;

  bool get isRadio => type == radioType;
  bool get isTv => type == tvType;
  bool get isDashboard => type == dashboardType;
  bool get isPictures => type == picturesType;
  bool get isMovies => type == moviesType;
  bool get isMusic => type == musicType;
  bool get isBrowser => type == browserType;
  bool get isApp => type == appType;
  bool get isSystemSettings => type == settingsType;
  bool get isTvInput => type == tvInputType;
  bool get isTvInputs => type == tvInputsType;

  /// A built-in part of Home System (Radio, TV, Haussteuerung, Bilder) -
  /// can be moved, but not removed.
  bool get isBuiltIn => isRadio || isTv || isDashboard || isPictures || isMovies || isMusic || isBrowser;

  String? get imageUrl => image != null && image!.startsWith('http') ? image : null;

  /// Unique within the row.
  String get id => isApp ? 'app:$package' : (isTvInput ? 'input:$input' : type);

  String get displayLabel => switch (type) {
        radioType => 'Radio',
        tvType => 'TV',
        dashboardType => l10n.dashboardTitle,
        picturesType => l10n.picturesTitle,
        moviesType => l10n.moviesTitle,
        musicType => l10n.musicTitle,
        browserType => l10n.browserTitle,
        settingsType => l10n.systemTileSettings,
        tvInputsType => l10n.tvInputsTile,
        tvInputType => label ?? input ?? '',
        _ => label ?? package ?? '',
      };

  LauncherTile withImage(String? image) =>
      LauncherTile._(type, package: package, label: label, image: image, input: input);

  /// A TV input under another name.
  LauncherTile withLabel(String label) =>
      LauncherTile._(type, package: package, label: label, image: image, input: input);

  Map<String, Object?> toJson() => {
        'type': type,
        if (package != null) 'package': package,
        if (label != null) 'label': label,
        if (image != null) 'image': image,
        if (input != null) 'input': input,
      };

  static LauncherTile? fromJson(Object? json) {
    if (json is! Map) return null;
    final image = json['image'] is String ? json['image'] as String : null;
    switch (json['type']) {
      case radioType:
        return LauncherTile.radio(image: image);
      case tvType:
        return LauncherTile.tv(image: image);
      case dashboardType:
        return LauncherTile.dashboard(image: image);
      case picturesType:
        return LauncherTile.pictures(image: image);
      case moviesType:
        return LauncherTile.movies(image: image);
      case musicType:
        return LauncherTile.music(image: image);
      case browserType:
        return LauncherTile.browser(image: image);
      case settingsType:
        return LauncherTile.systemSettings(image: image);
      case tvInputsType:
        return LauncherTile.tvInputs(image: image);
      case tvInputType:
        final input = json['input'];
        if (input is! String || input.isEmpty) return null;
        final label = json['label'];
        return LauncherTile.tvInput(input: input, label: label is String && label.isNotEmpty ? label : input, image: image);
      case appType:
        final package = json['package'];
        if (package is! String || package.isEmpty) return null;
        final label = json['label'];
        return LauncherTile.app(package: package, label: label is String ? label : package, image: image);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is LauncherTile && other.id == id && other.image == image && (!isTvInput || other.label == label);

  @override
  int get hashCode => Object.hash(id, image);
}

/// The row as stored in the settings (JSON). Radio is always in it -
/// it's the way into the radio - and every tile only once.
List<LauncherTile> decodeLauncherTiles(String? raw) {
  final tiles = <LauncherTile>[];
  try {
    final decoded = jsonDecode(raw ?? '[]');
    if (decoded is List) {
      for (final tile in decoded.map(LauncherTile.fromJson).whereType<LauncherTile>()) {
        if (!tiles.any((t) => t.id == tile.id)) tiles.add(tile);
      }
    }
  } catch (_) {}
  if (!tiles.any((t) => t.isRadio)) tiles.insert(0, const LauncherTile.radio());
  return tiles;
}

String encodeLauncherTiles(List<LauncherTile> tiles) => jsonEncode([for (final t in tiles) t.toJson()]);

/// Streaming apps put in the row on the very first start, when installed -
/// TV packages of Fire TV and Android TV.
const defaultLauncherPackages = [
  'com.netflix.ninja', // Netflix (TV)
  'com.disney.disneyplus', // Disney+
  'com.amazon.avod', // Prime Video (Fire TV)
  'com.amazon.amazonvideo.livingroom', // Prime Video (Android TV)
  'com.amazon.firetv.youtube', // YouTube (Fire TV)
  'com.google.android.youtube.tv', // YouTube (Android TV)
  'com.spotify.tv.android', // Spotify (TV)
];
