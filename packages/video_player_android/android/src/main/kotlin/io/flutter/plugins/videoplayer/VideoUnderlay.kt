// Home Media: the video under Flutter's picture.
package io.flutter.plugins.videoplayer

import android.app.Activity
import android.util.Log
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * A plain SurfaceView behind the FlutterView (the activity's content, index 0) that a player
 * draws into - Flutter's own surface is transparent (MainActivity) and punches a hole where the
 * picture goes (the app's VideoUnderlay widget). No platform view: with one Flutter composes
 * every frame of the UI over Android's main thread (Hybrid Composition), the channel list over
 * a TV picture crawled on a TCL TV. Tunneled playback still reaches the TV's video pipeline.
 *
 * "show" {playerId, left, top, width, height} (FlutterView pixels) - places the view there and
 * attaches the player; "hide" {playerId} - detaches it (only if it is the one shown); "sdkInt" -
 * Android's API level.
 * Never throws to Dart: a failure answers false and the picture just stays away.
 */
internal class VideoUnderlay(private val players: (Long) -> VideoPlayer?) :
    MethodChannel.MethodCallHandler {
  var activity: Activity? = null
    set(value) {
      if (value !== field) {
        detach()
        (view?.parent as? FrameLayout)?.removeView(view)
        view = null
      }
      field = value
    }

  private var view: SurfaceView? = null
  private var attached = 0L

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    try {
      val id = (call.argument<Number>("playerId") ?: 0).toLong()
      when (call.method) {
        "show" ->
            result.success(
                show(
                    id,
                    call.argument<Number>("left")?.toInt() ?: 0,
                    call.argument<Number>("top")?.toInt() ?: 0,
                    call.argument<Number>("width")?.toInt() ?: 0,
                    call.argument<Number>("height")?.toInt() ?: 0))
        "hide" -> {
          if (attached == id) detach()
          result.success(null)
        }
        // Android's API level - the app's TV and films pick their picture path by it. Here
        // because this plugin is on every Flutter engine: at power-on Android starts the app's
        // media service first, whose engine runs the app before the activity adds the app's
        // own plugins (home_system/launcher) - the question went unanswered, and TV played
        // without tunneling until the app restarted.
        "sdkInt" -> result.success(android.os.Build.VERSION.SDK_INT)
        else -> result.notImplemented()
      }
    } catch (e: Exception) {
      Log.w(TAG, "video underlay", e)
      result.success(false)
    }
  }

  private fun show(id: Long, left: Int, top: Int, width: Int, height: Int): Boolean {
    val act = activity ?: return false
    val player = players(id) ?: return false
    if (width <= 0 || height <= 0) return false
    val content = act.findViewById<FrameLayout>(android.R.id.content) ?: return false
    val sv = view ?: SurfaceView(act).also { view = it }
    if (sv.parent == null) {
      content.addView(sv, 0, FrameLayout.LayoutParams(width, height))
    }
    val lp = sv.layoutParams as FrameLayout.LayoutParams
    if (lp.width != width || lp.height != height || lp.leftMargin != left || lp.topMargin != top) {
      lp.width = width
      lp.height = height
      lp.leftMargin = left
      lp.topMargin = top
      sv.layoutParams = lp
    }
    sv.visibility = View.VISIBLE
    if (attached != id) {
      if (attached != 0L) players(attached)?.exoPlayer?.clearVideoSurfaceView(sv)
      player.exoPlayer.setVideoSurfaceView(sv)
      attached = id
    }
    return true
  }

  private fun detach() {
    val sv = view
    if (attached != 0L && sv != null) players(attached)?.exoPlayer?.clearVideoSurfaceView(sv)
    attached = 0L
    sv?.visibility = View.GONE
  }

  /** The player [id] is going away - the view no longer shows it. */
  fun forget(id: Long) {
    if (attached == id) detach()
  }

  companion object {
    private const val TAG = "VideoUnderlay"
  }
}
