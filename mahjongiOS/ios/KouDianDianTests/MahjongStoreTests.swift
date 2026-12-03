import XCTest
@testable import KouDianDian

@MainActor
final class MahjongStoreTests: XCTestCase {
    private func enter(_ codes: [Int], into store: MahjongStore, file: StaticString = #filePath, line: UInt = #line) {
        for code in codes {
            XCTAssertTrue(store.canPick(code), "unexpectedly cannot pick tile code \(code)", file: file, line: line)
            store.pick(code)
        }
        XCTAssertEqual(store.hand.count, store.baseCount, file: file, line: line)
    }

    private func discardFromCall(_ code: Int, in store: MahjongStore, file: StaticString = #filePath, line: UInt = #line) {
        guard let tile = store.hand.first(where: { $0.code == code }) else {
            XCTFail("Expected tile \(code) in hand", file: file, line: line)
            return
        }
        store.selectTile(tile)
        store.confirmDiscard()
    }

    func testJavaScriptCoreBundleResourceAndKnownWaitDecoding() throws {
        XCTAssertNotNil(bundledCoreURL(), "MahjongCore.js must be included in the app bundle")
        let core = try MahjongCore()
        let hand = [0, 1, 2, 9, 10, 11, 18, 19, 20, 27, 27, 33, 33]

        let waits = core.waits(hand, meldCount: 0)

        XCTAssertEqual(waits.map(\.code), [27, 33])
        XCTAssertEqual(waits.map(\.name), ["东", "白"])
        XCTAssertTrue(waits.allSatisfy(\.canZimo))
        XCTAssertTrue(waits.allSatisfy(\.canDianpao))
        XCTAssertEqual(waits.first(where: { $0.code == 27 })?.patterns.first?.pair, [33, 33])
        XCTAssertEqual(waits.first(where: { $0.code == 33 })?.patterns.first?.pair, [27, 27])
        XCTAssertEqual(core.name(of: 33), "白")
    }

    func testThirteenTilesAndDrawAreStoredSeparatelyAndClearDrawWorks() throws {
        try withIsolatedStore { store in
            enter(Array(0...12), into: store)
            store.pick(13)

            XCTAssertEqual(store.hand.map(\.code), Array(0...12))
            XCTAssertEqual(store.draw?.code, 13)
            XCTAssertFalse(store.drawIsSupplement)

            store.clearDraw()
            XCTAssertEqual(store.hand.map(\.code), Array(0...12))
            XCTAssertNil(store.draw)
            XCTAssertFalse(store.awaitingSupplement)
        }
    }

    func testClearSupplementDrawReturnsToSupplementPhase() throws {
        try withIsolatedStore { store in
            enter([0, 0, 0] + Array(1...10), into: store)
            store.applyMeld("mingKong:0")
            XCTAssertTrue(store.awaitingSupplement)

            store.pick(11)
            XCTAssertTrue(store.drawIsSupplement)
            XCTAssertFalse(store.awaitingSupplement)

            store.clearDraw()
            XCTAssertNil(store.draw)
            XCTAssertTrue(store.awaitingSupplement)
            XCTAssertFalse(store.drawIsSupplement)
        }
    }

