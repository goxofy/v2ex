package com.vibe.v2ex.data.remote

import java.io.IOException
import kotlinx.coroutines.CancellationException
import okhttp3.Interceptor
import okhttp3.Response
import retrofit2.HttpException

internal const val MISSING_TOKEN_MESSAGE = "这个功能需要在账号设置里填入 Personal Access Token"
internal const val EXPIRED_TOKEN_MESSAGE =
    "Access Token 已失效或被撤销（401），请到 V2EX Token 设置页重新生成，并在应用账号设置中保存并验证。网页登录与 Token 独立，无需重复发表回复。"
internal const val FORBIDDEN_TOKEN_MESSAGE =
    "Token API 访问被拒绝（403），可能是 Token 失效、权限不足、网站访问限制或自定义反代问题。请先在账号设置中验证 Token；若已过期或被撤销，请重新生成，而不是重复填写旧 Token。"
internal const val REJECTED_TOKEN_API_MESSAGE = "API 未接受请求，请稍后重试或在账号设置中验证 Access Token。"

internal class TokenApiException(message: String) : IOException(message)

/** Only Token API requests use these errors; public reads and cookie-authenticated writes do not. */
internal class TokenApiInterceptor(private val token: () -> String?) : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        if (!request.url.encodedPath.startsWith("/api/v2/")) return chain.proceed(request)
        val authorization = request.header("Authorization")
            ?: token()?.filterNot(Char::isWhitespace)?.takeIf(String::isNotEmpty)?.let { "Bearer $it" }
            ?: throw TokenApiException(MISSING_TOKEN_MESSAGE)
        val response = chain.proceed(request.newBuilder().header("Authorization", authorization).build())
        if (response.code == 401 || response.code == 403) {
            val message = tokenHttpMessage(response.code)
            response.close()
            throw TokenApiException(message)
        }
        return response
    }
}

internal fun tokenHttpMessage(code: Int): String = when (code) {
    401 -> EXPIRED_TOKEN_MESSAGE
    403 -> FORBIDDEN_TOKEN_MESSAGE
    429 -> "请求过于频繁，请稍后再试（429）"
    else -> "服务器返回 $code"
}

internal fun tokenReadError(error: Throwable): String = when (error) {
    is TokenApiException -> error.message ?: REJECTED_TOKEN_API_MESSAGE
    is HttpException -> tokenHttpMessage(error.code())
    is IOException -> "网络连接失败，请检查网络后重试"
    else -> "接口返回的数据格式不符合预期，请稍后重试"
}

internal fun publicReadError(error: Throwable): String = when (error) {
    is HttpException -> "服务器返回 ${error.code()}"
    is IOException -> "网络连接失败，请检查网络后重试"
    else -> "公开接口没有返回有效内容，请稍后重试"
}

internal fun <T> V2Envelope<T>.requireResult(): T {
    if (success == false) throw TokenApiException(REJECTED_TOKEN_API_MESSAGE)
    return result ?: throw TokenApiException("接口没有返回内容，请稍后重试或在账号设置中验证 Access Token。")
}

/** Cancellation is never a read failure and must not initiate a public fallback. */
internal inline fun <T> catchingRead(block: () -> T): Result<T> = try {
    Result.success(block())
} catch (cancelled: CancellationException) {
    throw cancelled
} catch (error: Exception) {
    Result.failure(error)
}
