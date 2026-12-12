package com.vibe.v2ex.data.repository

import com.vibe.v2ex.data.datastore.SecureStore
import com.vibe.v2ex.data.model.Reply
import com.vibe.v2ex.data.model.Topic
import com.vibe.v2ex.data.remote.ReplyReadService
import com.vibe.v2ex.data.remote.V2exApiV1
import com.vibe.v2ex.data.remote.V2exApiV2
import com.vibe.v2ex.data.remote.WebSessionService
import com.vibe.v2ex.data.remote.catchingRead
import com.vibe.v2ex.data.remote.publicReadError
import com.vibe.v2ex.data.remote.requireResult
import com.vibe.v2ex.data.remote.tokenReadError
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import javax.inject.Inject
import javax.inject.Singleton

data class TopicDetail(
    val topic: Topic,
    val replies: List<Reply>,
    /** Remains visible even if public fallback returned enough rows. */
    val replyWarning: String? = null,
    val repliesComplete: Boolean = true,
)

/** A partial refresh cannot replace a longer snapshot or silently discard its warning. */
internal fun TopicDetail.preservingReplies(cached: List<Reply>): TopicDetail {
    if (repliesComplete || cached.size <= replies.size) return this
    return copy(
        replies = cached,
        replyWarning = listOfNotNull(replyWarning, "网络返回的回复少于本地快照，已保留本地较完整版本").joinToString(" "),
    )
}

@Singleton
class TopicRepository @Inject constructor(
    private val apiV1: V2exApiV1,
    private val apiV2: V2exApiV2,
    private val webSessionService: WebSessionService,
    private val secureStore: SecureStore,
    private val okHttpClient: OkHttpClient,
) {
    private val replyReader = ReplyReadService(apiV1, apiV2)

    /** The first reply page overlaps the topic read; remaining pages wait for a successful first page. */
    suspend fun loadTopic(topicId: Long): Result<TopicDetail> = catchingRead {
        coroutineScope {
            val hasToken = !secureStore.personalAccessToken.isNullOrBlank()
            val firstPage = if (hasToken) async { replyReader.firstPage(topicId) } else null
            val publicReplies = if (hasToken) null else async { replyReader.load(topicId, 0, false) }
            var topicWarning: String? = null
            val tokenTopic = if (hasToken) catchingRead { apiV2.topic(topicId).requireResult() } else null
            val topic = tokenTopic?.getOrNull() ?: run {
                topicWarning = tokenTopic?.exceptionOrNull()?.let(::tokenReadError)
                catchingRead { apiV1.topic(topicId).firstOrNull() ?: error("话题不存在或已删除") }
                    .getOrElse { error ->
                        throw IllegalStateException(listOfNotNull(topicWarning, publicReadError(error)).joinToString(" "))
                    }
            }
            val read = if (firstPage != null) {
                replyReader.load(topicId, topic.replies, true, firstPage.await())
            } else {
                val result = checkNotNull(publicReplies).await()
                if (result.complete && result.replies.size < topic.replies) result.copy(
                    warning = "公开接口返回的回复不完整，可能尚未包含最新回复。可在账号设置中配置并验证 Access Token。",
                    complete = false,
                ) else result
            }
            TopicDetail(
                topic,
                read.replies,
                listOfNotNull(topicWarning, read.warning).distinct().joinToString(" ").ifEmpty { null },
                repliesComplete = read.complete && topicWarning == null,
            )
        }
    }

    suspend fun postReply(topicId: Long, content: String): Result<Unit> =
        webSessionService.postReply(topicId, content)

    suspend fun setFavorite(topicId: Long, favorited: Boolean): Result<Unit> =
        webSessionService.setFavoriteTopic(topicId, favorited)

    /** null = undeterminable (logged out, network error); callers keep their current state. */
    suspend fun fetchFavoriteState(topicId: Long): Boolean? = withContext(Dispatchers.IO) {
        runCatching {
            val request = Request.Builder().url("https://www.v2ex.com/t/$topicId").build()
            okHttpClient.newCall(request).execute().use { response ->
                if (!response.isSuccessful) return@use null
                val html = response.body?.string().orEmpty()
                when {
                    html.contains("/unfavorite/topic/$topicId") -> true
                    html.contains("/favorite/topic/$topicId") || html.contains("加入收藏") -> false
                    else -> null
                }
            }
        }.getOrNull()
    }
}
