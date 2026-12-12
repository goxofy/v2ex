package com.vibe.v2ex.data.remote

import com.vibe.v2ex.data.model.Reply
import javax.inject.Inject
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope

internal data class ReplyRead(
    val replies: List<Reply>,
    val warning: String? = null,
    val complete: Boolean = true,
)

/** Reads never submit a reply. A failed Token read may use one public GET, without hiding its cause. */
class ReplyReadService @Inject constructor(
    private val apiV1: V2exApiV1,
    private val apiV2: V2exApiV2,
) {
    internal suspend fun firstPage(topicId: Long): Result<List<Reply>> = page(topicId, 1)

    internal suspend fun load(
        topicId: Long,
        total: Int,
        hasToken: Boolean,
        firstPage: Result<List<Reply>>? = null,
    ): ReplyRead = coroutineScope {
        if (!hasToken) {
            return@coroutineScope catchingRead { apiV1.repliesForTopic(topicId).ordered() }.fold(
                onSuccess = { replies ->
                    ReplyRead(replies, if (replies.size < total) {
                        "公开接口返回的回复不完整，可能尚未包含最新回复。可在账号设置中配置并验证 Access Token。"
                    } else null, complete = replies.size >= total)
                },
                onFailure = { error -> ReplyRead(emptyList(), publicReadError(error), complete = false) },
            )
        }
        val first = firstPage ?: page(topicId, 1)
        // A rejected first page must not fan out another nineteen authenticated requests.
        val pageCount = ((total.coerceAtLeast(1).toLong() + 19) / 20).coerceAtMost(20).toInt()
        val results = if (first.isSuccess) {
            listOf(first) + (2..pageCount).map { number -> async { page(topicId, number) } }.map { it.await() }
        } else listOf(first)
        val prefix = mutableListOf<Reply>()
        for (result in results) {
            val rows = result.getOrNull() ?: break
            val unique = rows.ordered()
            prefix.addAll(unique)
            if (unique.size < 20) break
        }
        val replies = prefix.ordered()
        val failure = results.firstNotNullOfOrNull { it.exceptionOrNull() }
        if (failure != null) {
            val fallback = catchingRead { apiV1.repliesForTopic(topicId).ordered() }
            return@coroutineScope fallback.fold(
                onSuccess = { publicReplies ->
                    ReplyRead(
                        if (publicReplies.size > replies.size) publicReplies else replies,
                        "${tokenReadError(failure)} 当前仅显示可读取的回复；公开接口可能延迟或不完整，刚发表的回复可能尚未显示。请重试读取，不要重复发表。",
                        complete = false,
                    )
                },
                onFailure = { error ->
                    ReplyRead(replies, "${tokenReadError(failure)} 公开回复读取也失败：${publicReadError(error)} 请重试读取，不要重复发表。", complete = false)
                },
            )
        }
        ReplyRead(
            replies,
            if (replies.size < total) "回复尚未加载完整（本次最多读取 400 条），最新回复可能未显示，请重试或到网页查看。" else null,
            complete = replies.size >= total,
        )
    }

    private suspend fun page(topicId: Long, number: Int): Result<List<Reply>> = catchingRead {
        apiV2.repliesForTopic(topicId, number).requireResult()
    }

    private fun List<Reply>.ordered(): List<Reply> = distinctBy { it.id }.sortedBy { it.id }
}
