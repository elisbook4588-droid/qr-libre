package co.asssie.qrlibre.data

import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class BackendClientEditionPolicyTest {
    private lateinit var server: MockWebServer

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
    }

    @After
    fun tearDown() {
        server.shutdown()
    }

    @Test
    fun fullEditionRejectsEveryInheritedRemoteOperationWithoutConnecting() {
        val client = BackendClient(
            baseUrl = server.url("/").toString().trimEnd('/'),
            allowRemoteOperations = false,
        )

        assertEquals(PairResult.Unavailable, client.pair("ABCDE-FGHJK", "phone"))
        assertEquals(RequestCodeResult.Unavailable, client.requestPairingCode("owner@example.com"))
        assertEquals(
            PairResult.Unavailable,
            client.verifyPairingCode("owner@example.com", "123456", "phone"),
        )
        assertEquals(ObservationsResult.Unavailable, client.observations("token", 0))
        assertNull(client.appVersion())
        assertNull(client.ingestAddress("token"))
        assertEquals(
            RevokeResult.Unavailable,
            client.revoke("token", "00000000-0000-0000-0000-000000000001"),
        )

        assertEquals("Full edition must not contact any inherited endpoint", 0, server.requestCount)
    }

    @Test
    fun liteEditionCanStillUseTheConfiguredRemoteService() {
        server.enqueue(
            okhttp3.mockwebserver.MockResponse()
                .setResponseCode(201)
                .setBody(
                    """{"device_id":"00000000-0000-0000-0000-000000000001","merchant_id":"merchant-1","token":"token"}""",
                ),
        )
        val client = BackendClient(
            baseUrl = server.url("/").toString().trimEnd('/'),
            allowRemoteOperations = true,
        )

        assertTrue(client.pair("ABCDE-FGHJK", "phone") is PairResult.Success)
        assertEquals(1, server.requestCount)
        assertEquals("/v1/pair", server.takeRequest().path)
    }
}
