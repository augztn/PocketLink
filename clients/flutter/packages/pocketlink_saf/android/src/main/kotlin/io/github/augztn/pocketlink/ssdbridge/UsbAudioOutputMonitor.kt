package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioMixerAttributes
import android.media.AudioTrack
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.RequiresApi

/**
 * Reports Android's currently connected audio outputs and the formats they
 * advertise. This is capability discovery only; it does not claim that the
 * active player is using a direct or bit-perfect transport.
 */
internal class UsbAudioOutputMonitor(
    context: Context,
    private val onChanged: (Map<String, Any?>) -> Unit
) {
    private val appContext = context.applicationContext
    private val audioManager = appContext.getSystemService(AudioManager::class.java)
    private val callback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) = publish()
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) = publish()
    }
    private var started = false

    fun start() {
        if (started) return
        started = true
        audioManager?.registerAudioDeviceCallback(callback, Handler(Looper.getMainLooper()))
    }

    fun close() {
        if (!started) return
        started = false
        try { audioManager?.unregisterAudioDeviceCallback(callback) } catch (_: RuntimeException) { }
    }

    fun snapshot(): Map<String, Any?> {
        val manager = audioManager
        val outputs = try {
            manager?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)?.filter { it.isSink }.orEmpty()
        } catch (_: RuntimeException) {
            emptyList()
        }
        val preferred = outputs.firstOrNull { it.type in USB_TYPES }
            ?: outputs.firstOrNull { it.type in WIRED_TYPES }
            ?: outputs.firstOrNull { it.type in DIGITAL_TYPES }
            ?: outputs.firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP || it.type == AudioDeviceInfo.TYPE_BLE_HEADSET }
            ?: outputs.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
        val isUsb = preferred != null && preferred.type in USB_TYPES
        val mixerProfiles = if (Build.VERSION.SDK_INT >= 34 && manager != null && preferred != null && isUsb) {
            bitPerfectProfiles(manager, preferred)
        } else null
        val encodings = preferred?.encodings?.toList().orEmpty()
        return mapOf(
            "connected" to (preferred != null),
            "deviceName" to (preferred?.productName?.toString()?.trim()?.takeIf { it.isNotEmpty() } ?: if (preferred == null) null else deviceTypeLabel(preferred.type)),
            "deviceType" to preferred?.type,
            "route" to preferred?.let { routeLabel(it.type) },
            "isUsbDac" to isUsb,
            "sampleRatesHz" to preferred?.sampleRates?.filter { it > 0 }?.distinct()?.sorted().orEmpty(),
            "encodings" to encodings.map(::encodingLabel).distinct().sorted(),
            "bitDepths" to encodings.mapNotNull(::bitDepthOf).distinct().sorted(),
            "channelCounts" to preferred?.channelCounts?.filter { it > 0 }?.distinct()?.sorted().orEmpty(),
            "bitPerfectProfiles" to mixerProfiles?.map { mapOf("sampleRateHz" to it.first, "bitDepth" to it.second) },
            "systemMixerRateHz" to runCatching {
                AudioTrack.getNativeOutputSampleRate(AudioManager.STREAM_MUSIC).takeIf { it > 0 }
            }.getOrNull(),
            "androidApi" to Build.VERSION.SDK_INT
        )
    }

    private fun publish() {
        if (started) onChanged(snapshot())
    }

    private fun deviceTypeLabel(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_ACCESSORY -> "USB audio output"
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Wired headphones"
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET -> "Bluetooth audio"
        AudioDeviceInfo.TYPE_HDMI, AudioDeviceInfo.TYPE_HDMI_ARC -> "HDMI audio"
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Built-in speaker"
        else -> "Audio output"
    }

    private fun routeLabel(type: Int): String = when (type) {
        in USB_TYPES -> "USB"
        in WIRED_TYPES -> "Wired"
        in DIGITAL_TYPES -> "Digital"
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET -> "Bluetooth"
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Phone speaker"
        else -> "Other"
    }

    private fun encodingLabel(encoding: Int): String = when (encoding) {
        AudioFormat.ENCODING_PCM_8BIT -> "8-bit PCM"
        AudioFormat.ENCODING_PCM_16BIT -> "16-bit PCM"
        AudioFormat.ENCODING_PCM_24BIT_PACKED -> "24-bit packed PCM"
        AudioFormat.ENCODING_PCM_32BIT -> "32-bit PCM"
        AudioFormat.ENCODING_PCM_FLOAT -> "32-bit float PCM"
        else -> "Encoding $encoding"
    }

    private fun bitDepthOf(encoding: Int): Int? = when (encoding) {
        AudioFormat.ENCODING_PCM_8BIT -> 8
        AudioFormat.ENCODING_PCM_16BIT -> 16
        AudioFormat.ENCODING_PCM_24BIT_PACKED -> 24
        AudioFormat.ENCODING_PCM_32BIT -> 32
        else -> null
    }

    @RequiresApi(34)
    private fun bitPerfectProfiles(manager: AudioManager, device: AudioDeviceInfo): List<Pair<Int, Int>> =
        runCatching {
            manager.getSupportedMixerAttributes(device)
                .filter { it.mixerBehavior == AudioMixerAttributes.MIXER_BEHAVIOR_BIT_PERFECT }
                .mapNotNull { attributes ->
                    val bits = bitDepthOf(attributes.format.encoding) ?: return@mapNotNull null
                    val rate = attributes.format.sampleRate
                    if (rate > 0) rate to bits else null
                }
                .distinct()
                .sortedWith(compareBy<Pair<Int, Int>>({ it.second }, { it.first }))
        }.getOrDefault(emptyList())

    companion object {
        private val USB_TYPES = setOf(
            AudioDeviceInfo.TYPE_USB_DEVICE,
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_USB_ACCESSORY
        )
        private val WIRED_TYPES = setOf(
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_LINE_ANALOG,
            AudioDeviceInfo.TYPE_AUX_LINE
        )
        private val DIGITAL_TYPES = setOf(
            AudioDeviceInfo.TYPE_LINE_DIGITAL,
            AudioDeviceInfo.TYPE_HDMI,
            AudioDeviceInfo.TYPE_HDMI_ARC
        )
    }
}
