package co.asssie.qrlibre.data

import co.asssie.qrlibre.BuildConfig
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * The only network host the app talks to. It is a constant on purpose: a
 * user-supplied URL would turn a stolen device token into an exfiltration path.
 */
internal const val PAIRING_CODE_LENGTH = 10

internal data class PairedDevice(
    val deviceId: String,
    val merchantId: String,
    val token: String,
)

/** One observation read from the backend. No notification text is ever sent. */
internal data class EmailObservation(
    val seq: Long,
    val provider: String,
    val amountMinor: Long,
    val currency: String,
    val occurredAt: String?,
    val status: String,
)

/** What the backend says about the current release. */
internal data class AppVersionInfo(
    val minimum: String,
    val latest: String,
    val updateUrl: String,
    val message: String,
)

internal sealed interface PairResult {
    data class Success(val device: PairedDevice) : PairResult
    object InvalidCode : PairResult
    object Unavailable : PairResult
}

internal sealed interface RequestCodeResult {
    object Sent : RequestCodeResult
    object InvalidEmail : RequestCodeResult
    object Disabled : RequestCodeResult
    object Unavailable : RequestCodeResult
}

internal sealed interface ObservationsResult {
    data class Success(val observations: List<EmailObservation>) : ObservationsResult
    object Unauthorized : ObservationsResult
    object Unavailable : ObservationsResult
}

internal sealed interface RevokeResult {
    object Revoked : RevokeResult
    object Unauthorized : RevokeResult
    object Unavailable : RevokeResult
}

internal fun isValidEmail(value: String): Boolean {
    val normalized = value.trim()
    if (normalized.isEmpty() || normalized.length > 254) return false
    if (normalized.any(Char::isWhitespace)) return false
    val at = normalized.lastIndexOf('@')
    if (at <= 0 || at == normalized.lastIndex) return false
    val domain = normalized.substring(at + 1)
    return domain.contains('.') && !domain.startsWith('.') && !domain.endsWith('.')
}

internal fun normalizePairingCode(code: String): String = code
    .filter { it in '0'..'9' || it in 'A'..'Z' || it in 'a'..'z' }
    .uppercase()

/**
 * Minimal read-only HTTPS client. It never logs the token or the code, follows
 * no redirects, and sends the code in the body instead of the URL.
 */
