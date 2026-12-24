package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import android.os.BatteryManager
import android.os.PowerManager

class SystemTelemetryTest {
    @Test
    fun calculatesAverageDeviceCpuUtilizationFromCounterDeltas() {
        val usage = calculateCpuUsagePercent(
            previousTotalTicks = 1_000,
            previousIdleTicks = 700,
            currentTotalTicks = 1_100,
            currentIdleTicks = 760,
        )

        assertEquals(40.0, usage!!, 0.001)
    }

    @Test
    fun rejectsInvalidOrUnavailableCpuCounterDeltas() {
        assertNull(calculateCpuUsagePercent(100, 70, 100, 70))
        assertNull(calculateCpuUsagePercent(100, 70, 90, 65))
        assertNull(calculateCpuUsagePercent(100, 70, 110, 125))
    }
    @Test
    fun mapsAndroidThermalStatusWithoutGuessingUnknownValues() {
        assertEquals("none", thermalStatusLabel(PowerManager.THERMAL_STATUS_NONE))
        assertEquals("moderate", thermalStatusLabel(PowerManager.THERMAL_STATUS_MODERATE))
        assertEquals("critical", thermalStatusLabel(PowerManager.THERMAL_STATUS_CRITICAL))
        assertEquals("shutdown", thermalStatusLabel(PowerManager.THERMAL_STATUS_SHUTDOWN))
        assertEquals("unknown", thermalStatusLabel(null))
        assertEquals("unknown", thermalStatusLabel(99))
    }

    @Test
    fun parsesBatteryHealthTemperatureAndVoltage() {
        val battery = parseBatteryTelemetry(
            level = 75,
            scale = 100,
            status = BatteryManager.BATTERY_STATUS_CHARGING,
            health = BatteryManager.BATTERY_HEALTH_GOOD,
            temperatureTenthsCelsius = 365,
            voltageMillivolts = 3_920,
        )

        assertEquals(75, battery.percent)
        assertEquals("charging", battery.status)
        assertEquals("good", battery.health)
        assertEquals(36.5, battery.temperatureCelsius!!, 0.001)
        assertEquals(3_920, battery.voltageMillivolts)
    }

    @Test
    fun unavailableOrImplausibleBatterySensorsRemainNull() {
        val battery = parseBatteryTelemetry(
            level = -1,
            scale = 0,
            status = -1,
            health = -1,
            temperatureTenthsCelsius = -1,
            voltageMillivolts = -1,
        )

        assertNull(battery.percent)
        assertEquals("unknown", battery.status)
        assertEquals("unknown", battery.health)
        assertNull(battery.temperatureCelsius)
        assertNull(battery.voltageMillivolts)
    }

}
