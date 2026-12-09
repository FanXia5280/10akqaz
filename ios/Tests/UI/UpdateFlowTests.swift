import XCTest

@MainActor
final class UpdateFlowTests: XCTestCase {
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func fail(_ message: String, app: XCUIApplication, screenshot: String,
                      file: StaticString = #filePath, line: UInt = #line) {
        attach(screenshot)
        // One snapshot avoids racing index-based queries against a changing sheet.
        let snapshot = String(app.debugDescription.prefix(18000))
        print("GLASSDROP_UI_DIAGNOSTIC_BEGIN\n" + snapshot + "\nGLASSDROP_UI_DIAGNOSTIC_END")
        XCTFail(message + "; UI snapshot: " + snapshot, file: file, line: line)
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

        // Discovery uses a known Release fixture; IPA bytes and SHA-256 still use the real public asset.
        app.launchArguments = ["-update.automatic", "YES", "-update.owner", "FanXia5280", "-update.repository", "10akqaz",
                               "-update.metadata-url", "https://raw.githubusercontent.com/FanXia5280/10akqaz/main/ios/Tests/Fixtures/latest-release.json"]
        app.launch()
        let download = app.buttons["update-download"]
        guard download.waitForExistence(timeout: 45) else {
            fail("Startup must show the update download action", app: app, screenshot: "GlassDrop-iPhone-startup-diagnostic")
            return
        }
        print("GLASSDROP_UI_PHASE: startup update sheet download action found")
        attach("GlassDrop-iPhone-update")
        for _ in 0..<4 where !download.isHittable { app.swipeUp() }
        guard download.exists, download.isHittable else {
            fail("Update download action must be accessible", app: app, screenshot: "GlassDrop-iPhone-download-diagnostic")
            return
        }
        print("GLASSDROP_UI_PHASE: tap update download")
        download.tap()
        // Native activity actions may be exposed as cells or buttons depending on iOS.
        let nativeAction = app.descendants(matching: .any).matching(
            NSPredicate(format: "label IN %@", ["Copy", "Save to Files", "拷贝", "存储到文件"])).firstMatch
        let shareRoot = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@", "update-system-share")).firstMatch
        let error = app.staticTexts["update-download-error"]
        let nativeExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: nativeAction)
        let shareExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: shareRoot)
        let errorExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: error)
        _ = XCTWaiter.wait(for: [nativeExpectation, shareExpectation, errorExpectation], timeout: 120)
        guard shareRoot.exists || nativeAction.exists else {
            let errorLabel = error.exists ? error.label : "none"
            fail("Verified download must automatically present native sharing; downloadError=" + errorLabel,
                 app: app, screenshot: "GlassDrop-iPhone-share-diagnostic")
            return
        }
        guard error.exists == false else {
            fail("Update download failed before native sharing: " + error.label,
                 app: app, screenshot: "GlassDrop-iPhone-download-error")
            return
        }
        print("GLASSDROP_UI_PHASE: native share controller found")
        if nativeAction.exists {
            let packagePreview = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "GlassDrop-v")).firstMatch
            guard packagePreview.waitForExistence(timeout: 10) else {
                fail("Native sharing must contain the downloaded IPA preview", app: app, screenshot: "GlassDrop-iPhone-preview-diagnostic")
                return
            }
        }
        attach("GlassDrop-iPhone-update-share")
        print("GLASSDROP_UI_PHASE: native share screenshot captured")
    }
}
