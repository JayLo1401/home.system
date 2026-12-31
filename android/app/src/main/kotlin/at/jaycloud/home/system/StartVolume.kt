package at.jaycloud.home.system

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * "Startlautstärke" (settings, System): the media volume set once when Home System starts,
 * before anything plays - after the device was switched on ([onProcessStart]) and after the
 * user had ended the app ([onOpened]).
 *
 * Never in between: the Home key, a change of apps, an update, or a start after Android itself
 * had ended the app in the background leave the volume as it is.
 *
 * Off by default. Never throws.
 */
object StartVolume {
    private const val TAG = "StartVolume"
    private const val PREFS = "home_system_audio"
    private const val KEY_ENABLED = "start_volume"
    private const val KEY_PERCENT = "start_volume_percent"
    /** The boot the volume was last set for (see [bootId]). */
    private const val KEY_BOOT = "start_volume_boot"
    /** The user ended the app in its settings. */
    private const val KEY_QUIT = "start_volume_quit"

    /** The start waits this long at most for the volume (normally a few ms). */
    private const val WAIT_MS = 1_000L
    /** After power-on: how long Android's own late changes and new outputs are watched. */
    private const val RESTORE_MS = 10_000L
    private const val OUTPUTS_MS = 120_000L
    private const val STEP_MS = 500L

    /** This process has had its start: whatever opens the app from now on is no new one. */
    private var started = false

    /** From [StartupHook], at every start of the app's process: the first one after power-on. */
    fun onProcessStart(context: Context) {
        val prefs = prefs(context)
        if (!prefs.getBoolean(KEY_ENABLED, false)) return
        val boot = bootId(context) ?: return
        if (boot == prefs.getString(KEY_BOOT, null)) return
        started = true
        prefs.edit().putString(KEY_BOOT, boot).remove(KEY_QUIT).apply()
        set(context, afterBoot = true)
    }

    /**
     * From MainActivity.onCreate, before Flutter runs. [asSwitch]: opened by the Home or Guide
     * key, that's a change of apps - never sets the volume.
     */
    fun onOpened(context: Context, asSwitch: Boolean) {
        try {
            if (started) return
            started = true
            val prefs = prefs(context)
            val quit = prefs.getBoolean(KEY_QUIT, false)
            if (quit) prefs.edit().remove(KEY_QUIT).apply()
            if (asSwitch || !prefs.getBoolean(KEY_ENABLED, false)) return
            if (quit || stoppedByUser(context)) set(context, afterBoot = false)
        } catch (e: Exception) {
            Log.w(TAG, "opened", e)
        }
    }

    /** "Programm beenden" in the settings - the process ends right after. */
    fun onQuit(context: Context) {
        // commit: apply() might not be written before the process is gone.
        prefs(context).edit().putBoolean(KEY_QUIT, true).commit()
    }

    /** Switched on, it counts from the next start - the volume doesn't jump now. */
    fun configure(context: Context, on: Boolean, percent: Int) {
        val prefs = prefs(context)
        val edit = prefs.edit().putBoolean(KEY_ENABLED, on).putInt(KEY_PERCENT, percent.coerceIn(0, 100))
        if (on && !prefs.getBoolean(KEY_ENABLED, false)) edit.putString(KEY_BOOT, bootId(context)).remove(KEY_QUIT)
        edit.apply()
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /**
     * Names the running boot. Not by the clock (boxes start with a wrong one); BOOT_COUNT only
     * where the kernel's id can't be read - it may be counted up after the app's start.
     */
    private fun bootId(context: Context): String? =
        try {
            File("/proc/sys/kernel/random/boot_id").readText().trim().ifEmpty { null }
        } catch (_: Exception) {
            null
        } ?: Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)
            .takeIf { it >= 0 }?.toString()

    /** The app's last process was stopped by the user: "Stopp erzwingen" or swiped away (Android 11 on). */
    private fun stoppedByUser(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        val manager = context.getSystemService(ActivityManager::class.java) ?: return false
        // The browser's own processes are listed too.
        val last = manager.getHistoricalProcessExitReasons(null, 0, 0)
            .firstOrNull { it.processName == context.packageName } ?: return false
        // Before Android 14 an update counts as "by the user" as well.
        return last.reason == ApplicationExitInfo.REASON_USER_REQUESTED &&
            last.description?.contains("installPackage") != true
    }

    /** On its own thread (the audio service can be slow right after power-on), waited for briefly. */
    private fun set(context: Context, afterBoot: Boolean) {
        val percent = prefs(context).getInt(KEY_PERCENT, -1)
        val audio = context.getSystemService(AudioManager::class.java)
        if (percent < 0 || audio == null) return
        val thread = HandlerThread("start-volume").apply { start() }
        val handler = Handler(thread.looper)
        val first = CountDownLatch(1)
        handler.post {
            val run = Run(audio, percent)
            run.step()
            first.countDown()
            if (afterBoot) run.watch(handler) { thread.quitSafely() } else thread.quitSafely()
        }
        first.await(WAIT_MS, TimeUnit.MILLISECONDS)
    }

    private class Run(private val audio: AudioManager, private val percent: Int) {
        /** The outputs already set (HDMI, a USB sound card ...) and their volume before. */
        private val before = mutableMapOf<Int, Int>()
        private val startedAt = SystemClock.elapsedRealtime()

        private fun age() = SystemClock.elapsedRealtime() - startedAt

        /**
         * Android keeps a volume for every output, so one that's only there later gets the
         * start volume too. And at power-on it may read its stored volumes once more after
         * they were set here: the old one is back then. What the user sets stays.
         */
        fun step() {
            try {
                val output = output()
                val now = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
                val old = before[output]
                val restored = old != null && now == old && age() < RESTORE_MS
                if (old != null && !restored) return
                before[output] = now
                val step = DisplayPlugin.volumeStep(audio, percent)
                if (now == step) return
                audio.setStreamVolume(AudioManager.STREAM_MUSIC, step, 0)
                Log.i(TAG, "output $output: $now -> $step")
            } catch (e: Exception) {
                Log.w(TAG, "can't set the volume", e)
            }
        }

        /** After power-on, see [step]. */
        fun watch(handler: Handler, done: () -> Unit) {
            val callback = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) {
                    step()
                    // The sound may move over a moment later.
                    handler.postDelayed(::step, STEP_MS)
                }
            }
            try {
                audio.registerAudioDeviceCallback(callback, handler)
            } catch (e: Exception) {
                Log.w(TAG, "outputs", e)
            }
            for (at in STEP_MS..RESTORE_MS step STEP_MS) handler.postDelayed(::step, at)
            handler.postDelayed({
                runCatching { audio.unregisterAudioDeviceCallback(callback) }
                done()
            }, OUTPUTS_MS)
        }

        /** The output media plays on now (AudioDeviceInfo.TYPE_...). */
        private fun output(): Int {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val media = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build()
                return audio.getAudioDevicesForAttributes(media).firstOrNull()?.type ?: 0
            }
            // Not to be asked before Android 13: the one Android prefers among those present.
            val present = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type }
            return PREFERRED.firstOrNull { it in present } ?: 0
        }
    }

    private val PREFERRED = listOf(
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_HDMI,
    )
}