internal class BackendClient(
    private val baseUrl: String = BuildConfig.UPSTREAM_BASE_URL,
    /** Network observations and pairing remain available only to the Lite edition. */
    private val allowRemoteOperations: Boolean = BuildConfig.LITE,
) {
    fun pair(code: String, deviceLabel: String): PairResult {
        val normalized = normalizePairingCode(code)
        if (normalized.length != PAIRING_CODE_LENGTH) return PairResult.InvalidCode
        val body = JSONObject()
            .put("code", normalized)
            .put("device_label", deviceLabel.take(80))
            .toString()
        val response = request("POST", "/v1/pair", body = body)
        if (response.code in setOf(400, 401, 422)) return PairResult.InvalidCode
        if (response.code != 201) return PairResult.Unavailable
        return parseDevice(response.body)
    }

    fun requestPairingCode(email: String): RequestCodeResult {
        val normalized = email.trim().lowercase()
        if (!isValidEmail(normalized)) {
            return RequestCodeResult.InvalidEmail
        }
        val body = JSONObject().put("email", normalized).toString()
        val response = request("POST", "/v1/pair/start", body = body)
        return when (response.code) {
            202 -> RequestCodeResult.Sent
            503 -> RequestCodeResult.Disabled
            else -> RequestCodeResult.Unavailable
        }
    }

    fun verifyPairingCode(email: String, code: String, deviceLabel: String): PairResult {
        val normalizedEmail = email.trim().lowercase()
        val normalizedCode = code.trim()
        if (!isValidEmail(normalizedEmail) ||
            normalizedCode.length != 6 ||
            !normalizedCode.all { it in '0'..'9' }
        ) {
            return PairResult.InvalidCode
        }
        val body = JSONObject()
            .put("email", normalizedEmail)
            .put("code", normalizedCode)
            .put("device_label", deviceLabel.take(80))
            .toString()
        val response = request("POST", "/v1/pair/verify", body = body)
        if (response.code in setOf(400, 401, 422)) return PairResult.InvalidCode
        if (response.code != 201) return PairResult.Unavailable
        return parseDevice(response.body)
    }

    private fun parseDevice(body: String): PairResult = try {
        val json = JSONObject(body)
        val deviceId = json.string("device_id")
        val merchantId = json.string("merchant_id")
        val token = json.string("token")
        if (!DEVICE_ID.matches(deviceId) || merchantId.isEmpty() || token.isEmpty()) {
            PairResult.Unavailable
        } else {
            PairResult.Success(PairedDevice(deviceId, merchantId, token))
        }
    } catch (_: JSONException) {
        PairResult.Unavailable
    }

    fun observations(token: String, since: Long, limit: Int = 100): ObservationsResult {
        val path = "/v1/observations?since=${since.coerceAtLeast(0)}&limit=${limit.coerceIn(1, 500)}"
        val response = request("GET", path, token = token)
        if (response.code == 401) return ObservationsResult.Unauthorized
        if (response.code != 200) return ObservationsResult.Unavailable
        return try {
            val array = JSONArray(response.body)
            val observations = buildList {
                for (index in 0 until array.length()) {
                    val item = array.getJSONObject(index)
                    val seq = item.optLong("seq", 0)
                    val provider = item.optString("provider")
                    if (seq <= 0 || provider.isBlank()) continue
                    add(
                        EmailObservation(
                            seq = seq,
                            provider = provider,
                            amountMinor = item.optLong("amount_minor", 0),
                            currency = item.optString("currency"),
                            occurredAt = if (item.isNull("occurred_at")) {
                                null
                            } else {
                                item.optString("occurred_at").takeIf { it.isNotBlank() }
                            },
                            status = item.optString("status"),
                        ),
                    )
                }
            }
            ObservationsResult.Success(observations)
        } catch (_: JSONException) {
            ObservationsResult.Unavailable
        }
    }

    /// The public release policy: minimum, latest, update URL and message.
    /// A failed request returns null so an offline app simply keeps working.
    fun appVersion(): AppVersionInfo? {
        val response = request("GET", "/v1/app/version")
        if (response.code != 200) return null
        return try {
            val item = JSONObject(response.body)
            AppVersionInfo(
                minimum = item.string("minimum_version"),
                latest = item.string("latest_version"),
                updateUrl = item.string("update_url"),
                message = item.string("message"),
            )
        } catch (_: JSONException) {
            null
        }
    }

    /// The merchant's own forwarding address, shown in the app. It is a
    /// credential, so it is only requested with a paired token.
    fun ingestAddress(token: String): String? {
        val response = request("GET", "/v1/me/ingest", token = token)
        if (response.code != 200) return null
        return try {
            JSONObject(response.body).optString("address").takeIf { it.isNotBlank() }
        } catch (_: JSONException) {
            null
        }
    }

    fun revoke(token: String, deviceId: String): RevokeResult {
        if (!DEVICE_ID.matches(deviceId)) return RevokeResult.Unavailable
        val response = request("DELETE", "/v1/devices/$deviceId", token = token)
        return when (response.code) {
            204 -> RevokeResult.Revoked
            401 -> RevokeResult.Unauthorized
            else -> RevokeResult.Unavailable
        }
    }

    private fun request(
        method: String,
        path: String,
        token: String? = null,
        body: String? = null,
    ): Response {
        // Keep this at the single transport boundary: every inherited endpoint
        // (pairing, email observations, revocation and update policy) is denied
        // by default in ENVAX Pay, even if a caller bypasses the UI.
        if (!allowRemoteOperations) return Response(-1, "")
        var connection: HttpURLConnection? = null
        return try {
            connection = URL(baseUrl.trimEnd('/') + path).openConnection() as HttpURLConnection
            connection.requestMethod = method
            connection.connectTimeout = 10_000
            connection.readTimeout = 10_000
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.setRequestProperty("Accept", "application/json")
            // The backend can force an update by rejecting old versions.
            connection.setRequestProperty("X-App-Version", BuildConfig.VERSION_NAME)
            if (token != null) {
                connection.setRequestProperty("Authorization", "Bearer $token")
            }
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty(
                    "Content-Type",
                    "application/json; charset=utf-8",
                )
                connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val text = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            Response(code, text)
        } catch (_: IOException) {
            Response(-1, "")
        } catch (_: IllegalArgumentException) {
            Response(-1, "")
        } finally {
            connection?.disconnect()
        }
    }

    private data class Response(val code: Int, val body: String)

    private fun JSONObject.string(name: String): String =
        if (isNull(name)) "" else optString(name)

    private companion object {
        val DEVICE_ID = Regex("""[0-9a-fA-F-]{36}""")
    }
}
