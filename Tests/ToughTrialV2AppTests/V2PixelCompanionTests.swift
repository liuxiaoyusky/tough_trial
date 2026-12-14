import XCTest
#if os(macOS)
@testable import ToughTrialMac
#else
@testable import ToughTrial
#endif

final class V2PixelCompanionTests: XCTestCase {
    func testHostBundleHasAllDecodableCompanions() throws {
        let catalog = V2PixelCompanionCatalog()
        XCTAssertEqual(catalog.items.count, 105)
        XCTAssertEqual(Set(catalog.items.map(\.id)).count, 105)
        XCTAssertEqual(Set(catalog.items.map(\.filename)).count, 105)
        XCTAssertEqual(catalog.filtered(series: .cozy).count, 30)
        XCTAssertEqual(catalog.filtered(series: .mon).count, 40)
        XCTAssertEqual(catalog.filtered(series: .morimens).count, 35)
        for item in catalog.items {
            let url = try XCTUnwrap(catalog.url(for: item))
            let gif = try XCTUnwrap(V2PixelGIFFrames(url: url, firstFrameOnly: false), item.filename)
            XCTAssertEqual(gif.images.count, item.frames, item.filename)
            XCTAssertGreaterThan(gif.images.count, 1, item.filename)
            XCTAssertEqual(gif.duration * 1000, Double(item.durationMs), accuracy: 1, item.filename)
            XCTAssertEqual(gif.index(at: gif.duration), 0, item.filename)
            XCTAssertEqual(gif.index(at: gif.endTimes[0]), 1, item.filename)
            XCTAssertTrue(gif.images.allSatisfy { $0.width == 64 && $0.height == 48 }, item.filename)
        }
    }

    func testSearchPinAndSceneRandom() throws {
        let catalog = V2PixelCompanionCatalog()
        for query in ["卡斯托尔", "朵尔", "电鼠", "睡猫"] {
            XCTAssertFalse(catalog.filtered(query: query).isEmpty, query)
        }
        let pinned = try XCTUnwrap(catalog.filtered(query: "卡斯托尔").first)
        XCTAssertEqual(catalog.choose(scene: .rest, preferredID: pinned.id), pinned)
        let first = try XCTUnwrap(catalog.choose(scene: .rest))
        XCTAssertEqual(first.scene, .rest)
        let next = try XCTUnwrap(catalog.choose(scene: .rest, excluding: first.id))
        XCTAssertEqual(next.scene, .rest)
        XCTAssertNotEqual(first.id, next.id)
        let url = try XCTUnwrap(catalog.url(for: first))
        let still = try XCTUnwrap(V2PixelGIFFrames(url: url, firstFrameOnly: true))
        XCTAssertEqual(still.images.count, 1)
    }
}
