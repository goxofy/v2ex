import SwiftUI
import WebKit

/// Retains the native editor's paste workaround without reading page credentials.
@MainActor
final class WebLoginProxy: ObservableObject {
    fileprivate weak var webView: WKWebView?
    fileprivate var reconfirm: (() -> Void)?

    func confirmLogin() -> Void { reconfirm?() }

    func pasteClipboard() -> Void {
        guard let webView,
              let text = UIPasteboard.general.string, !text.isEmpty,
              let encoded = try? String(data: JSONEncoder().encode([text]), encoding: .utf8) else { return }
        webView.evaluateJavaScript("""
            (function(t) {
                var el = document.activeElement;
                var ok = el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA');
                if (!ok) {
                    el = Array.from(document.querySelectorAll('input, textarea')).find(function(f) {
                        var type = (f.getAttribute('type') || 'text').toLowerCase();
                        var fits = f.tagName === 'TEXTAREA' ||
                            ['text', 'password', 'email', 'tel', 'number', 'search', 'url'].indexOf(type) >= 0;
                        return fits && !f.value && !f.disabled && f.offsetParent !== null;
                    });
                    if (el) el.focus();
                }
                if (!el) { return false; }
                var start = el.selectionStart == null ? el.value.length : el.selectionStart;
                var end = el.selectionEnd == null ? el.value.length : el.selectionEnd;
                el.value = el.value.slice(0, start) + t + el.value.slice(end);
                var caret = start + t.length;
                if (el.setSelectionRange) { el.setSelectionRange(caret, caret); }
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
                return true;
            })(\(encoded)[0])
        """)
    }
}

