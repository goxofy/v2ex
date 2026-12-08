package com.vibe.v2ex.feature.account

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.os.SystemClock
import android.webkit.JavascriptInterface
import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.SslErrorHandler
import android.net.http.SslError
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.vibe.v2ex.data.remote.BrowserLoginEvidence
import com.vibe.v2ex.data.remote.VerifiedBrowserLogin
import com.vibe.v2ex.data.remote.WebLoginPage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** No page data or credentials cross this bridge; all evidence is re-read from the main frame. */
private class LoginDOMObserver(private val wakeup: (Long) -> Unit) {
    private var lastWakeup: Long = 0

    @JavascriptInterface
    @Synchronized
    fun changed(raw: String): Unit {
        if (raw.length > 20) return
        val token = raw.toLongOrNull() ?: return
        val now = SystemClock.uptimeMillis()
        if (now - lastWakeup < 200) return
        lastWakeup = now
        wakeup(token)
    }
}

/** A real WebView browser session; challenges and two-factor authentication remain interactive. */
@SuppressLint("SetJavaScriptEnabled")
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WebLoginScreen(
    onCancel: () -> Unit,
    onConfirm: suspend (VerifiedBrowserLogin) -> WebLoginConfirmation,
    onReset: suspend () -> Unit,
): Unit {
    var candidate by remember { mutableStateOf<VerifiedBrowserLogin?>(null) }
    var browser by remember { mutableStateOf<WebView?>(null) }
    var verifying by remember { mutableStateOf(false) }
    var resetting by remember { mutableStateOf(false) }
    var browserReady by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var help by remember { mutableStateOf(false) }
    var confirmReset by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val confirm by rememberUpdatedState(onConfirm)
    BackHandler { onCancel() }

    LaunchedEffect(candidate) {
        val pending = candidate ?: return@LaunchedEffect
        verifying = true
        message = null
        try {
            when (confirm(pending)) {
                WebLoginConfirmation.ACCEPTED -> Unit
                WebLoginConfirmation.UNVERIFIED -> message = "登录页面或账号状态已变化，请关闭后重新打开登录页。[SESSION_CHANGED]"
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            message = "登录状态保存失败，请关闭登录页后重试。[SAVE_FAILED]"
        } finally {
            verifying = false
            if (candidate === pending) candidate = null
        }
    }

    if (help) AlertDialog(
        onDismissRequest = { help = false },
        title = { Text("网页登录帮助") },
        text = { Text("网页已登录但没有返回 App 时，请点“重新确认”，它会保留当前会话并访问设置页。不要用“刷新”代替确认；刷新可能重新打开登录页。\n\n请更新 Android System WebView 和 Chrome。验证过程中保持网络稳定，避免切换 VPN、代理或网络。\n\n内嵌浏览器可能受到网站限制，App 无法保证通过 Cloudflare 验证。系统浏览器可以辅助排查，但其中的登录状态不会自动同步回 App。\n\n如果验证码持续异常，可以重置网页登录后再试。") },
        confirmButton = { TextButton(onClick = { help = false }) { Text("知道了") } },
        dismissButton = { TextButton(enabled = browserReady && !resetting, onClick = { help = false; confirmReset = true }) { Text("重置网页登录") } },
    )
    if (confirmReset) AlertDialog(
        onDismissRequest = { confirmReset = false },
        title = { Text("重置网页登录？") },
        text = { Text("将退出当前 App 网页账号，并清除 App 内网页的 Cookie 和站点存储，包括已完成的验证状态。不会删除 Personal Access Token。") },
        confirmButton = {
            TextButton(onClick = {
                confirmReset = false
                val view = browser ?: return@TextButton
                val state = view.tag as WebLoginBrowserState
                val token = state.beginReset()
                candidate = null
                resetting = true
                message = null
                view.stopLoading()
                scope.launch {
                    try {
                        onReset()
                        state.finishReset(token) {
                            view.clearHistory()
                            view.loadUrl("${WebLoginPage.BASE}/signin")
                        }
                    } catch (error: CancellationException) {
                        throw error
                    } catch (_: Exception) {
                        message = "重置失败，请关闭登录页后重试。"
                    } finally { resetting = false }
                }
            }) { Text("重置") }
        },
        dismissButton = { TextButton(onClick = { confirmReset = false }) { Text("取消") } },
    )

    Scaffold(topBar = {
        Column {
            TopAppBar(
                title = { Text(if (resetting) "正在重置…" else if (verifying) "正在确认登录…" else "网页登录") },
                actions = {
                    TextButton(enabled = browserReady && !resetting, onClick = {
                        val view = browser ?: return@TextButton
                        candidate = null
                        message = null
                        val state = view.tag as WebLoginBrowserState
                        val target = state.refreshUrl(view.url)
                        state.navigated()
                        // Explicit GET, never WebView.reload() of a previously submitted login form.
                        view.loadUrl(target, mapOf("Cache-Control" to "no-cache"))
                    }) { Text("刷新") }
                    TextButton(onClick = { help = true }) { Text("帮助") }
                    IconButton(onClick = onCancel) { Icon(Icons.Filled.Close, contentDescription = "关闭") }
                },
            )
            TextButton(
                modifier = Modifier.fillMaxWidth(),
                enabled = browserReady && !resetting && !verifying && candidate == null,
                onClick = {
                    val view = browser ?: return@TextButton
                    val state = view.tag as WebLoginBrowserState
                    val target = state.beginConfirmation() ?: return@TextButton
                    candidate = null
                    message = "正在当前浏览器中确认设置页…"
                    // Keep this WebView and its cookies; never reload a login POST or reset browser data.
                    view.loadUrl(target, mapOf("Cache-Control" to "no-cache"))
                },
            ) { Text("重新确认") }
        }
    }) { padding ->
        Box(Modifier.fillMaxSize().padding(padding)) {
            AndroidView(
                modifier = Modifier.fillMaxSize(),
                factory = { context ->
                    val state = WebLoginBrowserState()
                    WebView(context).apply {
                        tag = state
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.allowFileAccess = false
                        settings.allowContentAccess = false
                        // Authentication evidence must come from the network, not an old settings page.
                        settings.cacheMode = WebSettings.LOAD_NO_CACHE
                        // Preserve the actual Android WebView UA, including its WebView identity.
                        val loginView = this
                        CookieManager.getInstance().apply {
                            setAcceptCookie(true)
                            setAcceptThirdPartyCookies(loginView, true)
                        }
                        var readyToken: Long? = null
                        var checkingToken: Long? = null
                        fun inspectPage(token: Long): Unit {
                            val view = loginView
                            val url = view.url
                            if (readyToken != token || checkingToken == token || !state.accepts(token) ||
                                browser !== view || candidate != null || !WebLoginPage.isSite(url)) return
                            checkingToken = token
                            view.evaluateJavascript(BrowserLoginEvidence.script) { raw ->
                                if (checkingToken == token) checkingToken = null
                                if (!state.accepts(token) || browser !== view || view.url != url || candidate != null) return@evaluateJavascript
                                val evidence = BrowserLoginEvidence.fromJavascript(raw)
                                if (evidence == null) {
                                    message = "无法读取网页登录状态，请点重新确认。[DOM_READ]"
                                    return@evaluateJavascript
                                }
                                when (val action = state.inspect(evidence, url)) {
                                    BrowserLoginAction.OpenSettings -> {
                                        // Stay in this verified browser; do not switch to OkHttp.
                                        state.navigated()
                                        message = "正在当前浏览器中确认设置页…"
                                        view.loadUrl("${WebLoginPage.BASE}/settings", mapOf("Cache-Control" to "no-cache"))
                                    }
                                    is BrowserLoginAction.Wait -> message = action.reason?.message
                                    is BrowserLoginAction.Confirm -> {
                                        val cookies = CookieManager.getInstance()
                                        val cookie = cookies.getCookie("${WebLoginPage.BASE}/settings").orEmpty()
                                        val confirmed = VerifiedBrowserLogin.confirm(evidence, action.username, url, cookie, view.settings.userAgentString) {
                                            state.accepts(token) && browser === view && view.url == url
                                        }
                                        if (confirmed == null) {
                                            message = "设置页已加载，但会话数据不完整，请点重新确认。[SESSION_DATA]"
                                        } else {
                                            cookies.flush()
                                            candidate = confirmed
                                        }
                                    }
                                }
                            }
                        }

                        addJavascriptInterface(LoginDOMObserver { token ->
                            loginView.post {
                                // A bridge notification is only a wake-up, never authentication proof.
                                if (readyToken == token && browser === loginView && WebLoginPage.isSite(loginView.url) && state.observe(token)) {
                                    inspectPage(token)
                                }
                            }
                        }, "V2EXLoginObserver")
                        webViewClient = object : WebViewClient() {
                            override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?): Unit {
                                state.navigated()
                                readyToken = null
                                checkingToken = null
                                candidate = null
                                message = null
                                super.onPageStarted(view, url, favicon)
                            }

                            override fun onPageFinished(view: WebView, url: String?): Unit {
                                super.onPageFinished(view, url)
                                val token = state.current()
                                if (!state.accepts(token) || browser !== view || view.url != url || !WebLoginPage.isSite(url)) return
                                readyToken = token
                                view.evaluateJavascript(BrowserLoginEvidence.observationScript(token), null)
                                inspectPage(token)
                            }

                            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError): Unit {
                                super.onReceivedError(view, request, error)
                                if (request.isForMainFrame && browser === view && state.failed()) {
                                    candidate = null
                                    message = "网页加载失败，请检查网络或查看登录帮助。[MAIN_NETWORK]"
                                }
                            }

                            override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse): Unit {
                                super.onReceivedHttpError(view, request, response)
                                if (request.isForMainFrame && browser === view && state.failed()) {
                                    candidate = null
                                    message = "网站返回 HTTP ${response.statusCode}，请完成页面验证后刷新重试。[MAIN_HTTP]"
                                }
                            }

                            override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError): Unit {
                                handler.cancel()
                                if (browser === view && error.url == view.url && state.failed()) {
                                    candidate = null
                                    message = "网页证书验证失败，未保存登录状态。[MAIN_TLS]"
                                }
                            }
                        }
                        browser = this
                        scope.launch {
                            WebLoginBrowserData.awaitReady()
                            state.initialize {
                                browserReady = true
                                loadUrl("${WebLoginPage.BASE}/signin")
                            }
                        }
                    }
                },
                // No update-time navigation: recomposition must never restart a challenge.
                onRelease = { view ->
                    (view.tag as WebLoginBrowserState).release()
                    if (browser === view) {
                        browser = null
                        browserReady = false
                    }
                    view.removeJavascriptInterface("V2EXLoginObserver")
                    view.stopLoading()
                    view.destroy()
                },
            )
            Column(Modifier.fillMaxWidth().align(Alignment.TopCenter)) {
                if (verifying || resetting) LinearProgressIndicator(Modifier.fillMaxWidth())
                message?.let {
                    Text(it, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onErrorContainer,
                        modifier = Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.errorContainer).padding(8.dp))
                }
            }
        }
    }
}
