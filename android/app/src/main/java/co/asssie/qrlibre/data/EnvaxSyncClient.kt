package co.asssie.qrlibre.data

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.SecureRandom

internal data class EnvaxDeviceCredentials(
    val workspaceId: String,
    val deviceId: String,
    val token: String,
)

internal sealed interface EnvaxSyncResult {
    data class Synced(val observationId: String?, val candidateId: String?) : EnvaxSyncResult
    object Unauthorized : EnvaxSyncResult
    object Rejected : EnvaxSyncResult
    object Unavailable : EnvaxSyncResult
}

internal sealed interface EnvaxDeviceRegistrationResult {
    data class Success(val credentials: EnvaxDeviceCredentials) : EnvaxDeviceRegistrationResult
    object Unauthorized : EnvaxDeviceRegistrationResult
    object Rejected : EnvaxDeviceRegistrationResult
    object Unavailable : EnvaxDeviceRegistrationResult
}

/**
 * Minimal PostgREST client for the ENVAX observation contract.
 * It sends parsed facts only; notification title/body never cross this boundary.
 */
internal class EnvaxSyncClient(
    private val baseUrl: String,
    private val anonKey: String,
) {
    fun ingest(
        credentials: EnvaxDeviceCredentials,
        observation: NotificationObservation,
    ): EnvaxSyncResult {
        if (credentials.workspaceId.isBlank() || credentials.deviceId.isBlank() ||
            credentials.token.isBlank() || baseUrl.isBlank() || anonKey.isBlank()
        ) return EnvaxSyncResult.Unavailable
        // Older outbox rows carry a SHA-256 hex key; RPC expects uuid.
        val rpcKey = envaxObservationRpcKey(observation.idempotencyKey)
            ?: return EnvaxSyncResult.Rejected
        if (!isRemoteFinancialObservation(observation)) return EnvaxSyncResult.Rejected
        val payload = JSONObject()
            .put("p_device", credentials.deviceId)
            .put("p_token", credentials.token)
            .put("p_provider", observation.provider)
            .put("p_source_package", observation.sourcePackage)
            .put("p_observed_at", java.time.Instant.ofEpochMilli(observation.observedAtEpochMs).toString())
            .putNullable("p_amount_minor", observation.amountMinor)
            .putNullable("p_currency", observation.currency)
            .putNullable("p_reference", observation.reference)
            .put("p_fingerprint", observation.fingerprint)
            .put("p_key", rpcKey)
            .put("p_direction", observation.direction)
        val response = request(payload.toString(), null, "envax_ingest_notification")
        return when (response.code) {
            200, 201 -> parseSuccess(response.body)
            401, 403 -> EnvaxSyncResult.Unauthorized
            400, 409, 422 -> {
                val message = runCatching { JSONObject(response.body).optString("message") }.getOrDefault("")
                when (message) {
                    "DEVICE_REVOKED", "DEVICE_UNAUTHORIZED", "FORBIDDEN" -> EnvaxSyncResult.Unauthorized
                    "INVALID_NOTIFICATION", "IDEMPOTENCY_CONFLICT" -> EnvaxSyncResult.Rejected
                    else -> EnvaxSyncResult.Unavailable
                }
            }
            404 -> EnvaxSyncResult.Unavailable
            else -> EnvaxSyncResult.Unavailable
        }
    }

    /** Registers this installation through the owner-authenticated RPC. */
    fun registerDevice(
        ownerAccessToken: String,
        workspaceId: String,
        label: String,
        deviceToken: String,
        idempotencyKey: String,
    ): EnvaxDeviceRegistrationResult {
        if (ownerAccessToken.isBlank() || workspaceId.isBlank() || label.isBlank() ||
            !DEVICE_TOKEN_PATTERN.matches(deviceToken) || idempotencyKey.isBlank() ||
            baseUrl.isBlank() || anonKey.isBlank()
        ) return EnvaxDeviceRegistrationResult.Unavailable
        val payload = JSONObject()
            .put("p_workspace", workspaceId)
            .put("p_label", label.trim().take(120))
            .put("p_token", deviceToken)
            .put("p_key", idempotencyKey)
        val response = request(payload.toString(), ownerAccessToken, "envax_register_device")
        return when (response.code) {
            200, 201 -> runCatching {
                val row = JSONArray(response.body).optJSONObject(0)
                    ?: return@runCatching EnvaxDeviceRegistrationResult.Unavailable
                val deviceId = row.optString("device_id")
                val returnedToken = row.optString("device_token")
                if (deviceId.isBlank() || returnedToken != deviceToken) {
                    EnvaxDeviceRegistrationResult.Unavailable
                } else {
                    EnvaxDeviceRegistrationResult.Success(
                        EnvaxDeviceCredentials(workspaceId, deviceId, returnedToken),
                    )
                }
            }.getOrElse { EnvaxDeviceRegistrationResult.Unavailable }
            401, 403 -> EnvaxDeviceRegistrationResult.Unauthorized
            400, 409, 422 -> EnvaxDeviceRegistrationResult.Rejected
            else -> EnvaxDeviceRegistrationResult.Unavailable
        }
    }

    private fun parseSuccess(body: String): EnvaxSyncResult = runCatching {
        val rows = JSONArray(body)
        val row = rows.optJSONObject(0) ?: return@runCatching EnvaxSyncResult.Unavailable
        val observationId = row.optString("observation_id").takeIf(::isEnvaxUuid)
            ?: return@runCatching EnvaxSyncResult.Unavailable
        val candidateId = row.optString("candidate_id").takeIf(::isEnvaxUuid)
            ?: return@runCatching EnvaxSyncResult.Unavailable
        EnvaxSyncResult.Synced(observationId, candidateId)
    }.getOrElse { EnvaxSyncResult.Unavailable }

    private fun request(body: String, bearerToken: String?, rpcName: String): Response {
        if (!baseUrl.startsWith("https://", ignoreCase = true)) return Response(-1, "")
        var connection: HttpURLConnection? = null
        return try {
            connection = URL(
                baseUrl.trimEnd('/') + "/rest/v1/rpc/$rpcName",
            ).openConnection() as HttpURLConnection
            connection.requestMethod = "POST"
            connection.connectTimeout = 10_000
            connection.readTimeout = 10_000
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.doOutput = true
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            connection.setRequestProperty("apikey", anonKey)
            if (!bearerToken.isNullOrBlank()) {
                connection.setRequestProperty("Authorization", "Bearer $bearerToken")
            }
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            Response(code, stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty())
        } catch (_: IOException) {
            Response(-1, "")
        } catch (_: IllegalArgumentException) {
            Response(-1, "")
        } finally {
            connection?.disconnect()
        }
    }

    private data class Response(val code: Int, val body: String)

    private companion object {
        private val RANDOM = SecureRandom()
        private val DEVICE_TOKEN_PATTERN = Regex("[0-9a-f]{64}")

        internal fun generateDeviceToken(): String {
            val bytes = ByteArray(32)
            RANDOM.nextBytes(bytes)
            return bytes.joinToString("") { byte -> "%02x".format(byte) }
        }
    }
}

private fun JSONObject.putNullable(name: String, value: Any?): JSONObject = apply {
    if (value == null) put(name, JSONObject.NULL) else put(name, value)
}