/// Confirm authentication inside the same browser that completed the login/challenge.
struct WebLoginView: UIViewRepresentable {
    var onLoggedIn: (String, String) -> Void
    var onVerifyingChanged: (Bool) -> Void = { _ in }
    var onMessageChanged: (String?) -> Void = { _ in }
    var proxy: WebLoginProxy?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        context.coordinator.attach(to: webView)
        context.coordinator.load(V2EXEndpoint.url("/signin"))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) -> Void {
        context.coordinator.update(self)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) -> Void {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver, WKScriptMessageHandler {
        private var parent: WebLoginView
        private weak var webView: WKWebView?
        private var state: WebLoginState
        private var activeNavigation: WKNavigation?
        private var checking: UInt64?
        private var pending: DispatchWorkItem?
        private var timeout: DispatchWorkItem?
        private var isVerifying = false

        init(_ parent: WebLoginView) {
            self.parent = parent
            state = WebLoginState(base: V2EXEndpoint.url("/"))
        }

        func attach(to webView: WKWebView) -> Void {
            self.webView = webView
            webView.navigationDelegate = self
            webView.configuration.websiteDataStore.httpCookieStore.add(self)
            webView.configuration.userContentController.add(self, name: "loginChanged")
            update(parent)
        }

        func update(_ parent: WebLoginView) -> Void {
            if self.parent.proxy !== parent.proxy { self.parent.proxy?.reconfirm = nil }
            self.parent = parent
            parent.proxy?.webView = webView
            parent.proxy?.reconfirm = { [weak self] in self?.confirmAgain() }
            if WebLoginState.origin(state.base) != WebLoginState.origin(V2EXEndpoint.url("/")) {
                state.release()
                pending?.cancel()
                timeout?.cancel()
                webView?.stopLoading()
            }
        }

        func detach() -> Void {
            state.release()
            pending?.cancel()
            timeout?.cancel()
            parent.proxy?.reconfirm = nil
            parent.proxy?.webView = nil
            webView?.configuration.websiteDataStore.httpCookieStore.remove(self)
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: "loginChanged")
            webView?.navigationDelegate = nil
            webView?.stopLoading()
            webView = nil
        }

        func load(_ url: URL) -> Void {
            invalidateNavigation()
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            activeNavigation = webView?.load(request)
        }

        private func confirmAgain() -> Void {
            guard webView != nil,
                  WebLoginState.origin(state.base) == WebLoginState.origin(V2EXEndpoint.url("/")) else { return }
            // A new GET, never reload a previously submitted login or two-factor form.
            load(state.settingsURL)
        }

        private func invalidateNavigation() -> Void {
            state.navigated()
            checking = nil
            pending?.cancel()
            timeout?.cancel()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) -> Void {
            if action.targetFrame?.isMainFrame == true { invalidateNavigation() }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) -> Void {
            invalidateNavigation()
            activeNavigation = navigation
            parent.onMessageChanged(nil)
            setVerifying(state.expectedUsername != nil)
            let token = state.generation
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.state.generation == token, !self.state.ready else { return }
                self.setVerifying(false)
                self.parent.onMessageChanged("网页加载较慢，请完成验证后点重新确认。[MAIN_TIMEOUT]")
            }
            timeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) -> Void {
            if response.isForMainFrame {
                let http = response.response as? HTTPURLResponse
                let challenge = http?.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
                state.received(url: http?.url, status: http?.statusCode ?? 0, challenge: challenge)
                if challenge || http?.statusCode != 200 {
                    setVerifying(false)
                    parent.onMessageChanged("网页尚未通过验证或加载失败，请在网页中处理后重新确认。[MAIN_HTTP]")
                }
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) -> Void {
            guard navigation === activeNavigation else { return }
            timeout?.cancel()
            state.finished(url: webView.url)
            setVerifying(false)
            guard state.accepts(state.generation) else { return }
            webView.evaluateJavaScript(WebLoginEvidence.observationScript(token: state.generation), completionHandler: nil)
            scheduleCheck()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) -> Void {
            navigationFailed(navigation)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) -> Void {
            navigationFailed(navigation)
        }

        private func navigationFailed(_ navigation: WKNavigation?) -> Void {
            guard navigation === activeNavigation else { return }
            state.fail()
            timeout?.cancel()
            pending?.cancel()
            checking = nil
            setVerifying(false)
            parent.onMessageChanged("网页加载失败，请检查网络后重新确认。[MAIN_NETWORK]")
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) -> Void {
            guard message.frameInfo.isMainFrame, let token = message.body as? String,
                  token == String(state.generation) else { return }
            scheduleCheck()
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) -> Void {
            scheduleCheck()
        }

        private func scheduleCheck() -> Void {
            guard state.accepts(state.generation) else { return }
            pending?.cancel()
            let token = state.generation
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.state.accepts(token) else { return }
                self.detectLogin()
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }

        private func detectLogin() -> Void {
            guard checking == nil, let webView, state.isSite(webView.url),
                  WebLoginState.origin(state.base) == WebLoginState.origin(V2EXEndpoint.url("/")),
                  let token = state.beginCheck() else { return }
            let url = webView.url
            checking = token
            webView.evaluateJavaScript(WebLoginEvidence.script) { [weak self, weak webView] result, _ in
                guard let self, let webView, self.state.accepts(token), webView.url == url else { return }
                self.checking = nil
                guard let evidence = WebLoginEvidence.decode(result) else {
                    self.parent.onMessageChanged("无法读取网页登录状态，请重新确认。[DOM_READ]")
                    return
                }
                switch self.state.inspect(evidence, url: url) {
                case .openSettings:
                    self.setVerifying(true)
                    self.load(self.state.settingsURL)
                case .wait(let message):
                    self.setVerifying(false)
                    self.parent.onMessageChanged(message)
                case .confirm(let username):
                    self.checking = token
                    webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self, weak webView] cookies in
                        guard let self, let webView, self.state.accepts(token), webView.url == url,
                              WebLoginState.origin(self.state.base) == WebLoginState.origin(V2EXEndpoint.url("/")) else { return }
                        let cookie = self.state.cookieHeader(cookies)
                        guard !cookie.isEmpty else {
                            self.checking = nil
                            self.parent.onMessageChanged("尚未取得登录 Cookie，请重新确认。[SESSION_DATA]")
                            return
                        }
                        // Cookie retrieval is asynchronous; re-check the account and page before saving.
                        webView.evaluateJavaScript(WebLoginEvidence.script) { [weak self, weak webView] result, _ in
                            guard let self, let webView, self.state.accepts(token), webView.url == url,
                                  WebLoginState.origin(self.state.base) == WebLoginState.origin(V2EXEndpoint.url("/")) else { return }
                            self.checking = nil
                            guard let latest = WebLoginEvidence.decode(result),
                                  self.state.inspect(latest, url: url) == .confirm(username) else {
                                self.parent.onMessageChanged("网页登录状态已变化，请重新确认。[PAGE_CHANGED]")
                                return
                            }
                            guard self.state.complete(token: token) else { return }
                            self.pending?.cancel()
                            self.setVerifying(false)
                            self.parent.onMessageChanged(nil)
                            self.parent.onLoggedIn(cookie, username)
                        }
                    }
                }
            }
        }

        private func setVerifying(_ verifying: Bool) -> Void {
            guard isVerifying != verifying else { return }
            isVerifying = verifying
            parent.onVerifyingChanged(verifying)
        }
    }
}
