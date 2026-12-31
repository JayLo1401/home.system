package at.jaycloud.home.system

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.util.Log

/**
 * Runs at every start of the app's process, whoever starts it - also when only the media
 * service is started (at power-on Google TV starts it before anything else; see
 * HomeButtonService.ensureRunning and TvPlayer.prepare). Keeps the Home key's service on
 * and sets the steady volume ([SteadyVolume]) and, after power-on, the start volume ([StartVolume]).
 * Holds no data.
 */
class StartupHook : ContentProvider() {
    override fun onCreate(): Boolean {
        try {
            context?.let { HomeButtonService.ensureRunning(it) }
        } catch (e: Exception) {
            Log.w("StartupHook", "ensureRunning", e)
        }
        try {
            context?.let { SteadyVolume.start(it) }
        } catch (e: Exception) {
            Log.w("StartupHook", "SteadyVolume", e)
        }
        try {
            context?.let { StartVolume.onProcessStart(it) }
        } catch (e: Exception) {
            Log.w("StartupHook", "StartVolume", e)
        }
        return true
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
}
