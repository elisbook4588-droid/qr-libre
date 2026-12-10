package co.asssie.qrlibre.data

import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class BackendClientTest {

    private lateinit var server: MockWebServer
    private lateinit var client: BackendClient

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
        // Exercise the actual Lite/network-capable behavior independent of the
        // flavor that happens to compile this shared unit-test source set.
        client = BackendClient(server.url("/").toString().trimEnd('/'), allowRemoteOperations = true)
    }

    @After
    fun tearDown() {
        server.shutdown()
    }

    @Test
    fun pairSendsTheNormalizedCodeAndParsesTheDevice() {
        server.enqueue(
            MockResponse()
                .setResponseCode(201)
                .setBody(
                    """{"device_id":"00000000-0000-0000-0000-000000000001","merchant_id":"merchant-1","token":"qrd_secret"}""",
                ),
        )

        val result = client.pair("abcde-fghjk", "Pixel 9")

        assertTrue(result is PairResult.Success)
        val device = (result as PairResult.Success).device
        assertEquals("00000000-0000-0000-0000-000000000001", device.deviceId)
        assertEquals("merchant-1", device.merchantId)
        assertEquals("qrd_secret", device.token)

        val request = server.takeRequest()
        assertEquals("POST", request.method)
        assertEquals("/v1/pair", request.path)
        assertNull(request.getHeader("Authorization"))
        val body = request.body.readUtf8()
        assertTrue(body.contains("\"code\":\"ABCDEFGHJK\""))
        assertTrue(body.contains("\"device_label\":\"Pixel 9\""))
    }

    @Test
    fun pairMapsExpiredOrInvalidCodes() {
        server.enqueue(MockResponse().setResponseCode(401))
        assertEquals(PairResult.InvalidCode, client.pair("ABCDE-FGHJK", "phone"))

        server.enqueue(MockResponse().setResponseCode(422))
        assertEquals(PairResult.InvalidCode, client.pair("ABCDE-FGHJK", "phone"))
    }

    @Test
    fun pairRejectsAShortCodeWithoutTouchingTheNetwork() {
        assertEquals(PairResult.InvalidCode, client.pair("ABC", "phone"))
        assertEquals(0, server.requestCount)
    }

    @Test
    fun pairRejectsANonUuidDeviceIdAndMalformedBodies() {
        server.enqueue(
            MockResponse()
                .setResponseCode(201)
                .setBody("""{"device_id":"device-1","merchant_id":"m","token":"t"}"""),
        )
        assertEquals(PairResult.Unavailable, client.pair("ABCDE-FGHJK", "phone"))

        server.enqueue(MockResponse().setResponseCode(500))
        assertEquals(PairResult.Unavailable, client.pair("ABCDE-FGHJK", "phone"))

        server.enqueue(MockResponse().setResponseCode(201).setBody("not json"))
        assertEquals(PairResult.Unavailable, client.pair("ABCDE-FGHJK", "phone"))
    }

    @Test
    fun observationsSendsTheBearerTokenAndParsesTheSeqCursor() {
        server.enqueue(
            MockResponse()
                .setResponseCode(200)
                .setBody(
                    """[{"seq":3,"provider":"Nequi","amount_minor":300000000,"currency":"COP","occurred_at":"2026-11-25T11:15:00-05:00","status":"unverified"}]""",
                ),
        )

        val result = client.observations("qrd_secret", 2, 100)

        assertTrue(result is ObservationsResult.Success)
        val observation = (result as ObservationsResult.Success).observations.single()
        assertEquals(3L, observation.seq)
        assertEquals("Nequi", observation.provider)
        assertEquals(300_000_000L, observation.amountMinor)
        assertEquals("2026-11-25T11:15:00-05:00", observation.occurredAt)
        assertEquals("unverified", observation.status)

        val request = server.takeRequest()
        assertEquals("GET", request.method)
        assertEquals("/v1/observations?since=2&limit=100", request.path)
        assertEquals("Bearer qrd_secret", request.getHeader("Authorization"))
    }

    @Test
    fun observationsMapsUnauthorizedAndServerErrors() {
        server.enqueue(MockResponse().setResponseCode(401))
        assertEquals(ObservationsResult.Unauthorized, client.observations("qrd_secret", 0))

        server.enqueue(MockResponse().setResponseCode(500))
        assertEquals(ObservationsResult.Unavailable, client.observations("qrd_secret", 0))
    }

    @Test
    fun observationsClampTheCursorAndRejectMalformedBodies() {
        server.enqueue(MockResponse().setResponseCode(200).setBody("[]"))
        assertEquals(
            ObservationsResult.Success(emptyList()),
            client.observations("qrd_secret", -5, 999),
        )
        assertEquals(
            "/v1/observations?since=0&limit=500",
            server.takeRequest().path,
        )

        server.enqueue(MockResponse().setResponseCode(200).setBody("not json"))
        assertEquals(ObservationsResult.Unavailable, client.observations("qrd_secret", 0))
    }

    @Test
    fun aRedirectIsNotFollowed() {
        server.enqueue(
            MockResponse()
                .setResponseCode(302)
                .setHeader("Location", server.url("/other").toString()),
        )

        assertEquals(ObservationsResult.Unavailable, client.observations("qrd_secret", 0))
        assertEquals(1, server.requestCount)
        assertEquals("/v1/observations?since=0&limit=100", server.takeRequest().path)
    }

    @Test
    fun revokeSendsDeleteAndMapsTheResult() {
        val deviceId = "00000000-0000-0000-0000-000000000000"
        server.enqueue(MockResponse().setResponseCode(204))

        assertEquals(RevokeResult.Revoked, client.revoke("qrd_secret", deviceId))

        val request = server.takeRequest()
        assertEquals("DELETE", request.method)
        assertEquals("/v1/devices/$deviceId", request.path)
        assertEquals("Bearer qrd_secret", request.getHeader("Authorization"))

        server.enqueue(MockResponse().setResponseCode(401))
        assertEquals(RevokeResult.Unauthorized, client.revoke("qrd_secret", deviceId))
    }

    @Test
    fun revokeRejectsANonUuidDeviceWithoutTouchingTheNetwork() {
        assertEquals(RevokeResult.Unavailable, client.revoke("qrd_secret", "not-a-uuid"))
        assertEquals(0, server.requestCount)
    }

    @Test
    fun normalizePairingCodeStripsSeparatorsAndFoldsCase() {
        assertEquals("ABCDEFGHJK", normalizePairingCode("abc de-fghjk"))
        assertEquals(10, normalizePairingCode("ABCDE-FGHJK").length)
    }

    @Test
    fun requestPairingCodeSendsTheNormalizedEmailAndMapsSent() {
        server.enqueue(MockResponse().setResponseCode(202))

        assertEquals(RequestCodeResult.Sent, client.requestPairingCode(" Dueno@Ejemplo.com "))

        val request = server.takeRequest()
        assertEquals("POST", request.method)
        assertEquals("/v1/pair/start", request.path)
        assertNull(request.getHeader("Authorization"))
        assertTrue(request.body.readUtf8().contains("\"email\":\"dueno@ejemplo.com\""))
    }

    @Test
    fun requestPairingCodeMapsDisabledAndServerErrors() {
        server.enqueue(MockResponse().setResponseCode(503))
        assertEquals(RequestCodeResult.Disabled, client.requestPairingCode("dueno@ejemplo.com"))

        server.enqueue(MockResponse().setResponseCode(500))
        assertEquals(RequestCodeResult.Unavailable, client.requestPairingCode("dueno@ejemplo.com"))
    }

    @Test
    fun verifyPairingCodeSendsTheCodeAndParsesTheDevice() {
        server.enqueue(
            MockResponse()
                .setResponseCode(201)
                .setBody(
                    """{"device_id":"00000000-0000-0000-0000-000000000001","merchant_id":"merchant-1","token":"qrd_secret"}""",
                ),
        )

        val result = client.verifyPairingCode("dueno@ejemplo.com", "123456", "Pixel 9")

        assertTrue(result is PairResult.Success)
        val device = (result as PairResult.Success).device
        assertEquals("merchant-1", device.merchantId)
        val request = server.takeRequest()
        assertEquals("POST", request.method)
        assertEquals("/v1/pair/verify", request.path)
        val body = request.body.readUtf8()
        assertTrue(body.contains("\"email\":\"dueno@ejemplo.com\""))
        assertTrue(body.contains("\"code\":\"123456\""))
        assertTrue(body.contains("\"device_label\":\"Pixel 9\""))
    }

    @Test
    fun verifyPairingCodeRejectsAShortCodeWithoutTouchingTheNetwork() {
        assertEquals(
            PairResult.InvalidCode,
            client.verifyPairingCode("dueno@ejemplo.com", "12345", "phone"),
        )
        assertEquals(0, server.requestCount)
    }

    @Test
    fun verifyPairingCodeMapsUnauthorizedAndServerErrors() {
        server.enqueue(MockResponse().setResponseCode(401))
        assertEquals(
            PairResult.InvalidCode,
            client.verifyPairingCode("dueno@ejemplo.com", "123456", "phone"),
        )

        server.enqueue(MockResponse().setResponseCode(500))
        assertEquals(
            PairResult.Unavailable,
            client.verifyPairingCode("dueno@ejemplo.com", "123456", "phone"),
        )
    }

    @Test
    fun requestPairingCodeRejectsMalformedEmailsWithoutNetwork() {
        for (email in listOf("a@", "a b@c.com", "sin-arroba", "@ejemplo.com", "a@b")) {
            assertEquals(
                email,
                RequestCodeResult.InvalidEmail,
                client.requestPairingCode(email),
            )
        }
        assertEquals(0, server.requestCount)
    }

    @Test
    fun verifyPairingCodeRejectsAMalformedEmailWithoutNetwork() {
        assertEquals(
            PairResult.InvalidCode,
            client.verifyPairingCode("a@b", "123456", "phone"),
        )
        assertEquals(0, server.requestCount)
    }
}
