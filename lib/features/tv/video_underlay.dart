import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Android: the picture of video_player's player [playerId] in a SurfaceView under Flutter's
/// (video_player_android's VideoUnderlay.kt) - this punches a see-through hole where it goes and
/// tells Android the place. Instead of a platform view, which made Flutter compose every frame
/// of the UI over Android's main thread (the channel list over a TV picture crawled).
class VideoUnderlay extends LeafRenderObjectWidget {
  const VideoUnderlay({super.key, required this.playerId});

  final int playerId;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderVideoUnderlay(playerId, View.of(context).devicePixelRatio);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderVideoUnderlay)
      ..playerId = playerId
      ..pixelRatio = View.of(context).devicePixelRatio;
  }
}

class _RenderVideoUnderlay extends RenderBox {
  _RenderVideoUnderlay(this._playerId, this.pixelRatio);

  static const _channel = MethodChannel('home_system/video_underlay');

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
      final topLeft = localToGlobal(Offset.zero) * pixelRatio;
      final rect = Rect.fromLTWH(
        topLeft.dx.roundToDouble(),
        topLeft.dy.roundToDouble(),
        (size.width * pixelRatio).roundToDouble(),
        (size.height * pixelRatio).roundToDouble(),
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

  static void _invoke(String method, Map<String, Object> args) {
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
