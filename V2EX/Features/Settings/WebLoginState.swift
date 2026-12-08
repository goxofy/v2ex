import Foundation

struct WebLoginEvidence: Decodable, Equatable {
    let version: Int
    let origin: String
    let path: String
    let challenge: Bool
    let loginForm: Bool
    let names: [String]

    static func decode(_ value: Any?) -> WebLoginEvidence? {
        guard let raw = value as? String, raw.utf8.count <= 16_384,
              let data = raw.data(using: .utf8),
              let evidence = try? JSONDecoder().decode(Self.self, from: data),
              evidence.version == 1, evidence.names.count <= 8,
              evidence.names.allSatisfy(validUsername) else { return nil }
        return evidence
    }

    static func validUsername(_ value: String) -> Bool {
        value.range(of: #"\A[A-Za-z0-9_]{1,100}\z"#, options: .regularExpression) != nil
    }

    // Read navigation identity only, never field values or arbitrary content authors.
    static let script = #"""
        (function() {
          var doc = document.documentElement.cloneNode(true);
          doc.querySelectorAll('script,style,template,noscript,.topic_content,.reply_content,.topic_append').forEach(function(el) { el.remove(); });
          function local(value) {
            try {
              var url = new URL(value, location.href);
              return url.origin === location.origin && !url.username && !url.password ? url : null;
            } catch (_) { return null; }
          }
          var names = [];
          doc.querySelectorAll('#Top a[href], .site-nav a[href], #site-header-menu a[href]').forEach(function(link) {
            var url = local(link.getAttribute('href'));
            var match = url && url.pathname.match(/^\/member\/([A-Za-z0-9_]{1,100})$/);
            if (match && names.indexOf(match[1]) < 0) names.push(match[1]);
          });
          var title = doc.querySelector('title');
          var path = location.pathname.replace(/\/+$/, '') || '/';
          var challenge = /just a moment|attention required/i.test(title ? title.textContent : '') || !!doc.querySelector('#challenge-form');
          var loginForm = Array.from(doc.querySelectorAll('form[action]')).some(function(form) {
            var url = local(form.getAttribute('action'));
            return url && /^\/(signin|2fa)\/?$/.test(url.pathname);
          }) || (path === '/signin' && !!doc.querySelector('input[type="password"]'));
          return JSON.stringify({version: 1, origin: location.origin, path: path,
            challenge: challenge, loginForm: loginForm, names: names});
        })()
        """#

    static func observationScript(token: UInt64) -> String {
        """
        (function() {
          if (window.__v2exLoginObserver) window.__v2exLoginObserver.disconnect();
          var timer = null, count = 0;
          var observer = new MutationObserver(function() {
            if (timer !== null || count >= 64) return;
            timer = setTimeout(function() {
              timer = null;
              if (++count >= 64) observer.disconnect();
              window.webkit.messageHandlers.loginChanged.postMessage('\(token)');
            }, 250);
          });
          observer.observe(document.documentElement, {subtree: true, childList: true,
            attributes: true, attributeFilter: ['href', 'action', 'type', 'id', 'class']});
          window.__v2exLoginObserver = observer;
        })()
        """
    }
}

enum WebLoginAction: Equatable {
    case openSettings
    case confirm(String)
    case wait(String?)
}

/// One browser lifetime; navigation invalidates all outstanding DOM/cookie callbacks.
struct WebLoginState {
    let base: URL
    private(set) var generation: UInt64 = 0
    private(set) var expectedUsername: String?
    private(set) var ready = false
    private var responseURL: URL?
    private var failed = false
    private var released = false
    private var notified = false
    private var checks = 0
    private var candidateGeneration: UInt64?

    init(base: URL) { self.base = base }

    var settingsURL: URL { base.appendingPathComponent("settings") }

    static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    func isSite(_ url: URL?) -> Bool {
        guard let url, let origin = Self.origin(base) else { return false }
        return Self.origin(url) == origin
    }

    static func path(_ url: URL) -> String {
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "/" + path
    }

    mutating func navigated() -> Void {
        generation &+= 1
        ready = false
        responseURL = nil
        failed = false
        checks = 0
    }

    mutating func received(url: URL?, status: Int, challenge: Bool) -> Void {
        guard !released, !notified else { return }
        guard status == 200, isSite(url), !challenge else { fail(); return }
        responseURL = url
    }

    mutating func finished(url: URL?) -> Void {
        ready = !failed && isSite(url) && responseURL == url
    }

    func accepts(_ token: UInt64) -> Bool {
        !released && !notified && !failed && ready && generation == token
    }

    mutating func beginCheck() -> UInt64? {
        guard accepts(generation), checks < 64 else { return nil }
        checks += 1
        return generation
    }

    mutating func fail() -> Void {
        failed = true
        ready = false
        generation &+= 1
    }

    mutating func release() -> Void {
        released = true
        fail()
    }

    mutating func inspect(_ evidence: WebLoginEvidence, url: URL?) -> WebLoginAction {
        guard accepts(generation), let url, isSite(url),
              let origin = URL(string: evidence.origin), isSite(origin),
              evidence.version == 1, evidence.path == Self.path(url) else { return .wait(nil) }
        if evidence.challenge { return .wait("请在网页中完成网站验证，再点重新确认。[CHALLENGE]") }
        if evidence.loginForm || evidence.path == "/2fa" {
            expectedUsername = nil
            return .wait("请继续完成网页登录或两步验证。[LOGIN_REQUIRED]")
        }
        guard evidence.names.count == 1, let name = evidence.names.first,
              WebLoginEvidence.validUsername(name) else {
            return .wait("未识别到当前账号，请完成登录后点重新确认。[ACCOUNT_NAVIGATION]")
        }
        guard let expected = expectedUsername else {
            expectedUsername = name
            candidateGeneration = generation
            return .openSettings
        }
        guard name == expected else { return .wait("网页账号已变化，请关闭登录页后重新打开。[ACCOUNT_CHANGED]") }
        guard evidence.path == "/settings", candidateGeneration != generation else { return .wait("请点重新确认，检查当前网页登录状态。[SETTINGS_PAGE]") }
        return .confirm(name)
    }

    mutating func complete(token: UInt64) -> Bool {
        guard accepts(token) else { return false }
        notified = true
        return true
    }

    func cookieHeader(_ cookies: [HTTPCookie], now: Date = Date()) -> String {
        guard let host = base.host?.lowercased() else { return "" }
        return cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            let matches = domain.hasPrefix(".")
                ? (host == String(domain.dropFirst()) || host.hasSuffix(domain))
                : host == domain
            return matches && (!cookie.isSecure || base.scheme == "https") &&
                (cookie.expiresDate.map { $0 > now } ?? true) && cookie.path == "/" &&
                !cookie.name.isEmpty && !cookie.value.isEmpty &&
                (cookie.name + cookie.value).unicodeScalars.allSatisfy { $0.value >= 0x21 && $0.value <= 0x7e && $0 != ";" }
        }.sorted { $0.name < $1.name }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}
