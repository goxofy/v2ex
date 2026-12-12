package com.vibe.v2ex.data.remote

import com.vibe.v2ex.data.model.Reply
import com.vibe.v2ex.data.model.Topic
import com.vibe.v2ex.data.repository.TopicDetail
import com.vibe.v2ex.data.repository.preservingReplies
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import mockwebserver3.SocketEffect
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import retrofit2.Retrofit
import retrofit2.converter.kotlinx.serialization.asConverterFactory

class TokenReadTest {
    private lateinit var server: MockWebServer
    private var token: String? = "expired-token"
    private val client: OkHttpClient = OkHttpClient.Builder()
        .addInterceptor(TokenApiInterceptor { token })
        .callTimeout(3, TimeUnit.SECONDS)
        .build()
    private lateinit var v1: V2exApiV1
    private lateinit var v2: V2exApiV2
    private lateinit var profiles: ProfileReadService
    private lateinit var replies: ReplyReadService

    @Before
    fun setUp(): Unit {
        server = MockWebServer()
        server.start()
        val retrofit = Retrofit.Builder().baseUrl(server.url("/")).client(client)
            .addConverterFactory(Json { ignoreUnknownKeys = true }.asConverterFactory("application/json".toMediaType()))
            .build()
        v1 = retrofit.create(V2exApiV1::class.java)
        v2 = retrofit.create(V2exApiV2::class.java)
        profiles = ProfileReadService(v1, v2)
        replies = ReplyReadService(v1, v2)
    }

    @After
    fun tearDown(): Unit {
        server.close()
        client.connectionPool.evictAll()
        client.dispatcher.executorService.shutdown()
    }

    @Test
    fun missingTokenDoesNotMakeARequest(): Unit = runBlocking {
        token = null
        val error = catchingRead { v2.me() }.exceptionOrNull()
        assertEquals(MISSING_TOKEN_MESSAGE, error?.message)
        assertEquals(0, server.requestCount)
    }

    @Test
    fun token401And403AreDistinctAndNeverExposeResponseBody(): Unit = runBlocking {
        for ((code, expected) in listOf(401 to EXPIRED_TOKEN_MESSAGE, 403 to FORBIDDEN_TOKEN_MESSAGE, 429 to tokenHttpMessage(429))) {
            enqueue("private-token-and-response", code)
            val error = catchingRead { v2.me() }.exceptionOrNull()!!
            assertEquals(expected, tokenReadError(error))
            assertFalse(tokenReadError(error).contains("private-token-and-response"))
            assertEquals("Bearer expired-token", server.takeRequest().headers["Authorization"])
        }
    }

    @Test
    fun public401DoesNotAskForATokenOrSendAuthorization(): Unit = runBlocking {
        enqueue("private-response", 401)
        val error = catchingRead { v1.showMember("web-user") }.exceptionOrNull()!!
        assertEquals("服务器返回 401", publicReadError(error))
        assertNull(server.takeRequest().headers["Authorization"])
    }

    @Test
    fun explicitCandidateTokenOverridesSavedToken(): Unit = runBlocking {
        enqueue("""{"success":true,"result":{"username":"token-user"}}""")
        val read = profiles.load("new-token", "web-user")
        assertEquals("token-user", read.member?.username)
        assertEquals("Token 账号", read.source)
        assertNull(read.warning)
        assertEquals("Bearer new-token", server.takeRequest().headers["Authorization"])
        assertEquals(1, server.requestCount)
    }

    @Test
    fun expiredTokenFallsBackToWebProfileButKeepsWarning(): Unit = runBlocking {
        enqueue("", 401)
        enqueue("""{"username":"web-user"}""")
        val read = profiles.load(token, "web-user")
        assertEquals("web-user", read.member?.username)
        assertEquals("公开资料", read.source)
        assertTrue(read.warning!!.contains(EXPIRED_TOKEN_MESSAGE))
        assertTrue(read.warning.contains("Token 尚未验证成功"))
        server.takeRequest()
        assertNull(server.takeRequest().headers["Authorization"])
    }

    @Test
    fun profileFallbackAlsoHandlesForbiddenServerAndDecodeErrors(): Unit = runBlocking {
        for (code in listOf(403, 500, 200)) {
            enqueue("not-json-secret", code)
            enqueue("""{"username":"web-user"}""")
            val read = profiles.load(token, "web-user")
            assertEquals("web-user", read.member?.username)
            assertNotNull(read.warning)
            assertFalse(read.warning!!.contains("not-json-secret"))
        }
    }

    @Test
    fun falseEnvelopeCannotValidateTokenEvenWithAResult(): Unit = runBlocking {
        enqueue("""{"success":false,"message":"secret","result":{"username":"wrong"}}""")
        val read = profiles.load(token, null)
        assertNull(read.member)
        assertEquals(REJECTED_TOKEN_API_MESSAGE, read.warning)
        assertEquals(1, server.requestCount)
    }

    @Test
    fun profileDoubleFailurePreservesBothReasons(): Unit = runBlocking {
        enqueue("", 401)
        enqueue("", 503)
        val read = profiles.load(token, "web-user")
        assertNull(read.member)
        assertTrue(read.warning!!.contains(EXPIRED_TOKEN_MESSAGE))
        assertTrue(read.warning.contains("公开资料也未能加载：服务器返回 503"))
    }

    @Test
    fun cookieOnlyProfileDoesNotCallTokenApi(): Unit = runBlocking {
        enqueue("""{"username":"web-user"}""")
        assertNull(profiles.load(null, "web-user").warning)
        assertEquals("/api/members/show.json?username=web-user", server.takeRequest().target)
    }

