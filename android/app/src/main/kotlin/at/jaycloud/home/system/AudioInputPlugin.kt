package at.jaycloud.home.system

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.sqrt

/**
 * "Audioeingang testen" (settings, System): does a signal arrive at an input, e.g. the line in
 * of a USB sound card? Only measures - the sound is never played back (that would howl) nor
 * stored, it doesn't leave [Session.capture].
 *
 * While "home_system/audio_input/events" is listened to, it sends
 * - "inputs": the inputs there are, again whenever one is plugged in or out;
 * - "running": what is really being captured (after "start" with an input's id);
 * - "levels": RMS and peak per channel in dBFS, about 20 times a second;
 * - "failed": the input can't be opened or gives nothing (any more).
 * No longer listened to, the input is released.
 */
class AudioInputPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var appContext: Context
    private var channel: MethodChannel? = null
    private var events: EventChannel? = null
    private val main = Handler(Looper.getMainLooper())

    // Main thread only.
    private var sink: EventChannel.EventSink? = null
    private var session: Session? = null

    /** The latest one, perhaps still releasing its input - the next one waits for it. */
    private var latest: Session? = null

    private val audio: AudioManager? get() = appContext.getSystemService(AudioManager::class.java)

    private val devices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) = sendInputs()

        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>?) = sendInputs()
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "home_system/audio_input").also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, "home_system/audio_input/events").also {
            it.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    sink = events
                    sendInputs()
                    try {
                        audio?.registerAudioDeviceCallback(devices, main)
                    } catch (e: Exception) {
                        Log.w(TAG, "device callback", e)
                    }
                }

                override fun onCancel(arguments: Any?) = close()
            })
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        close()
        channel?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        channel = null
        events = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> {
                start(call.argument<Int>("id") ?: -1)
                result.success(null)
            }
            "stop" -> {
                stop()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun close() {
        stop()
        sink = null
        try {
            audio?.unregisterAudioDeviceCallback(devices)
        } catch (e: Exception) {
            Log.w(TAG, "device callback", e)
        }
    }

    private fun stop() {
        session?.active = false
        session = null
    }

    private fun start(id: Int) {
        stop()
        if (sink == null) return
        if (appContext.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            sink?.success(mapOf("event" to "failed", "reason" to "permission"))
            return
        }
        val device = inputs().firstOrNull { it.id == id } ?: return sendInputs()
        session = Session(device, latest).also {
            latest = it
            it.start()
        }
    }

    private fun inputs(): List<AudioDeviceInfo> =
        try {
            audio?.getDevices(AudioManager.GET_DEVICES_INPUTS)?.filter { it.type !in INTERNAL } ?: emptyList()
        } catch (e: Exception) {
            Log.w(TAG, "inputs", e)
            emptyList()
        }

    private fun sendInputs() {
        sink?.success(mapOf("event" to "inputs", "inputs" to inputs().map(::describe)))
    }

    private fun describe(device: AudioDeviceInfo): Map<String, Any?> =
        mapOf("id" to device.id, "type" to device.type, "name" to device.productName?.toString().orEmpty())

    /** From a session's thread; what an ended one still has to say is dropped. */
    private fun send(from: Session, event: Map<String, Any?>) {
        main.post { if (session === from) sink?.success(event) }
    }

    private enum class End { STOPPED, NO_DATA, BROKEN }

    /** Captures from [device] until [active] is false; opens and releases the input itself. */
    private inner class Session(private val device: AudioDeviceInfo, private var previous: Session?) : Thread("audio-input") {
        @Volatile
        var active = true

        /** The input has delivered something - then another format won't help it. */
        private var delivered = false
        private var running: Map<String, Any?>? = null

        override fun run() {
            var reason = "open"
            try {
                previous?.join(RELEASE_MS)
                previous = null
                // Stereo first; a source or format the device refuses is skipped.
                for (channels in intArrayOf(2, 1)) for (source in sources()) {
                    if (!active) return
                    val record = open(source, channels) ?: continue
                    val end = try {
                        capture(record, source)
                    } finally {
                        release(record)
                    }
                    if (end == End.STOPPED) return
                    reason = if (end == End.NO_DATA) "noData" else "broken"
                    if (delivered) return send(this, mapOf("event" to "failed", "reason" to reason))
                }
            } catch (e: Exception) {
                Log.w(TAG, "capture", e)
            }
            if (active) send(this, mapOf("event" to "failed", "reason" to reason))
        }

        /** Unprocessed where the device has it, else the one with the least processing. */
        private fun sources(): List<Int> {
            val raw = audio?.getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED) == "true"
            return listOfNotNull(
                if (raw) MediaRecorder.AudioSource.UNPROCESSED else null,
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
            )
        }

        // Checked in start(); taken away later, Android ends the app.
        @SuppressLint("MissingPermission")
        private fun open(source: Int, channels: Int): AudioRecord? {
            val mask = if (channels == 2) AudioFormat.CHANNEL_IN_STEREO else AudioFormat.CHANNEL_IN_MONO
            var record: AudioRecord? = null
            try {
                val least = AudioRecord.getMinBufferSize(SAMPLE_RATE, mask, AudioFormat.ENCODING_PCM_16BIT)
                // A quarter of a second: a busy box doesn't lose any.
                val size = max(least, SAMPLE_RATE / 4 * channels * 2)
                record = AudioRecord.Builder()
                    .setAudioSource(source)
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setSampleRate(SAMPLE_RATE)
                            .setChannelMask(mask)
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .build(),
                    )
                    .setBufferSizeInBytes(size)
                    .build()
                record.setPreferredDevice(device)
                record.startRecording()
                if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING) return record
                Log.w(TAG, "source $source, $channels ch: doesn't start")
            } catch (e: Exception) {
                Log.w(TAG, "source $source, $channels ch", e)
            }
            release(record)
            return null
        }

        private fun release(record: AudioRecord?) {
            if (record == null) return
            try {
                record.stop()
            } catch (_: Exception) {
            }
            try {
                record.release()
            } catch (_: Exception) {
            }
        }

        /** Never blocks in the driver (READ_NON_BLOCKING), so a stuck sound card can be left. */
        private fun capture(record: AudioRecord, source: Int): End {
            val channels = record.channelCount
            val block = ShortArray(record.sampleRate / LEVELS_PER_SECOND * channels)
            var filled = 0
            var blocks = 0
            var dataAt = SystemClock.elapsedRealtime()
            while (active) {
                val n = record.read(block, filled, block.size - filled, AudioRecord.READ_NON_BLOCKING)
                if (n < 0) {
                    Log.w(TAG, "read: $n")
                    return End.BROKEN
                }
                val now = SystemClock.elapsedRealtime()
                if (n == 0) {
                    if (now - dataAt > NO_DATA_MS) return End.NO_DATA
                    sleep(5)
                    continue
                }
                dataAt = now
                filled += n
                if (filled < block.size) continue
                filled = 0
                delivered = true
                // Android may move the capture to another input or silence it at any time.
                if (blocks++ % (LEVELS_PER_SECOND / 2) == 0) sendRunning(record, source)
                send(this, levels(block, channels))
            }
            return End.STOPPED
        }

        private fun sendRunning(record: AudioRecord, source: Int) {
            val config = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) record.activeRecordingConfiguration else null
            val now = mapOf(
                "event" to "running",
                "input" to record.routedDevice?.let(::describe),
                "sampleRate" to record.sampleRate,
                "channels" to record.channelCount,
                "unprocessed" to (source == MediaRecorder.AudioSource.UNPROCESSED),
                // What the hardware gives - Android converts it to the above.
                "deviceSampleRate" to config?.format?.sampleRate,
                "deviceChannels" to config?.format?.channelCount,
                "silenced" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && config?.isClientSilenced == true),
            )
            if (now == running) return
            running = now
            send(this, now)
        }

        /** The RMS without a constant offset (cheap cards have one, it isn't a signal). */
        private fun levels(block: ShortArray, channels: Int): Map<String, Any?> {
            val rms = DoubleArray(channels)
            val peak = DoubleArray(channels)
            val frames = block.size / channels
            for (c in 0 until channels) {
                var sum = 0.0
                var squares = 0.0
                var highest = 0
                var i = c
                while (i < block.size) {
                    val v = block[i].toInt()
                    sum += v
                    squares += v.toDouble() * v
                    highest = max(highest, abs(v))
                    i += channels
                }
                val mean = sum / frames
                rms[c] = dbfs(sqrt(max(0.0, squares / frames - mean * mean)))
                peak[c] = dbfs(highest.toDouble())
            }
            return mapOf("event" to "levels", "rms" to rms, "peak" to peak)
        }

        private fun dbfs(value: Double) = if (value <= 0) SILENCE_DB else max(SILENCE_DB, 20 * log10(value / 32768.0))
    }

    companion object {
        private const val TAG = "AudioInput"
        private const val SAMPLE_RATE = 48_000
        private const val LEVELS_PER_SECOND = 20
        private const val NO_DATA_MS = 2_000L
        private const val RELEASE_MS = 3_000L
        private const val SILENCE_DB = -120.0

        /** Android's own detours, no inputs one could plug something into: phone, remote submix, echo reference. */
        private val INTERNAL = setOf(AudioDeviceInfo.TYPE_TELEPHONY, 25, 28)
    }
}
