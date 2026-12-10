package co.asssie.qrlibre.data

import java.nio.charset.StandardCharsets
import java.security.MessageDigest

/** Parsed facts safe to send to ENVAX Pay; notification text is deliberately absent. */
data class NotificationObservation(
    val provider: String,
    val sourcePackage: String,
    val direction: String,
    val amountMinor: Long?,
    val currency: String?,
    val reference: String?,
    val observedAtEpochMs: Long,
    val fingerprint: String,
    val idempotencyKey: String,
)

fun buildNotificationObservation(
    sourcePackage: String,
    title: String,
    body: String,
    observedAtEpochMs: Long,
    paymentNotice: PaymentNotice?,
): NotificationObservation {
    val provider = paymentNotice?.provider ?: sourcePackage
    val amount = paymentNotice?.amountMinor
    val currency = amount?.let { "COP" }
    val canonical = listOf(
        provider.trim(),
        sourcePackage.trim(),
        "in",
        amount?.toString().orEmpty(),
        currency.orEmpty(),
        "",
        observedAtEpochMs.toString(),
        title.trim(),
        body.trim(),
    ).joinToString("\u001f")
    val fingerprint = sha256Hex(canonical)
    return NotificationObservation(
        provider = provider.trim(),
        sourcePackage = sourcePackage.trim(),
        direction = "in",
        amountMinor = amount,
        currency = currency,
        reference = null,
        observedAtEpochMs = observedAtEpochMs,
        fingerprint = fingerprint,
        idempotencyKey = sha256Hex("envax-observation\u001f$fingerprint"),
    )
}

private fun sha256Hex(value: String): String = MessageDigest
    .getInstance("SHA-256")
    .digest(value.toByteArray(StandardCharsets.UTF_8))
    .joinToString("") { byte -> "%02x".format(byte) }
