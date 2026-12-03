package at.jaycloud.home.system

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.tv.TvContract
import android.media.tv.TvInputInfo
import android.media.tv.TvInputManager
import android.util.Log

/**
 * The TV set's own inputs (HDMI, AV ...) for the launcher's tiles: Android's TvInputManager lists
 * them on a TV with Google TV / Android TV inside (TCL: com.tcl.tvinput/.TvPassThroughService/HW17
 * = HDMI 3), the TV's own TV app shows one through a passthrough "channel" (VIEW
 * content://android.media.tv/passthrough/<id>), and com.android.tv.action.VIEW_INPUTS opens its
 * input popup. Boxes and sticks have none - an empty list there. Never throws.
 */
object TvInputs {
    private const val TAG = "TvInputs"
    private const val ACTION_VIEW_INPUTS = "com.android.tv.action.VIEW_INPUTS"

    /** Passthrough inputs (HDMI, AV ...) the TV doesn't hide - id, label, kind, connected. */
    fun list(context: Context): List<Map<String, Any>> = try {
        val manager = context.getSystemService(Context.TV_INPUT_SERVICE) as? TvInputManager
        manager?.tvInputList.orEmpty()
            .filter { it.isPassthroughInput && !isHidden(it, context) }
            .map { info ->
                mapOf(
                    "id" to info.id,
                    "label" to label(info, context),
                    "kind" to kind(info.type),
                    "connected" to connected(manager!!, info.id),
                )
            }
            .sortedBy { (it["label"] as String).lowercase() }
    } catch (e: Exception) {
        Log.w(TAG, "can't list the TV's inputs", e)
        emptyList()
    }

    fun hasPicker(context: Context): Boolean = try {
        context.packageManager.resolveActivity(Intent(ACTION_VIEW_INPUTS), PackageManager.MATCH_DEFAULT_ONLY) != null
    } catch (e: Exception) {
        false
    }

    /** The TV's own TV app shows input [id]. */
    fun open(context: Context, id: String): Boolean = start(
        context,
        Intent(Intent.ACTION_VIEW, TvContract.buildChannelUriForPassthroughInput(id)),
    )

    fun openPicker(context: Context): Boolean = start(context, Intent(ACTION_VIEW_INPUTS))

    private fun start(context: Context, intent: Intent): Boolean = try {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (e: Exception) {
        Log.w(TAG, "can't start $intent", e)
        false
    }

    private fun isHidden(info: TvInputInfo, context: Context): Boolean = try {
        info.isHidden(context)
    } catch (e: Exception) {
        false
    }

    /** The name the user gave it in the TV's settings, else the TV's own ("HDMI 3"). */
    private fun label(info: TvInputInfo, context: Context): String {
        val custom = try {
            info.loadCustomLabel(context)?.toString()
        } catch (e: Exception) {
            null
        }
        if (!custom.isNullOrBlank()) return custom
        return try {
            info.loadLabel(context)?.toString()
        } catch (e: Exception) {
            null
        }?.takeIf { it.isNotBlank() } ?: info.id
    }

    private fun connected(manager: TvInputManager, id: String): Boolean = try {
        manager.getInputState(id) != TvInputManager.INPUT_STATE_DISCONNECTED
    } catch (e: Exception) {
        true
    }

    private fun kind(type: Int): String = when (type) {
        TvInputInfo.TYPE_HDMI -> "hdmi"
        TvInputInfo.TYPE_COMPOSITE -> "composite"
        TvInputInfo.TYPE_COMPONENT -> "component"
        TvInputInfo.TYPE_SCART -> "scart"
        TvInputInfo.TYPE_VGA -> "vga"
        TvInputInfo.TYPE_SVIDEO -> "svideo"
        TvInputInfo.TYPE_DVI -> "dvi"
        TvInputInfo.TYPE_DISPLAY_PORT -> "displayport"
        else -> "other"
    }
}
