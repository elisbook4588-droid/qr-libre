package co.asssie.qrlibre.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

class NotificationObservationTest {
    @Test
    fun payloadContainsFactsButNeverNotificationText() {
        val result = buildNotificationObservation(
            sourcePackage = "com.nequi.MobileApp",
            title = "Pago recibido",
            body = "Te enviaron $ 25.000. secreto-que-no-sale",
            observedAtEpochMs = 1_700_000_000_000,
            paymentNotice = PaymentNotice("Nequi", 2_500_000, "25.000"),
        )

        assertEquals("Nequi", result.provider)
        assertEquals(2_500_000L, result.amountMinor)
        assertEquals("COP", result.currency)
        assertEquals(64, result.fingerprint.length)
        assertEquals(64, result.idempotencyKey.length)
        assertNotEquals(result.fingerprint, result.idempotencyKey)
        assertNull(result.reference)
    }

    @Test
    fun sameFactsProduceSameKeysAndDifferentTimeProducesDifferentFingerprint() {
        val first = buildNotificationObservation("com.example.bank", "title", "body", 10, null)
        val retry = buildNotificationObservation("com.example.bank", "title", "body", 10, null)
        val later = buildNotificationObservation("com.example.bank", "title", "body", 11, null)

        assertEquals(first.fingerprint, retry.fingerprint)
        assertEquals(first.idempotencyKey, retry.idempotencyKey)
        assertNotEquals(first.fingerprint, later.fingerprint)
    }
}

