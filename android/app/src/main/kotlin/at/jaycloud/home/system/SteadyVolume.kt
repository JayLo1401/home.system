package at.jaycloud.home.system

import android.content.Context
import android.media.AudioManager
import android.util.Log

/**
 * "Gleichbleibende Lautstärke" (settings, System): the Dolby mixer's "line mode" from the start.
 *
 * Some boxes (seen on Xiaomi's TV box, Amlogic audio) start in the mixer's louder "RF mode";
 * the first system sound of any app - a step in Android's settings is enough - makes the audio
 * driver set the mixer up again, now in line mode: from then on everything is clearly quieter
 * at the same volume step, until the next restart. With line mode set right away nothing
 * changes later. Devices without this mixer ignore the parameter.
 *
 * Off by default. Switched off again, the device's own mode is back after its next restart -
 * not at once, that would suddenly be louder. Never throws.
 */
object SteadyVolume {
    private const val TAG = "SteadyVolume"
    private const val PREFS = "home_system_audio"
    private const val KEY_ENABLED = "steady_volume"
    private const val LINE_MODE = "hal_param_enable_drc_rf_mode=0"

    /** From [StartupHook], at every start of the app's process. */
    fun start(context: Context) {
        if (prefs(context).getBoolean(KEY_ENABLED, false)) apply(context)
    }

    fun setEnabled(context: Context, on: Boolean) {
        val changed = prefs(context).getBoolean(KEY_ENABLED, false) != on
        if (!changed) return
        prefs(context).edit().putBoolean(KEY_ENABLED, on).apply()
        if (on) apply(context)
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Not on the main thread: the audio service can be slow right after power-on. */
    private fun apply(context: Context) {
        Thread {
            try {
                (context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager)?.setParameters(LINE_MODE)
            } catch (e: Exception) {
                Log.w(TAG, "line mode", e)
            }
        }.start()
    }
}
