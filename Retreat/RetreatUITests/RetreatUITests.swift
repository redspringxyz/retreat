import XCTest

/// Run only in an isolated login session. The fixture uses a temporary
/// collection and fake system approvals, background item and daemon.
final class RetreatUITests: XCTestCase {
    @MainActor
    private func fixture() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestScenery"]
        return app
    }

    @MainActor
    func testAddWebsiteFromKeyboard() {
        let app = fixture()
        app.launch()
        let field = app.textFields["collection.addWebsite"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("retreat-test.com\r")
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "retreat-test.com")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    @MainActor
    func testOfflineSetupRecoversWithoutRelaunching() {
        let app = fixture()
        app.launchArguments.append("-UITestOfflineSetup")
        app.launch()
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Copy Diagnostics"].exists)
        retry.click()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.click()
        XCTAssertTrue(app.textFields["collection.addWebsite"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLaunchPerformance() {
        let app = fixture()
        measure(metrics: [XCTApplicationLaunchMetric()]) { app.launch() }
    }
}
