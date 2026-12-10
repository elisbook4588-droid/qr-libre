package co.asssie.qrlibre.data

import org.junit.Assert.*
import org.junit.Test

class EnvaxSyncContractTest {
    @Test fun legacyKeysMapToStableUuid() {
        val key = "b".repeat(64)
        val uuid = envaxObservationRpcKey(key)!!
        assertTrue(isEnvaxUuid(uuid))
        assertEquals(uuid, envaxObservationRpcKey(key))
        assertEquals(uuid, envaxObservationRpcKey(uuid))
        assertNotEquals(uuid, envaxObservationRpcKey("c".repeat(64)))
        assertNull(envaxObservationRpcKey("invalid"))
    }
    @Test fun nonfinancialNotificationsStayLocal() {
        val base = NotificationObservation("Nequi", "com.nequi.MobileApp", "in", 250000L, "COP", null, 10L, "a".repeat(64), "b".repeat(64))
        assertTrue(isRemoteFinancialObservation(base))
        assertFalse(isRemoteFinancialObservation(base.copy(amountMinor = null, currency = null)))
        assertFalse(isRemoteFinancialObservation(base.copy(amountMinor = 0)))
        assertFalse(isRemoteFinancialObservation(base.copy(direction = "unknown")))
        assertFalse(isRemoteFinancialObservation(base.copy(fingerprint = "invalid")))
    }
}
