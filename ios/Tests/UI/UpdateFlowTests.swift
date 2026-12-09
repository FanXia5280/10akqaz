import XCTest

@MainActor
final class UpdateFlowTests: XCTestCase {
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testTransferCapsulesAndInAppUpdateShare() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-update.automatic", "NO", "-lastHost", "192.168.3.9", "-lastPort", "39875"]
        app.launch()
        let transfers = app.tabBars.buttons["传输"]
        XCTAssertTrue(transfers.waitForExistence(timeout: 15))
        transfers.tap()
        XCTAssertTrue(app.buttons["transfer-select-files"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["transfer-select-photos"].exists)
        attach("GlassDrop-iPhone-transfer")
        app.terminate()

        // The Simulator build overrides its installed version to 0.1.0 to exercise a real newer public release.
        app.launchArguments = ["-update.automatic", "YES", "-update.owner", "FanXia5280", "-update.repository", "10akqaz"]
        app.launch()
        let updateNavigation = app.navigationBars["检测到新版本"]
        guard updateNavigation.waitForExistence(timeout: 45) else {
            let settings = app.tabBars.buttons["设置"]
            if settings.isHittable { settings.tap() }
            attach("GlassDrop-iPhone-startup-diagnostic")
            let labels = app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
            XCTFail("Startup must present the update sheet. UI status: " + String(labels.prefix(6000)))
            return
        }
        attach("GlassDrop-iPhone-update")
        let download = app.buttons["update-download"]
        for _ in 0..<4 where !download.exists || !download.isHittable { app.swipeUp() }
        guard download.waitForExistence(timeout: 10), download.isHittable else {
            attach("GlassDrop-iPhone-download-diagnostic")
            let labels = app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
            XCTFail("Update download button must be accessible. UI status: " + String(labels.prefix(6000)))
            return
        }
        download.tap()
        let sharing = app.descendants(matching: .any)["update-system-share"].firstMatch
        XCTAssertTrue(sharing.waitForExistence(timeout: 60), "Verified download must automatically present native system sharing")
        attach("GlassDrop-iPhone-update-share")
    }
}
