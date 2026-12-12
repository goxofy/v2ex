package com.vibe.v2ex.data.remote

import com.vibe.v2ex.data.model.Member
import javax.inject.Inject

data class ProfileRead(
    val member: Member?,
    val source: String? = null,
    val warning: String? = null,
)

class ProfileReadService @Inject constructor(
    private val apiV1: V2exApiV1,
    private val apiV2: V2exApiV2,
) {
    suspend fun load(token: String?, sessionUsername: String?): ProfileRead {
        var tokenWarning: String? = null
        if (!token.isNullOrBlank()) {
            val result = catchingRead {
                apiV2.me("Bearer $token").requireResult().also { require(it.username.isNotBlank()) }
            }
            result.getOrNull()?.let { return ProfileRead(it, "Token 账号") }
            tokenWarning = tokenReadError(checkNotNull(result.exceptionOrNull()))
        }
        val username = sessionUsername?.takeIf(String::isNotBlank)
            ?: return ProfileRead(null, warning = tokenWarning ?: "网页会话缺少账号信息，请重新登录")
        val publicResult = catchingRead {
            apiV1.showMember(username).also { require(it.username.isNotBlank()) }
        }
        return publicResult.fold(
            onSuccess = { member ->
                ProfileRead(
                    member,
                    "公开资料",
                    tokenWarning?.let { "$it 当前显示网页登录账号的公开资料，Token 尚未验证成功。" },
                )
            },
            onFailure = { error ->
                ProfileRead(null, warning = listOfNotNull(tokenWarning, "公开资料也未能加载：${publicReadError(error)}").joinToString(" "))
            },
        )
    }
}
