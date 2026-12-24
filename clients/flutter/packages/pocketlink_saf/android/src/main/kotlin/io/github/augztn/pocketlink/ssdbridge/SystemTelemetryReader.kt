package io.github.augztn.pocketlink.ssdbridge

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.PowerManager
import android.os.Build
import android.os.Environment
import android.os.StatFs
import org.json.JSONObject
import java.io.File

/**
 * Reads a lightweight, point-in-time snapshot of public Android system metrics.
 * CPU utilization is derived from deltas between /proc/stat samples; the first
 * request intentionally reports "sampling" rather than guessing a percentage.
 */
internal class SystemTelemetryReader(private val context: Context) {
    private data class CpuSample(val totalTicks: Long, val idleTicks: Long)
    private var previousCpuSample: CpuSample? = null

    @Synchronized
    private fun cpuUsage(): Pair<Double?, String> {
        val current = readCpuSample() ?: return null to "unavailable"
        val previous = previousCpuSample
        previousCpuSample = current
        if (previous == null) return null to "sampling"

        val usage = calculateCpuUsagePercent(
            previous.totalTicks, previous.idleTicks,
            current.totalTicks, current.idleTicks,
        ) ?: return null to "sampling"
        return usage to "available"
    }

    private fun readCpuSample(): CpuSample? = runCatching {
        val line = File("/proc/stat").bufferedReader().use { it.readLine() }
            ?: return@runCatching null
        val fields = line.trim().split(Regex("\\s+"))
        if (fields.firstOrNull() != "cpu") return@runCatching null
        // Linux includes guest and guest_nice in user/nice already. Do not
        // add those trailing counters again or CPU utilization is understated.
        val ticks = fields.drop(1).take(8).mapNotNull { it.toLongOrNull() }
        if (ticks.size < 4) return@runCatching null
        CpuSample(
            totalTicks = ticks.sum(),
            idleTicks = ticks[3] + (ticks.getOrNull(4) ?: 0L),
        )
    }.getOrNull()

    fun snapshot(): JSONObject {
        val (cpuPercent, cpuStatus) = cpuUsage()
        val memory = readMemory()
        val storage = readStorage()
        val battery = readBattery()

        val cpuModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Build.SOC_MODEL.takeIf { it.isNotBlank() }
        } else null

        return JSONObject()
            .put("sampled_at_ms", System.currentTimeMillis())
            .put("device", JSONObject()
                .put("manufacturer", Build.MANUFACTURER)
                .put("model", Build.MODEL)
                .put("device", Build.DEVICE)
                .put("android_version", Build.VERSION.RELEASE)
                .put("sdk", Build.VERSION.SDK_INT))
            .put("cpu", JSONObject()
                .put("model", cpuModel ?: Build.HARDWARE.takeIf { it.isNotBlank() } ?: JSONObject.NULL)
                .put("cores", Runtime.getRuntime().availableProcessors())
                .put("usage_percent", cpuPercent ?: JSONObject.NULL)
                .put("usage_status", cpuStatus))
            .put("memory", JSONObject()
                .put("total_bytes", memory?.first ?: JSONObject.NULL)
                .put("used_bytes", memory?.second ?: JSONObject.NULL)
                .put("available_bytes", memory?.third ?: JSONObject.NULL)
                .put("usage_percent", memory?.fourth ?: JSONObject.NULL))
            .put("storage", JSONObject()
                .put("total_bytes", storage?.first ?: JSONObject.NULL)
                .put("used_bytes", storage?.second ?: JSONObject.NULL)
                .put("available_bytes", storage?.third ?: JSONObject.NULL)
                .put("usage_percent", storage?.fourth ?: JSONObject.NULL))
            .put("battery", JSONObject()
                .put("percent", battery.percent ?: JSONObject.NULL)
                .put("status", battery.status)
                .put("health", battery.health)
                .put("temperature_celsius", battery.temperatureCelsius ?: JSONObject.NULL)
                .put("voltage_millivolts", battery.voltageMillivolts ?: JSONObject.NULL))
            .put("thermal", JSONObject()
                .put("status", readThermalStatus()))
    }

    private fun readMemory(): Quadruple<Long, Long, Long, Double>? = runCatching {
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val info = ActivityManager.MemoryInfo().also { manager.getMemoryInfo(it) }
        val total = info.totalMem.takeIf { it > 0L } ?: return@runCatching null
        val available = info.availMem.coerceIn(0L, total)
        val used = total - available
        Quadruple(total, used, available, used.toDouble() * 100.0 / total)
    }.getOrNull()

    private fun readStorage(): Quadruple<Long, Long, Long, Double>? = runCatching {
        val stats = StatFs(Environment.getExternalStorageDirectory().absolutePath)
        val total = stats.totalBytes.takeIf { it > 0L } ?: return@runCatching null
        val available = stats.availableBytes.coerceIn(0L, total)
        val used = total - available
        Quadruple(total, used, available, used.toDouble() * 100.0 / total)
    }.getOrNull()

    private fun readThermalStatus(): String {
        val manager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            ?: return "unknown"
        return thermalStatusLabel(runCatching { manager.currentThermalStatus }.getOrNull())
    }

    private fun readBattery(): BatteryTelemetry {
        val intent = try {
            context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        } catch (_: Exception) {
            null
        } ?: return BatteryTelemetry(null, "unknown", "unknown", null, null)

        return parseBatteryTelemetry(
            level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1),
            scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1),
            status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1),
            health = intent.getIntExtra(BatteryManager.EXTRA_HEALTH, -1),
            temperatureTenthsCelsius = intent.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, -1),
            voltageMillivolts = intent.getIntExtra(BatteryManager.EXTRA_VOLTAGE, -1),
        )
    }

    private data class Quadruple<A, B, C, D>(
        val first: A,
        val second: B,
        val third: C,
        val fourth: D,
    )
}



