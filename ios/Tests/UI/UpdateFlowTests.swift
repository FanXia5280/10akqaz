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
        // This identifier exists only inside the update sheet, not in Settings.
        // SwiftUI navigation titles can be exposed as different AX element types.
        let download = app.buttons["update-download"]
        guard download.waitForExistence(timeout: 45) else {
            attach("GlassDrop-iPhone-startup-diagnostic")
            let navigation = app.navigationBars.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
            let buttons = app.buttons.allElementsBoundByIndex.map { $0.identifier + ":" + $0.label }.joined(separator: " | ")
            let settings = app.tabBars.buttons["设置"]
            if settings.isHittable { settings.tap() }
            let labels = app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
            XCTFail("Startup must present the update sheet's unique download action. Navigation: " + navigation + "; Buttons: " + String(buttons.prefix(3000)) + "; UI status: " + String(labels.prefix(6000)))
            return
        }
        print("GLASSDROP_UI_PHASE: startup update sheet download action found")
        attach("GlassDrop-iPhone-update")
        for _ in 0..<4 where !download.exists || !download.isHittable { app.swipeUp() }
        guard download.waitForExistence(timeout: 10), download.isHittable else {
            attach("GlassDrop-iPhone-download-diagnostic")
            let labels = app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
            XCTFail("Update download button must be accessible. UI status: " + String(labels.prefix(6000)))
            return
        }
        print("GLASSDROP_UI_PHASE: tap verified update download")
        download.tap()
        // UIKit's root view identifier is not necessarily an accessibility element.
        // Use focused native-button queries rather than scanning every AX descendant.
        print("GLASSDROP_UI_PHASE: wait for native share Copy button")
        var hasNativeAction = app.buttons["Copy"].waitForExistence(timeout: 60)
        if !hasNativeAction { hasNativeAction = app.buttons["Save to Files"].waitForExistence(timeout: 10) }
        if !hasNativeAction { hasNativeAction = app.buttons["拷贝"].waitForExistence(timeout: 5) }
        if !hasNativeAction { hasNativeAction = app.buttons["存储到文件"].waitForExistence(timeout: 5) }
        guard hasNativeAction else {
            attach("GlassDrop-iPhone-share-diagnostic")
            let labels = app.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
            XCTFail("Verified download must automatically present native system sharing. UI status: " + String(labels.prefix(6000)))
            return
        }
        print("GLASSDROP_UI_PHASE: native action found, verify downloaded IPA preview")
        let packagePreview = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "GlassDrop-v")).firstMatch
        XCTAssertTrue(packagePreview.waitForExistence(timeout: 10), "System sharing must contain the downloaded IPA preview")
        attach("GlassDrop-iPhone-update-share")
        print("GLASSDROP_UI_PHASE: native share screenshot captured")
    }
}
