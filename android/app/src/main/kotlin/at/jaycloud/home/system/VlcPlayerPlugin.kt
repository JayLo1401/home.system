package at.jaycloud.home.system

import android.app.Activity
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.Media
import org.videolan.libvlc.MediaPlayer
import java.util.concurrent.Executors

/**
 * Films through libVLC ("home_system/vlc") - DVD images (ISO) with their menus, as VLC plays
 * them: libVLC's dvdnav reads the image the app's own stream server hands it (byte ranges), the
 * remote's D-pad and OK steer the menus ([MediaPlayer.navigate]). One film at a time.
 *
 * The picture goes into a plain SurfaceView behind the FlutterView, as TV's (video_player's
 * VideoUnderlay.kt): Flutter's surface is see-through and punches a hole where the picture is
 * (the app's VideoUnderlay widget with this channel).
 *
 * Methods: "create" {uri, dvd, start} - opens the film, plays once the picture has its place
 * ("show"); "show" {left, top, width, height} / "hide"; "play", "pause", "seekTo" {ms},
 * "navigate" {action: up/down/left/right/activate}, "menu" (the DVD's menu), "chapter" {delta},
 * "audioTracks", "selectAudio" {id}, "spuTracks", "selectSpu" {id}, "dispose".
 * Events ("home_system/vlc/events"): the state as a map - playing, buffering, ended, error,
 * time, length (ms), menu (a DVD menu shows), mainTitle (the film itself, not an extra), vout
 * (pictures shown). Never throws to Dart: a failure answers an error / false.
 *
 * Stopping waits for libVLC's threads (a read from the stream server may take a while): it
 * runs on a thread of its own, never on Android's main thread (the app would hang).
 */
class VlcPlayerPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private var channel: MethodChannel? = null
    private var events: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private var appContext: android.content.Context? = null
    private var activity: Activity? = null
    private val main = Handler(Looper.getMainLooper())

    private var player: MediaPlayer? = null
    private var playerId = 0
    private var view: SurfaceView? = null
    private var rect: IntArray? = null
    private var attached = false
    private var started = false

    /** Resume: the film's own title at this time, once the DVD runs (see [resume]). */
    private var resumeAt = 0L
    private var voutCount = 0
    private var ended = false
    private var error: String? = null
    private var buffering = false
    private var lastSent = 0L

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "home_system/vlc").also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, "home_system/vlc/events").also { it.setStreamHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        release()
        channel?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        channel = null
        events = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        detachView()
        (view?.parent as? FrameLayout)?.removeView(view)
        view = null
        activity = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "create" -> result.success(
                    create(
                        call.argument<String>("uri") ?: return result.error("ARGS", "uri missing", null),
                        call.argument<Boolean>("dvd") ?: false,
                        (call.argument<Number>("start") ?: 0).toLong(),
                    ),
                )
                "show" -> {
                    show(
                        call.argument<Number>("left")?.toInt() ?: 0,
                        call.argument<Number>("top")?.toInt() ?: 0,
                        call.argument<Number>("width")?.toInt() ?: 0,
                        call.argument<Number>("height")?.toInt() ?: 0,
                    )
                    result.success(true)
                }
                "hide" -> {
                    rect = null
                    detachView()
                    result.success(null)
                }
                "play" -> {
                    player?.play()
                    result.success(null)
                }
                "pause" -> {
                    player?.pause()
                    result.success(null)
                }
                "seekTo" -> {
                    player?.setTime((call.argument<Number>("ms") ?: 0).toLong())
                    result.success(null)
                }
                "navigate" -> {
                    val action = when (call.argument<String>("action")) {
                        "up" -> MediaPlayer.Navigate.Up
                        "down" -> MediaPlayer.Navigate.Down
                        "left" -> MediaPlayer.Navigate.Left
                        "right" -> MediaPlayer.Navigate.Right
                        else -> MediaPlayer.Navigate.Activate
                    }
                    player?.navigate(action)
                    result.success(null)
                }
                "menu" -> result.success(openMenu())
                "chapter" -> {
                    val p = player
                    if (p != null) {
                        if ((call.argument<Number>("delta") ?: 1).toInt() > 0) p.nextChapter() else p.previousChapter()
                    }
                    result.success(null)
                }
                "audioTracks" -> result.success(tracks(player?.audioTracks, player?.audioTrack))
                "selectAudio" -> result.success(player?.setAudioTrack((call.argument<Number>("id") ?: 0).toInt()) ?: false)
                "spuTracks" -> result.success(tracks(player?.spuTracks, player?.spuTrack))
                "selectSpu" -> result.success(player?.setSpuTrack((call.argument<Number>("id") ?: -1).toInt()) ?: false)
                "dispose" -> {
                    release()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Throwable) {
            Log.w(TAG, "vlc ${call.method}", e)
            result.error("VLC", e.message ?: e.toString(), null)
        }
    }

    private fun create(uri: String, dvd: Boolean, start: Long): Int {
        release()
        dvdReadSetup()
        val vlc = libVlc()
        val media = Media(vlc, Uri.parse(uri))
        try {
            media.setHWDecoderEnabled(true, false)
            // The app's stream server: the image as it is on the NAS. dvdnav probes only
            // "fast seeking" sources by itself - HTTP isn't, so it's named.
            if (dvd) media.addOption(":demux=dvdnav")
            media.addOption(":network-caching=1500")
        } catch (e: Exception) {
            Log.w(TAG, "media options", e)
        }
        val p = MediaPlayer(media)
        media.release()
        player = p
        playerId++
        resumeAt = if (start > 0) start else 0L
        voutCount = 0
        ended = false
        error = null
        buffering = false
        started = false
        val id = playerId
        p.setEventListener { event -> if (id == playerId) onEvent(event) }
        attachView()
        // No place for the picture yet: it plays anyway after a moment (the sound at least).
        main.postDelayed({ if (id == playerId) startPlaying() }, 3_000)
        Log.i(TAG, "create dvd=$dvd start=$start")
        return id
    }

    private fun libVlc(): LibVLC = shared ?: LibVLC(
        appContext!!,
        arrayListOf("--no-stats", "--no-sub-autodetect-file", "--audio-time-stretch"),
    ).also { shared = it }

    /**
     * libdvdread reads every title's CSS key at the start ("This can take a _long_ time") -
     * over the stream server seconds of seeking. Copies on the NAS are decrypted; a disc image
     * that isn't still gets its keys, title by title as it plays. libdvdcss keeps no cache.
     */
    private fun dvdReadSetup() {
        try {
            android.system.Os.setenv("DVDREAD_NOKEYS", "1", true)
            android.system.Os.setenv("DVDCSS_CACHE", "off", true)
        } catch (e: Exception) {
            Log.w(TAG, "setenv", e)
        }
    }

    private fun startPlaying() {
        val p = player ?: return
        if (started) return
        started = true
        p.play()
    }

    private fun show(left: Int, top: Int, width: Int, height: Int) {
        if (width <= 0 || height <= 0) return
        rect = intArrayOf(left, top, width, height)
        attachView()
    }

    /** The SurfaceView behind Flutter's at [rect], the player's picture in it - then it plays. */
    private fun attachView() {
        val act = activity ?: return
        val r = rect ?: return
        val p = player ?: return
        val content = act.findViewById<FrameLayout>(android.R.id.content) ?: return
        val sv = view ?: SurfaceView(act).also { view = it }
        if (sv.parent == null) content.addView(sv, 0, FrameLayout.LayoutParams(r[2], r[3]))
        val lp = sv.layoutParams as FrameLayout.LayoutParams
        if (lp.width != r[2] || lp.height != r[3] || lp.leftMargin != r[0] || lp.topMargin != r[1]) {
            lp.width = r[2]
            lp.height = r[3]
            lp.leftMargin = r[0]
            lp.topMargin = r[1]
            sv.layoutParams = lp
        }
        sv.visibility = View.VISIBLE
        val vout = p.vlcVout
        if (!attached) {
            vout.setVideoView(sv)
            vout.attachViews()
            attached = true
        }
        vout.setWindowSize(r[2], r[3])
        p.videoScale = MediaPlayer.ScaleType.SURFACE_BEST_FIT
        startPlaying()
    }

    private fun detachView() {
        try {
            if (attached) player?.vlcVout?.detachViews()
        } catch (e: Exception) {
            Log.w(TAG, "detach", e)
        }
        attached = false
        view?.visibility = View.GONE
    }

    /** The DVD's menu (the title that is one) - false without. */
    private fun openMenu(): Boolean {
        val p = player ?: return false
        val menu = p.titles?.indexOfFirst { it.isMenu } ?: -1
        if (menu < 0) return false
        p.title = menu
        return true
    }

    /** The film itself: the longest title that isn't a menu. */
    private fun mainTitle(p: MediaPlayer): Int {
        val titles = p.titles ?: return -1
        var best = -1
        for ((i, t) in titles.withIndex()) {
            if (!t.isMenu && (best < 0 || t.duration > titles[best].duration)) best = i
        }
        return best
    }

    /** Resume: straight into the film at the time it was left - past the DVD's menu. */
    private fun resume(p: MediaPlayer) {
        val at = resumeAt
        if (at <= 0) return
        val film = mainTitle(p)
        if (film < 0) return
        if (p.title != film) {
            p.title = film
            return // again at the next time change, in the film
        }
        resumeAt = 0
        p.setTime(at)
    }

    private fun tracks(list: Array<MediaPlayer.TrackDescription>?, selected: Int?): List<Map<String, Any?>> =
        list.orEmpty().map { mapOf("id" to it.id, "name" to it.name, "selected" to (it.id == selected)) }

    private fun onEvent(event: MediaPlayer.Event) {
        val p = player ?: return
        when (event.type) {
            MediaPlayer.Event.Vout -> voutCount = event.voutCount
            MediaPlayer.Event.EndReached -> ended = true
            MediaPlayer.Event.EncounteredError -> error = "VLC: error while playing"
            MediaPlayer.Event.Buffering -> buffering = event.buffering < 100f
            MediaPlayer.Event.Playing -> {
                ended = false
                buffering = false
            }
            MediaPlayer.Event.TimeChanged -> {
                if (resumeAt > 0) resume(p)
                // A few times a second is plenty.
                val now = android.os.SystemClock.elapsedRealtime()
                if (now - lastSent < 250) return
            }
            MediaPlayer.Event.PositionChanged -> return
        }
        send(p)
    }

    private fun send(p: MediaPlayer) {
        val out = sink ?: return
        lastSent = android.os.SystemClock.elapsedRealtime()
        try {
            val titles = p.titles
            val title = p.title
            val menu = titles?.getOrNull(title)?.isMenu == true
            val film = mainTitle(p)
            out.success(
                mapOf(
                    "playing" to p.isPlaying,
                    "buffering" to buffering,
                    "ended" to ended,
                    "error" to error,
                    "time" to p.time,
                    "length" to p.length,
                    "menu" to menu,
                    "mainTitle" to (film < 0 || title == film),
                    "vout" to voutCount,
                ),
            )
        } catch (e: Exception) {
            Log.w(TAG, "event", e)
        }
    }

    private fun release() {
        main.removeCallbacksAndMessages(null)
        detachView()
        val p = player ?: return
        player = null
        playerId++
        try {
            p.setEventListener(null)
        } catch (e: Exception) {
            Log.w(TAG, "release", e)
        }
        // stop() joins libVLC's input thread - it may sit in a read for seconds.
        stopper.execute {
            try {
                p.stop()
                p.release()
                Log.i(TAG, "released")
            } catch (e: Throwable) {
                Log.w(TAG, "release", e)
            }
        }
    }

    companion object {
        private const val TAG = "VlcPlayer"

        /** libVLC itself, kept for the next film (it takes a moment to start). */
        private var shared: LibVLC? = null

        /** Stops and frees players off the main thread, one after the other. */
        private val stopper = Executors.newSingleThreadExecutor { r -> Thread(r, "vlc-release") }
    }
}