internal fun thermalStatusLabel(status: Int?): String = when (status) {
    PowerManager.THERMAL_STATUS_NONE -> "none"
    PowerManager.THERMAL_STATUS_LIGHT -> "light"
    PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
    PowerManager.THERMAL_STATUS_SEVERE -> "severe"
    PowerManager.THERMAL_STATUS_CRITICAL -> "critical"
    PowerManager.THERMAL_STATUS_EMERGENCY -> "emergency"
    PowerManager.THERMAL_STATUS_SHUTDOWN -> "shutdown"
    else -> "unknown"
}

internal data class BatteryTelemetry(
    val percent: Int?,
    val status: String,
    val health: String,
    val temperatureCelsius: Double?,
    val voltageMillivolts: Int?,
)

internal fun parseBatteryTelemetry(
    level: Int,
    scale: Int,
    status: Int,
    health: Int,
    temperatureTenthsCelsius: Int,
    voltageMillivolts: Int,
): BatteryTelemetry {
    val percent = if (level >= 0 && scale > 0) {
        (level * 100.0 / scale).toInt().coerceIn(0, 100)
    } else null
    val state = when (status) {
        BatteryManager.BATTERY_STATUS_CHARGING -> "charging"
        BatteryManager.BATTERY_STATUS_DISCHARGING,
        BatteryManager.BATTERY_STATUS_NOT_CHARGING,
        BatteryManager.BATTERY_STATUS_FULL -> "not_charging"
        else -> "unknown"
    }
    val healthLabel = when (health) {
        BatteryManager.BATTERY_HEALTH_GOOD -> "good"
        BatteryManager.BATTERY_HEALTH_OVERHEAT -> "overheat"
        BatteryManager.BATTERY_HEALTH_DEAD -> "dead"
        BatteryManager.BATTERY_HEALTH_OVER_VOLTAGE -> "over_voltage"
        BatteryManager.BATTERY_HEALTH_UNSPECIFIED_FAILURE -> "failure"
        BatteryManager.BATTERY_HEALTH_COLD -> "cold"
        else -> "unknown"
    }
    // Android reports tenths of a degree Celsius. Reject sentinel and implausible
    // readings instead of displaying fabricated zeroes or corrupt sensor values.
    val temperature = temperatureTenthsCelsius
        .takeIf { it != -1 && it in -400..1_000 }
        ?.div(10.0)
    val voltage = voltageMillivolts.takeIf { it in 1..10_000 }
    return BatteryTelemetry(percent, state, healthLabel, temperature, voltage)
}

internal fun calculateCpuUsagePercent(
    previousTotalTicks: Long,
    previousIdleTicks: Long,
    currentTotalTicks: Long,
    currentIdleTicks: Long,
): Double? {
    val totalDelta = currentTotalTicks - previousTotalTicks
    val idleDelta = currentIdleTicks - previousIdleTicks
    if (totalDelta <= 0L || idleDelta < 0L || idleDelta > totalDelta) return null
    return ((totalDelta - idleDelta).toDouble() * 100.0 / totalDelta)
        .coerceIn(0.0, 100.0)
}
