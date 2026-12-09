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
        // UIKit's root view identifier is not necessarily an accessibility element.
        // Require real native share actions and the IPA preview, not a wrapper marker.
        let nativeActions = app.descendants(matching: .any).matching(
            NSPredicate(format: "label IN %@", argumentArray: [["Copy", "Save to Files", "拷贝", "复制", "存储到文件", "储存到文件"]]))
        guard nativeActions.firstMatch.waitForExistence(timeout: 60) else {
            attach("GlassDrop-iPhone-share-diagnostic")
            let labels = app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
            XCTFail("Verified download must automatically present native system sharing. UI status: " + String(labels.prefix(6000)))
            return
        }
        let packagePreview = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "GlassDrop-v")).firstMatch
        XCTAssertTrue(packagePreview.waitForExistence(timeout: 10), "System sharing must contain the downloaded IPA preview")
        attach("GlassDrop-iPhone-update-share")
    }
}
