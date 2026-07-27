import XCTest

/// The main window keeps its chrome.
///
/// The defect this pins: `.toolbar(.hidden, for: .windowToolbar)` on the
/// window's content removed the *titlebar* — traffic lights, title and all —
/// and the window shipped bare-headed. The window wears the standard titlebar
/// now (`MainWindow` says why the custom-strip alternative lost), and this
/// test is what says the buttons and the title are really on screen.
///
/// Runs locally only, like the rest of `RetreatUITests` — CI has no windowed
/// session (`ci.yml`).
final class WindowChromeUITests: XCTestCase {
    @MainActor
    func testTheWindowHasTrafficLightsAndATitle() throws {
        let app = XCUIApplication()
        // The stubbed composition: a validated, idle Retreat over a sample
        // collection, so the window under test is the collection window —
        // strip, split view and all — not the setup gate a debug build falls
        // into when it cannot see a real daemon.
        app.launchArguments = ["-UITestScenery"]
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), "No main window appeared")

        XCTAssertTrue(window.buttons[XCUIIdentifierCloseWindow].exists, "Close button missing")
        XCTAssertTrue(window.buttons[XCUIIdentifierMinimizeWindow].exists, "Minimize button missing")
        // The green button is full screen on a resizable window, zoom only on
        // one that cannot go full screen; either way it has to be there.
        XCTAssertTrue(
            window.buttons[XCUIIdentifierFullScreenWindow].exists
                || window.buttons[XCUIIdentifierZoomWindow].exists,
            "Green button missing"
        )

        // The strip's centered title: "Retreat", or setup's own on a Mac that
        // isn't set up (`OnboardingCopy.windowTitle`).
        XCTAssertTrue(
            window.staticTexts["Retreat"].exists
                || window.staticTexts["Set Up Retreat"].exists,
            "No window title on screen"
        )

        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "main-window"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