    @Test
    fun firstPage401OnlyMakesOneTokenRequestAndOnePublicRead(): Unit = runBlocking {
        enqueue("", 401)
        enqueue(rows(1..60))
        val read = replies.load(42, 60, true)
        assertEquals(60, read.replies.size)
        assertFalse(read.complete)
        assertTrue(read.warning!!.contains(EXPIRED_TOKEN_MESSAGE))
        assertTrue(read.warning.contains("不要重复发表"))
        assertEquals(2, server.requestCount)
        assertEquals("/api/v2/topics/42/replies?p=1", server.takeRequest().target)
        assertNull(server.takeRequest().headers["Authorization"])
    }

    @Test
    fun failedMiddlePageKeepsContinuousPrefixAndUsesLongerWholeSource(): Unit = runBlocking {
        for (publicCount in listOf(0, 10, 20, 30)) {
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse = when (request.target) {
                    "/api/v2/topics/42/replies?p=1" -> json(envelope(1..20))
                    "/api/v2/topics/42/replies?p=2" -> json("", 401)
                    "/api/v2/topics/42/replies?p=3" -> json(envelope(41..60))
                    else -> json(rows(101..(100 + publicCount)))
                }
            }
            val read = replies.load(42, 60, true)
            assertEquals(maxOf(20, publicCount), read.replies.size)
            assertEquals(if (publicCount > 20) 101L else 1L, read.replies.first().id)
            assertFalse(read.replies.any { it.id == 41L })
            assertFalse(read.complete)
            assertTrue(read.warning!!.contains(EXPIRED_TOKEN_MESSAGE))
        }
    }

    @Test
    fun shortPageStopsFloorPrefixWithoutUnnecessaryFallback(): Unit = runBlocking {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = when (request.target) {
                "/api/v2/topics/42/replies?p=1" -> json(envelope(1..10))
                else -> json(envelope(21..40))
            }
        }
        val read = replies.load(42, 40, true)
        assertEquals((1L..10L).toList(), read.replies.map { it.id })
        assertFalse(read.complete)
        assertEquals(2, server.requestCount)
    }

    @Test
    fun publicFailureAndTokenFailureAreBothVisible(): Unit = runBlocking {
        enqueue("", 401)
        enqueue("", 503)
        val read = replies.load(42, 20, true)
        assertTrue(read.replies.isEmpty())
        assertFalse(read.complete)
        assertTrue(read.warning!!.contains(EXPIRED_TOKEN_MESSAGE))
        assertTrue(read.warning.contains("公开回复读取也失败：服务器返回 503"))
    }

    @Test
    fun zeroReplyCountStillSurfacesRejectedToken(): Unit = runBlocking {
        enqueue("", 401)
        enqueue("[]")
        val read = replies.load(42, 0, true)
        assertFalse(read.complete)
        assertTrue(read.warning!!.contains(EXPIRED_TOKEN_MESSAGE))
    }

    @Test
    fun repliesAreDeduplicatedAndSorted(): Unit = runBlocking {
        enqueue("""{"success":true,"result":[{"id":3},{"id":1},{"id":3},{"id":2}]}""")
        val read = replies.load(42, 3, true)
        assertEquals(listOf(1L, 2L, 3L), read.replies.map { it.id })
        assertTrue(read.complete)
    }

    @Test
    fun fourHundredReplyLimitRemainsIncomplete(): Unit = runBlocking {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val page = request.target.substringAfter("p=").toInt()
                return json(envelope((page * 20 - 19)..(page * 20)))
            }
        }
        val read = replies.load(42, 401, true)
        assertEquals(400, read.replies.size)
        assertEquals(20, server.requestCount)
        assertFalse(read.complete)
    }

    @Test
    fun cancellationDoesNotTriggerProfileOrReplyFallback(): Unit = runBlocking {
        for (profile in listOf(true, false)) {
            server.enqueue(MockResponse.Builder().onResponseStart(SocketEffect.Stall).build())
            val job = async(start = CoroutineStart.UNDISPATCHED) {
                if (profile) profiles.load(token, "web-user") else replies.load(42, 60, true)
            }
            assertNotNull(server.takeRequest(2, TimeUnit.SECONDS))
            job.cancelAndJoin()
            assertTrue(job.isCancelled)
            assertNull(server.takeRequest(100, TimeUnit.MILLISECONDS))
        }
    }

    @Test
    fun incompleteReadKeepsLongerCacheAndWarningEvenWhenTopicCountIsStale(): Unit {
        val cached = (1L..40L).map { Reply(id = it) }
        val partial = TopicDetail(Topic(id = 42, replies = 1), listOf(Reply(id = 1)), EXPIRED_TOKEN_MESSAGE, false)
        val selected = partial.preservingReplies(cached)
        assertEquals(cached, selected.replies)
        assertTrue(selected.replyWarning!!.contains(EXPIRED_TOKEN_MESSAGE))
        assertFalse(selected.repliesComplete)
        assertEquals(partial.replies, partial.copy(repliesComplete = true).preservingReplies(cached).replies)
    }

    private fun enqueue(body: String, code: Int = 200): Unit = server.enqueue(json(body, code))
    private fun json(body: String, code: Int = 200): MockResponse = MockResponse.Builder()
        .code(code).addHeader("Content-Type", "application/json").body(body).build()
    private fun rows(ids: IntRange): String = ids.joinToString(prefix = "[", postfix = "]") { "{\"id\":$it}" }
    private fun envelope(ids: IntRange): String = "{\"success\":true,\"result\":${rows(ids)}}"
}
