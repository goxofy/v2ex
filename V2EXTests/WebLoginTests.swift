import XCTest
@testable import V2EX

final class WebLoginTests: XCTestCase {
    private let base = URL(string: "https://www.v2ex.com/")!

    private func evidence(path: String = "/settings", names: [String] = ["fixture_user"],
                          login: Bool = false, challenge: Bool = false) -> WebLoginEvidence {
        WebLoginEvidence(version: 1, origin: "https://www.v2ex.com", path: path,
                         challenge: challenge, loginForm: login, names: names)
    }

    private func load(_ state: inout WebLoginState, path: String, status: Int = 200) -> URL {
        let url = base.appendingPathComponent(String(path.dropFirst()))
        state.navigated()
        state.received(url: url, status: status, challenge: false)
        state.finished(url: url)
        return url
    }

    func testSameSignInURLCanStartButCannotCompleteConfirmation() -> Void {
        var state = WebLoginState(base: base)
        let url = load(&state, path: "/signin")
        XCTAssertEqual(state.inspect(evidence(path: "/signin"), url: url), .openSettings)
        XCTAssertNotEqual(state.inspect(evidence(path: "/signin"), url: url), .confirm("fixture_user"))
        let settings = load(&state, path: "/settings")
        XCTAssertEqual(state.inspect(evidence(), url: settings), .confirm("fixture_user"))
        XCTAssertTrue(state.complete(token: state.generation))
        XCTAssertFalse(state.complete(token: state.generation))
    }

    func testSettingsRequiresFreshNavigationEvenWhenAlreadyVisible() -> Void {
        var state = WebLoginState(base: base)
        let url = load(&state, path: "/settings")
        XCTAssertEqual(state.inspect(evidence(), url: url), .openSettings)
        _ = load(&state, path: "/settings")
        XCTAssertEqual(state.inspect(evidence(), url: url), .confirm("fixture_user"))
    }

    func testFormsTwoFactorAndChallengesNeverNavigateAutomatically() -> Void {
        for page in [evidence(path: "/signin", login: true), evidence(path: "/2fa"), evidence(challenge: true)] {
            var state = WebLoginState(base: base)
            let url = load(&state, path: page.path)
            guard case .wait = state.inspect(page, url: url) else { return XCTFail("Unverified page accepted") }
            XCTAssertNil(state.expectedUsername)
        }
    }

    func testMissingOrAmbiguousAccountCannotConfirm() -> Void {
        for names in [[], ["a", "b"], ["bad/name"], [""], ["name\n"]] {
            var state = WebLoginState(base: base)
            let url = load(&state, path: "/settings")
            guard case .wait = state.inspect(evidence(names: names), url: url) else { return XCTFail("Invalid identity") }
        }
    }

    func testAccountChangeIsRejected() -> Void {
        var state = WebLoginState(base: base)
        let url = load(&state, path: "/settings")
        _ = state.inspect(evidence(), url: url)
        _ = load(&state, path: "/settings")
        guard case .wait = state.inspect(evidence(names: ["other"]), url: url) else { return XCTFail("Account changed") }
    }

    func testHTTPFailuresAndUnfinishedResponsesCannotConfirm() -> Void {
        for code in [0, 204, 302, 401, 403, 429, 500] {
            var state = WebLoginState(base: base)
            let url = load(&state, path: "/settings", status: code)
            XCTAssertFalse(state.accepts(state.generation))
            XCTAssertEqual(state.inspect(evidence(), url: url), .wait(nil))
        }
        var state = WebLoginState(base: base)
        state.navigated()
        state.finished(url: state.settingsURL)
        XCTAssertFalse(state.accepts(state.generation))
    }

    func testFailedNavigationAndCloseInvalidateLateCallbacks() -> Void {
        var state = WebLoginState(base: base)
        _ = load(&state, path: "/settings")
        let token = state.generation
        state.fail()
        XCTAssertFalse(state.complete(token: token))
        _ = load(&state, path: "/settings")
        let next = state.generation
        state.release()
        XCTAssertFalse(state.complete(token: next))
        _ = load(&state, path: "/settings")
        XCTAssertFalse(state.accepts(state.generation))
    }

    func testNavigationInvalidatesOldResultsAndDetectionIsBounded() -> Void {
        var state = WebLoginState(base: base)
        _ = load(&state, path: "/settings")
        let token = state.generation
        for _ in 0..<64 { XCTAssertNotNil(state.beginCheck()) }
        XCTAssertNil(state.beginCheck())
        _ = load(&state, path: "/settings")
        XCTAssertFalse(state.complete(token: token))
        XCTAssertNotNil(state.beginCheck())
    }

    func testOriginAndDocumentPathMustMatch() -> Void {
        var state = WebLoginState(base: base)
        let url = load(&state, path: "/settings")
        for raw in ["https://evil.invalid/settings", "http://www.v2ex.com/settings", "https://www.v2ex.com:444/settings", "https://user@www.v2ex.com/settings"] {
            XCTAssertFalse(state.isSite(URL(string: raw)))
        }
        XCTAssertEqual(state.inspect(evidence(path: "/"), url: url), .wait(nil))
        let foreign = WebLoginEvidence(version: 1, origin: "https://evil.invalid", path: "/settings", challenge: false, loginForm: false, names: ["fixture_user"])
        XCTAssertEqual(state.inspect(foreign, url: url), .wait(nil))
    }

    func testCustomOriginIsPinnedAndNoForeignCookiesAreIncluded() -> Void {
        let state = WebLoginState(base: URL(string: "https://forum.example:8443/")!)
        XCTAssertEqual(state.settingsURL.absoluteString, "https://forum.example:8443/settings")
        XCTAssertFalse(state.isSite(base))
        XCTAssertFalse(state.isSite(URL(string: "https://forum.example/")))
        XCTAssertTrue(state.isSite(state.settingsURL))
    }

    func testExpiredForeignAndPathRestrictedCookiesAreExcluded() -> Void {
        let now = Date()
        func cookie(_ name: String, domain: String = ".v2ex.com", path: String = "/", expired: Bool = false) -> HTTPCookie {
            HTTPCookie(properties: [.name: name, .value: "fixture", .domain: domain, .path: path,
                                   .expires: now.addingTimeInterval(expired ? -60 : 60), .secure: "TRUE"])!
        }
        let state = WebLoginState(base: base)
        XCTAssertEqual(state.cookieHeader([
            cookie("valid"), cookie("expired", expired: true), cookie("foreign", domain: "evil.invalid"),
            cookie("restricted", path: "/settings"), cookie("hostOnly", domain: "v2ex.com")
        ], now: now), "valid=fixture")
    }

    func testMalformedOrOversizedEvidenceIsRejected() -> Void {
        XCTAssertNil(WebLoginEvidence.decode(nil))
        XCTAssertNil(WebLoginEvidence.decode("{}"))
        XCTAssertNil(WebLoginEvidence.decode(String(repeating: "a", count: 16_385)))
        XCTAssertNil(WebLoginEvidence.decode(#"{"version":1,"origin":"https://www.v2ex.com","path":"/settings","challenge":false,"loginForm":false,"names":["bad/name"]}"#))
    }
}
