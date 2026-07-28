import XCTest

/// Throwaway probe: the focused forest selection and the dim unfocused one.
/// Delete after use.
final class SelectionProbeUITests: XCTestCase {
    @MainActor
    func testScreenshotSelectionStates() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestScenery"]
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1.5)

        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 600, dy: 120)).click()
        Thread.sleep(forTimeInterval: 0.4)
        try save(window.screenshot(), as: "probe-a-focused")

        let filter = window.textFields.allElementsBoundByIndex.last
        filter?.click()
        Thread.sleep(forTimeInterval: 0.4)
        try save(window.screenshot(), as: "probe-b-unfocused")
    }

    private func save(_ screenshot: XCUIScreenshot, as name: String) throws {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name).png")
        try screenshot.pngRepresentation.write(to: destination)
        print("PROBE-PNG: \(destination.path)")
    }
}
