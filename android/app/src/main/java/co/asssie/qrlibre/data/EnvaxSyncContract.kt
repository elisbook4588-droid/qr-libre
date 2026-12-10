package co.asssie.qrlibre.data

import java.util.UUID

private val envaxUuidPattern = Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
private val legacyHexPattern = Regex("[0-9a-f]{64}")

internal fun isEnvaxUuid(value: String): Boolean = envaxUuidPattern.matches(value)

/** Stable conversion of existing outbox keys. This UUID is an identifier, not a secret. */
internal fun envaxObservationRpcKey(value: String): String? = when {
    isEnvaxUuid(value) -> UUID.fromString(value).toString()
    legacyHexPattern.matches(value) -> UUID.nameUUIDFromBytes(("envax-pay-observation-v1:" + value).toByteArray(Charsets.UTF_8)).toString()
    else -> null
}

/** Only parsed monetary observations may leave this device; never raw notification text. */
internal fun isRemoteFinancialObservation(observation: NotificationObservation): Boolean =
    observation.amountMinor != null && observation.amountMinor > 0 &&
        observation.currency == "COP" && observation.direction in setOf("in", "out") &&
        legacyHexPattern.matches(observation.fingerprint) &&
        envaxObservationRpcKey(observation.idempotencyKey) != null
