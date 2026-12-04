import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Android: the picture of video_player's player [playerId] in a SurfaceView under Flutter's
/// (video_player_android's VideoUnderlay.kt) - this punches a see-through hole where it goes and
/// tells Android the place. Instead of a platform view, which made Flutter compose every frame
/// of the UI over Android's main thread (the channel list over a TV picture crawled).
/// [channel]: whose picture - video_player's, or libVLC's for DVD images (VlcPlayerPlugin.kt).
class VideoUnderlay extends LeafRenderObjectWidget {
  const VideoUnderlay({super.key, required this.playerId, this.channel = videoPlayerChannel});

  /// video_player_android's VideoUnderlay.kt.
  static const videoPlayerChannel = 'home_system/video_underlay';

  final int playerId;
  final String channel;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderVideoUnderlay(playerId, View.of(context).devicePixelRatio, MethodChannel(channel));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderVideoUnderlay)
      ..playerId = playerId
      ..pixelRatio = View.of(context).devicePixelRatio;
  }
}

class _RenderVideoUnderlay extends RenderBox {
  _RenderVideoUnderlay(this._playerId, this.pixelRatio, this._channel);

  final MethodChannel _channel;

  int _playerId;
  double pixelRatio;
  Rect? _sent;
  bool _scheduled = false;

  set playerId(int value) {
    if (value == _playerId) return;
    _hide();
    _playerId = value;
    _sent = null;
    markNeedsPaint();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool get alwaysNeedsCompositing => false;

  @override
  void paint(PaintingContext context, Offset offset) {
    // See-through: the picture under Flutter's surface shows here.
    context.canvas.drawRect(offset & size, Paint()..blendMode = BlendMode.clear);
    _schedulePlace();
  }

  /// After the frame: where this ended up on the screen, sent once it changed.
  void _schedulePlace() {
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!attached || !hasSize) return;
      // Through every transform up to the screen - the app's UI size setting scales the
      // whole UI (app.dart's _UiScaleWrapper): the place's own size alone is too big then.
      final onScreen = MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size);
      final rect = Rect.fromLTRB(
        (onScreen.left * pixelRatio).roundToDouble(),
        (onScreen.top * pixelRatio).roundToDouble(),
        (onScreen.right * pixelRatio).roundToDouble(),
        (onScreen.bottom * pixelRatio).roundToDouble(),
      );
      if (rect == _sent) return;
      _sent = rect;
      _invoke('show', {
        'playerId': _playerId,
        'left': rect.left.toInt(),
        'top': rect.top.toInt(),
        'width': rect.width.toInt(),
        'height': rect.height.toInt(),
      });
    });
  }

  void _hide() {
    if (_sent == null) return;
    _sent = null;
    _invoke('hide', {'playerId': _playerId});
  }

  void _invoke(String method, Map<String, Object> args) {
    _channel.invokeMethod<Object?>(method, args).catchError((Object e) {
      debugPrint('Video underlay $method: $e');
      return null;
    });
  }

  @override
  void detach() {
    _hide();
    super.detach();
  }
}
