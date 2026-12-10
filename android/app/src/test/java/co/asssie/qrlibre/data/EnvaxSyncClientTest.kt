package co.asssie.qrlibre.data

import org.junit.Assert.assertTrue
import org.junit.Test

class EnvaxSyncClientTest {
    @Test
    fun rejectsNonHttpsEndpointBeforeNetwork() {
        val result = EnvaxSyncClient("http://localhost", "anon").ingest(credentials(), observation())
        assertTrue(result is EnvaxSyncResult.Unavailable)
    }

    private fun credentials() = EnvaxDeviceCredentials("workspace", "device", "token")

    private fun observation() = NotificationObservation(
        provider = "Nequi",
        sourcePackage = "com.nequi.MobileApp",
        direction = "in",
        amountMinor = 250000,
        currency = "COP",
        reference = null,
        observedAtEpochMs = 1_700_000_000_000,
        fingerprint = "a".repeat(64),
        idempotencyKey = "b".repeat(64),
    )
}