    func testDiscardingHandTileCanBeUndoneWithOriginalTileIdentity() throws {
        try withIsolatedStore { store in
            enter(Array(0...12), into: store)
            store.pick(13)
            let originalHandIDs = store.hand.map(\.id)
            let originalDrawID = store.draw?.id

            store.selectTile(store.hand[0])
            store.confirmDiscard()

            XCTAssertEqual(store.hand.count, 13)
            XCTAssertEqual(store.hand.map(\.code), Array(1...13))
            XCTAssertEqual(store.discards.map(\.code), [0])
            XCTAssertNil(store.draw)
            XCTAssertTrue(store.canUndo)

            store.undoDiscard()
            XCTAssertEqual(store.hand.map(\.id), originalHandIDs)
            XCTAssertEqual(store.draw?.id, originalDrawID)
            XCTAssertTrue(store.discards.isEmpty)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testDiscardingDrawKeepsDistinctSameCodeTileIdentityAndCanBeUndone() throws {
        try withIsolatedStore { store in
            enter([0, 0] + Array(1...11), into: store)
            store.pick(0)
            let handIDs = store.hand.filter { $0.code == 0 }.map(\.id)
            let draw = try XCTUnwrap(store.draw)

            store.selectTile(draw)
            store.confirmDiscard()

            XCTAssertEqual(store.hand.filter { $0.code == 0 }.map(\.id), handIDs)
            XCTAssertEqual(store.discards.map(\.id), [draw.id])
            XCTAssertNil(store.draw)

            store.undoDiscard()
            XCTAssertEqual(store.hand.filter { $0.code == 0 }.map(\.id), handIDs)
            XCTAssertEqual(store.draw?.id, draw.id)
            XCTAssertTrue(store.discards.isEmpty)
        }
    }

    func testPengRequiresDiscardThenReturnsToBaseHandSize() throws {
        try withIsolatedStore { store in
            enter([0, 0] + Array(1...11), into: store)
            XCTAssertTrue(store.meldOptions.contains("peng:0"))

            store.applyMeld("peng:0")
            XCTAssertTrue(store.callNeedsDiscard)
            XCTAssertEqual(store.hand.count, store.baseCount + 1)

            discardFromCall(11, in: store)
            XCTAssertFalse(store.callNeedsDiscard)
            XCTAssertEqual(store.hand.count, store.baseCount)
            XCTAssertEqual(store.melds.first?.type, "peng")
            XCTAssertEqual(store.melds.first?.codes.count, 3)
        }
    }

    func testMingKongEntersSupplementPhaseAndAcceptsSupplementTile() throws {
        try withIsolatedStore { store in
            enter([0, 0, 0] + Array(1...10), into: store)
            XCTAssertTrue(store.meldOptions.contains("mingKong:0"))

            store.applyMeld("mingKong:0")
            XCTAssertTrue(store.awaitingSupplement)
            XCTAssertEqual(store.melds.first?.type, "mingKong")
            XCTAssertEqual(store.melds.first?.codes.count, 4)
            XCTAssertEqual(store.hand.count, store.baseCount)

            store.pick(11)
            XCTAssertFalse(store.awaitingSupplement)
            XCTAssertTrue(store.drawIsSupplement)
            XCTAssertEqual(store.draw?.code, 11)
        }
    }

    func testAnKongUsingFourHandTilesEntersSupplementPhase() throws {
        try withIsolatedStore { store in
            enter([0, 0, 0, 0] + Array(1...9), into: store)
            store.pick(10)
            XCTAssertTrue(store.meldOptions.contains("anKong:0"))

            store.applyMeld("anKong:0")

            XCTAssertEqual(store.melds.first?.type, "anKong")
            XCTAssertEqual(store.melds.first?.codes.count, 4)
            XCTAssertTrue(store.awaitingSupplement)
            XCTAssertNil(store.draw)
            XCTAssertEqual(store.hand.count, store.baseCount)
        }
    }

    func testAnKongCanUseThreeHandTilesAndTheDrawnFourthTile() throws {
        try withIsolatedStore { store in
            enter([0, 0, 0] + Array(1...10), into: store)
            let handIDs = store.hand.filter { $0.code == 0 }.map(\.id)
            store.pick(0)
            let drawnID = try XCTUnwrap(store.draw?.id)

            XCTAssertTrue(store.meldOptions.contains("anKong:0"))
            store.applyMeld("anKong:0")

            XCTAssertEqual(store.melds.first?.type, "anKong")
            XCTAssertEqual(store.melds.first?.codes.count, 4)
            XCTAssertTrue(store.awaitingSupplement)
            XCTAssertNil(store.draw)
            XCTAssertEqual(store.hand.count, store.baseCount)
            XCTAssertTrue(store.hand.allSatisfy { !handIDs.contains($0.id) })
            XCTAssertNotNil(drawnID)
        }
    }

    func testFifthCopyCannotBePicked() throws {
        try withIsolatedStore { store in
            enter([0, 0, 0, 0] + Array(1...9), into: store)
            XCTAssertFalse(store.canPick(0))
        }
    }

    func testAddedKongIsAvailableAfterFourExposedMelds() throws {
        try withIsolatedStore { store in
            enter([0, 0, 1, 1, 2, 2, 3, 3, 9, 10, 11, 12, 13], into: store)

            for (code, discardCode) in [(0, 9), (1, 10), (2, 11), (3, 12)] {
                XCTAssertTrue(store.meldOptions.contains("peng:\(code)"))
                store.applyMeld("peng:\(code)")
                discardFromCall(discardCode, in: store)
            }
            XCTAssertEqual(store.melds.count, 4)
            XCTAssertEqual(store.hand.count, 1)

            store.pick(0)
            XCTAssertTrue(store.meldOptions.contains("addedKong:0"))
            store.applyMeld("addedKong:0")

            XCTAssertEqual(store.melds.count, 4)
            XCTAssertEqual(store.melds.first(where: { $0.code == 0 })?.type, "addedKong")
            XCTAssertEqual(store.melds.first(where: { $0.code == 0 })?.codes.count, 4)
            XCTAssertTrue(store.awaitingSupplement)
            XCTAssertNil(store.draw)
        }
    }

    func testLegacyAddedKongActionRemainsSupported() throws {
        try withIsolatedStore { store in
            enter([0, 0] + Array(1...11), into: store)
            store.applyMeld("peng:0")
            discardFromCall(11, in: store)
            store.pick(0)

            store.applyMeld("addedKong")

            XCTAssertEqual(store.melds.first?.type, "addedKong")
            XCTAssertEqual(store.melds.first?.codes.count, 4)
            XCTAssertTrue(store.awaitingSupplement)
        }
    }

    func testSupplementStatusSurvivesSavedTableReload() throws {
        try withIsolatedDefaults { defaults in
            let first = MahjongStore(defaults: defaults)
            for code in [0, 0, 0] + Array(1...10) { first.pick(code) }
            first.applyMeld("mingKong:0")
            first.pick(11)
            let drawID = try XCTUnwrap(first.draw?.id)

            let reloaded = MahjongStore(defaults: defaults)
            XCTAssertEqual(reloaded.draw?.id, drawID)
            XCTAssertTrue(reloaded.drawIsSupplement)
            XCTAssertFalse(reloaded.awaitingSupplement)
        }
    }

    func testVersionComparisonHandlesVPrefixAndNumericComponents() {
        XCTAssertTrue(MahjongStore.isNewerVersion("v1.10.0", than: "1.9.9"))
        XCTAssertFalse(MahjongStore.isNewerVersion("v1.2.0", than: "1.2.0"))
        XCTAssertFalse(MahjongStore.isNewerVersion("v1.2.0", than: "1.2.1"))
    }
}
