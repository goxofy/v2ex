import XCTest

final class WebLoginProbeUITests: XCTestCase {
    private func launch(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--scenario", scenario]
        app.launch()
        return app
    }

    private func wait(_ app: XCUIApplication, message: String) -> Void {
        let predicate = NSPredicate(format: "label CONTAINS %@", message)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: app.staticTexts["message"])
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 12), .completed)
    }

    func testSameAddressDOMLoginClosesBrowserAndSavesOnce() -> Void {
        let app = launch("same-path")
        wait(app, message: "LOGIN_REQUIRED")
        app.webViews.buttons["Complete fixture login"].tap()
        wait(app, message: "saved")
        XCTAssertEqual(app.staticTexts["accepted"].label, "accepted=1")
        XCTAssertEqual(app.webViews.count, 0)
    }

    func testAlreadySignedInPageStillUsesProtectedSettings() -> Void {
        let app = launch("automatic")
        wait(app, message: "saved")
        XCTAssertEqual(app.staticTexts["accepted"].label, "accepted=1")
    }

    func testChallengeKeepsBrowserInteractive() -> Void {
        let app = launch("challenge")
        wait(app, message: "CHALLENGE")
        XCTAssertEqual(app.staticTexts["accepted"].label, "accepted=0")
        XCTAssertTrue(app.webViews.firstMatch.exists)
    }

    func testTwoFactorCannotBeSavedAsLoggedIn() -> Void {
        let app = launch("two-factor")
        wait(app, message: "LOGIN_REQUIRED")
        XCTAssertEqual(app.staticTexts["accepted"].label, "accepted=0")
    }

    func testHTTPFailureCannotBeSavedAsLoggedIn() -> Void {
        let app = launch("http-error")
        wait(app, message: "MAIN_HTTP")
        XCTAssertEqual(app.staticTexts["accepted"].label, "accepted=0")
    }

    func testAccountChangedOnSettingsIsRejected() -> Void {
        let app = launch("account-change")
        wait(app, message: "ACCOUNT_CHANGED")
        XCTAssertEqual(app.staticTexts["accepted"].label, "accepted=0")
    }

    func testContentAuthorCannotSupplyAccountIdentity() -> Void {
        let app = launch("content-author")
        wait(app, message: "ACCOUNT_NAVIGATION")
        XCTAssertEqual(app.staticTexts["accepted"].label, "accepted=0")
    }
}
