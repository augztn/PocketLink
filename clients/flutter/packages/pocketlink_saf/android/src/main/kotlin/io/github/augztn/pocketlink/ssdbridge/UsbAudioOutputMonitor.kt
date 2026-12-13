package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioAttributes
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
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
            if (Build.VERSION.SDK_INT >= 34) {
                val attributes = mediaAudioAttributes()
                removedDevices.filter { it.type in USB_TYPES }.forEach { device ->
                    runCatching { audioManager?.clearPreferredMixerAttributes(attributes, device) }
                    configuredBitPerfectDevices.remove(device.id)
                }
            }
            publish()
        }
    }
    private var started = false
    private val configuredBitPerfectDevices = mutableMapOf<Int, AudioDeviceInfo>()

    fun start() {
        if (started) return
        started = true
        audioManager?.registerAudioDeviceCallback(callback, Handler(Looper.getMainLooper()))
    }

    fun close() {
        if (!started) return
        started = false
        if (Build.VERSION.SDK_INT >= 34) {
            val attributes = mediaAudioAttributes()
            configuredBitPerfectDevices.values.forEach { device ->
                runCatching { audioManager?.clearPreferredMixerAttributes(attributes, device) }
            }
            configuredBitPerfectDevices.clear()
        }
        try { audioManager?.unregisterAudioDeviceCallback(callback) } catch (_: RuntimeException) { }
    }

    private fun mediaAudioAttributes(): AudioAttributes =
        AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .build()

    fun snapshot(): Map<String, Any?> {
        val manager = audioManager
        val outputs = try {
            manager?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)?.filter { it.isSink }.orEmpty()
        } catch (_: RuntimeException) {
            emptyList()
        }
        val mediaAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .build()
        val expectedRoute = if (Build.VERSION.SDK_INT >= 33 && manager != null) {
            runCatching { manager.getAudioDevicesForAttributes(mediaAttributes).firstOrNull() }.getOrNull()
        } else null
        val usbDevice = outputs.firstOrNull { it.type in USB_TYPES }
        val usbDescriptorDetails = readUsbDescriptorDetails(usbDevice?.productName?.toString())
        // A USB device on the bus is only a candidate on API levels where
        // Android cannot expose its media-route prediction. Never promote
        // that candidate to the selected route.
        val capabilityDevice = expectedRoute
            ?: outputs.firstOrNull { it.type in WIRED_TYPES }
            ?: outputs.firstOrNull { it.type in DIGITAL_TYPES }
            ?: outputs.firstOrNull { it.type in BLUETOOTH_TYPES }
            ?: outputs.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
        val isUsb = capabilityDevice != null && capabilityDevice.type in USB_TYPES
        // Mixer profiles belong to the selected media route, not merely to
        // any USB DAC plugged into the phone. Otherwise a connected-but-
        // unselected DAC can make the active route look bit-perfect capable.
        val selectedUsbDevice = capabilityDevice?.takeIf { it.type in USB_TYPES }
        val mixerProfiles = if (Build.VERSION.SDK_INT >= 34 && manager != null) {
            selectedUsbDevice?.let { bitPerfectProfiles(manager, it) } ?: emptyList()
        } else null
        val encodings = capabilityDevice?.encodings?.toList().orEmpty()
        val outputDevices = outputs
            .filter { isUserSelectableOutput(it.type) }
            .distinctBy { "${routeLabel(it.type)}:${displayDeviceName(it).lowercase()}" }
            .map { device ->
            mapOf(
                "id" to device.id,
                "name" to displayDeviceName(device),
                "route" to routeLabel(device.type),
                "type" to device.type,
                "isUsb" to (device.type in USB_TYPES),
                "active" to (expectedRoute?.id == device.id),
                "routeConfirmed" to (expectedRoute?.id == device.id)
            )
        }
        return mapOf(
            "outputDevices" to outputDevices,
            "connected" to (capabilityDevice != null),
            "deviceName" to (capabilityDevice?.productName?.toString()?.trim()?.takeIf { it.isNotEmpty() } ?: if (capabilityDevice == null) null else deviceTypeLabel(capabilityDevice.type)),
            "deviceType" to capabilityDevice?.type,
            "deviceId" to capabilityDevice?.id,
            "route" to capabilityDevice?.let { routeLabel(it.type) },
            "expectedDeviceName" to expectedRoute?.let { device ->
                device.productName.toString().trim().takeIf { it.isNotEmpty() } ?: deviceTypeLabel(device.type)
            },
            "expectedDeviceId" to expectedRoute?.id,
            "expectedRoute" to expectedRoute?.let { routeLabel(it.type) },
            "expectedIsUsbDac" to (expectedRoute != null && expectedRoute.type in USB_TYPES),
            "usbDacAvailable" to (usbDevice != null),
            "usbDacCandidateName" to usbDevice?.productName?.toString()?.trim()?.takeIf { it.isNotEmpty() },
            "usbDacCandidateId" to usbDevice?.id,
            "usbDescriptorDetails" to usbDescriptorDetails,
            "isUsbDac" to isUsb,
            "sampleRatesHz" to capabilityDevice?.sampleRates?.filter { it > 0 }?.distinct()?.sorted().orEmpty(),
            "encodings" to encodings.map(::encodingLabel).distinct().sorted(),
            "bitDepths" to encodings.mapNotNull(::bitDepthOf).distinct().sorted(),
            "channelCounts" to capabilityDevice?.channelCounts?.filter { it > 0 }?.distinct()?.sorted().orEmpty(),
            "bitPerfectProfiles" to mixerProfiles,
            "preferredMixerProfile" to if (Build.VERSION.SDK_INT >= 34 && manager != null && selectedUsbDevice != null) preferredMixerProfile(manager, selectedUsbDevice) else null,
            "systemMixerRateHz" to runCatching {
                AudioTrack.getNativeOutputSampleRate(AudioManager.STREAM_MUSIC).takeIf { it > 0 }
            }.getOrNull(),
            "androidApi" to Build.VERSION.SDK_INT
        )
    }

    /**
     * Reads non-sensitive USB descriptors exposed by Android. This identifies
     * the device only; it does not claim that PocketLink owns its interface or
     * has opened an isochronous audio stream.
     */
    private fun readUsbDescriptorDetails(outputName: String?): Map<String, Any?>? {
        val usbManager = appContext.getSystemService(UsbManager::class.java) ?: return null
        val audioDevices = runCatching {
            usbManager.deviceList.values.filter { candidate ->
                (0 until candidate.interfaceCount).any { index ->
                    val usbInterface = candidate.getInterface(index)
                    usbInterface.interfaceClass == UsbConstants.USB_CLASS_AUDIO &&
                        (usbInterface.interfaceSubclass == 1 || usbInterface.interfaceSubclass == 2)
                }
            }
        }.getOrDefault(emptyList())
        val device = when {
            audioDevices.isEmpty() -> null
            outputName.isNullOrBlank() && audioDevices.size == 1 -> audioDevices.single()
            else -> audioDevices.firstOrNull {
                outputName?.trim()?.let { name ->
                    it.productName?.toString()?.trim()?.equals(name, ignoreCase = true)
                } == true
            }
        } ?: return null

        val audioInterfaces = (0 until device.interfaceCount)
            .map(device::getInterface)
            .filter { it.interfaceClass == UsbConstants.USB_CLASS_AUDIO }
        val streamingInterfaces = audioInterfaces.filter { it.interfaceSubclass == 2 }
        val protocol = audioInterfaces.firstOrNull { it.interfaceSubclass == 1 }?.interfaceProtocol
        val uacVersion = when (protocol) {
            0x20 -> "2.0"
            0x30 -> "3.0"
            null -> null
            else -> "1.0"
        }
        val endpointCount = streamingInterfaces.sumOf { it.endpointCount }
        val maxPower = runCatching {
            if (device.configurationCount > 0) device.getConfiguration(0).maxPower else null
        }.getOrNull()

        return mapOf(
            "name" to device.productName?.toString()?.trim()?.takeIf { it.isNotEmpty() },
            "manufacturer" to device.manufacturerName?.toString()?.trim()?.takeIf { it.isNotEmpty() },
            "vendorId" to device.vendorId,
            "productId" to device.productId,
            "uacVersion" to uacVersion,
            "audioInterfaceCount" to audioInterfaces.size,
            "streamingInterfaceCount" to streamingInterfaces.size,
            "streamingEndpointCount" to endpointCount,
            "maxPowerMa" to maxPower
        )
    }

    private fun displayDeviceName(device: AudioDeviceInfo): String =
        if (device.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) {
            "Phone speaker"
        } else {
            device.productName?.toString()?.trim()?.takeIf { it.isNotEmpty() }
                ?: deviceTypeLabel(device.type)
        }

    private fun isUserSelectableOutput(type: Int): Boolean =
        type in USB_TYPES ||
            type in WIRED_TYPES ||
            type in DIGITAL_TYPES ||
            type in BLUETOOTH_TYPES ||
            type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER

    private fun publish() {
        if (started) onChanged(snapshot())
    }
    private fun deviceTypeLabel(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_ACCESSORY -> "USB audio output"
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Wired headphones"
        in BLUETOOTH_TYPES -> "Bluetooth audio"
        AudioDeviceInfo.TYPE_HDMI, AudioDeviceInfo.TYPE_HDMI_ARC -> "HDMI audio"
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Phone speaker"
        AudioDeviceInfo.TYPE_REMOTE_SUBMIX -> "Cast output"
        else -> "Audio output"
    }

    private fun routeLabel(type: Int): String = when (type) {
        in USB_TYPES -> "USB"
        in WIRED_TYPES -> "Wired"
        in DIGITAL_TYPES -> "Digital"
        in BLUETOOTH_TYPES -> "Bluetooth"
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Phone speaker"
        AudioDeviceInfo.TYPE_REMOTE_SUBMIX -> "Cast"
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
    private fun bitPerfectProfiles(manager: AudioManager, device: AudioDeviceInfo): List<Map<String, Any?>> =
        runCatching {
            manager.getSupportedMixerAttributes(device)
                .filter { it.mixerBehavior == AudioMixerAttributes.MIXER_BEHAVIOR_BIT_PERFECT }
                .mapNotNull { attributes ->
                    val format = attributes.format
                    val bits = bitDepthOf(format.encoding) ?: return@mapNotNull null
                    if (format.sampleRate <= 0 || format.channelCount <= 0) return@mapNotNull null
                    mapOf(
                        "sampleRateHz" to format.sampleRate,
                        "bitDepth" to bits,
                        "encoding" to encodingLabel(format.encoding),
                        "channelCount" to format.channelCount
                    )
                }
                .distinct()
                .sortedWith(compareBy<Map<String, Any?>>(
                    { it["bitDepth"] as Int },
                    { it["sampleRateHz"] as Int },
                    { it["channelCount"] as Int }
                ))
        }.getOrDefault(emptyList())

    @RequiresApi(34)
    private fun preferredMixerProfile(
        manager: AudioManager,
        device: AudioDeviceInfo
    ): Map<String, Any?>? = runCatching {
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .build()
        val preferred = manager.getPreferredMixerAttributes(attributes, device) ?: return null
        val format = preferred.format
        mapOf(
            "sampleRateHz" to format.sampleRate,
            "bitDepth" to (bitDepthOf(format.encoding) ?: 0),
            "encoding" to encodingLabel(format.encoding),
            "channelCount" to format.channelCount,
            "mixerBehavior" to preferred.mixerBehavior
        )
    }.getOrNull()

    fun setBitPerfectPreference(
        deviceId: Int,
        sampleRateHz: Int,
        requestedEncoding: String,
        channelCount: Int
    ): Map<String, Any?> {
        if (Build.VERSION.SDK_INT < 34) {
            return mapOf("success" to false, "reason" to "Android 14 or newer is required.")
        }
        val manager = audioManager
            ?: return mapOf("success" to false, "reason" to "Android audio service is unavailable.")
        val device = runCatching {
            manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                .firstOrNull { it.id == deviceId && it.isSink && it.type in USB_TYPES }
        }.getOrNull()
            ?: return mapOf("success" to false, "reason" to "The USB DAC is no longer connected.")
        return runCatching {
            val attributes = mediaAudioAttributes()
            val expectedRoute = manager.getAudioDevicesForAttributes(attributes)
            if (expectedRoute.none { it.id == device.id }) {
                return mapOf(
                    "success" to false,
                    "reason" to "Android does not currently expect media playback to route to this USB DAC."
                )
            }
            val profile = manager.getSupportedMixerAttributes(device).firstOrNull { candidate ->
                val format = candidate.format
                candidate.mixerBehavior == AudioMixerAttributes.MIXER_BEHAVIOR_BIT_PERFECT &&
                    format.sampleRate == sampleRateHz &&
                    format.channelCount == channelCount &&
                    encodingLabel(format.encoding) == requestedEncoding
            } ?: return mapOf(
                "success" to false,
                "reason" to "The DAC does not advertise a matching bit-perfect PCM profile."
            )
            val accepted = manager.setPreferredMixerAttributes(attributes, device, profile)
            val applied = manager.getPreferredMixerAttributes(attributes, device)
            if (accepted) configuredBitPerfectDevices[device.id] = device
            mapOf(
                "success" to accepted,
                "preferenceVerified" to (applied == profile),
                "reason" to if (accepted) {
                    "Android accepted the bit-perfect mixer preference. Active routing and PCM delivery are not verified."
                } else {
                    "Android rejected the bit-perfect mixer preference."
                }
            )
        }.getOrElse { error ->
            mapOf("success" to false, "reason" to (error.message ?: "Android could not configure the USB mixer."))
        }
    }

    fun clearBitPerfectPreference(deviceId: Int): Map<String, Any?> {
        if (Build.VERSION.SDK_INT < 34) {
            return mapOf("success" to false, "reason" to "Android 14 or newer is required.")
        }
        val manager = audioManager
            ?: return mapOf("success" to false, "reason" to "Android audio service is unavailable.")
        val device = runCatching {
            manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                .firstOrNull { it.id == deviceId && it.isSink && it.type in USB_TYPES }
        }.getOrNull()
            ?: return mapOf("success" to false, "reason" to "The USB DAC is no longer connected.")
        return runCatching {
            manager.clearPreferredMixerAttributes(mediaAudioAttributes(), device)
            configuredBitPerfectDevices.remove(device.id)
            mapOf("success" to true, "reason" to "Android's preferred mixer profile was cleared.")
        }.getOrElse { error ->
            mapOf("success" to false, "reason" to (error.message ?: "Could not clear the mixer preference."))
        }
    }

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
        private val BLUETOOTH_TYPES = setOf(
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            AudioDeviceInfo.TYPE_BLE_HEADSET,
            AudioDeviceInfo.TYPE_BLE_SPEAKER
        )
    }
}
