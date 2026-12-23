import UIKit
import XCTest
@testable import LuminaVaultClient

@MainActor
final class TapToLoadImageTests: XCTestCase {
    private var asked: [URL] = []
    private var tappedMeanwhile: TapToLoadImageModel?

    private func address(_ name: String) throws -> URL {
        try XCTUnwrap(URL(string: "https://site.example/" + name))
    }

    private func model(fails: Bool = false) -> TapToLoadImageModel {
        TapToLoadImageModel(
            fetch: { url in
                self.asked.append(url)
                if fails, self.asked.count == 1 {
                    throw NoteImageError.badResponse
                }
                return Data([1])
            },
            decode: { _ in UIImage() },
        )
    }

    func testNothingIsRequestedBeforeATap() async throws {
        let model = model()
        await model.load()
        XCTAssertEqual(asked, [])
        XCTAssertEqual(try model.phase(for: address("a.png")), .held)
    }

    func testATapLoadsTheImageOnce() async throws {
        let model = model()
        let url = try address("a.png")
        model.ask(for: url)
        XCTAssertEqual(model.phase(for: url), .loading)
        await model.load()
        await model.load()
        XCTAssertEqual(asked, [url])
        guard case .loaded = model.phase(for: url) else { return XCTFail("expected a picture") }
    }

    func testATapDoesNotCountForAnotherAddress() async throws {
        let model = model()
        try model.ask(for: address("a.png"))
        await model.load()
        XCTAssertEqual(try model.phase(for: address("b.png")), .held)
    }

    func testAFailedImageCanBeAskedForAgain() async throws {
        let model = model(fails: true)
        let url = try address("a.png")
        model.ask(for: url)
        let first = model.request
        await model.load()
        XCTAssertEqual(model.phase(for: url), .failed)

        model.ask(for: url)
        XCTAssertNotEqual(model.request, first)
        await model.load()
        guard case .loaded = model.phase(for: url) else { return XCTFail("expected a picture") }
    }

    func testAnImageInItsOwnAddressIsShownWithoutATapOrARequest() async throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { _ in }
        let url = try XCTUnwrap(URL(string: "data:image/png;base64," + picture.base64EncodedString()))
        let model = TapToLoadImageModel()
        model.showInline(url)
        await model.load()
        guard case .loaded = model.phase(for: url) else { return XCTFail("expected a picture") }

        let broken = try XCTUnwrap(URL(string: "data:image/png;base64,AAAA"))
        model.showInline(broken)
        await model.load()
        XCTAssertEqual(model.phase(for: broken), .unavailable)
    }

    func testOnlyAnInlineImageIsShownWithoutATap() async throws {
        let model = model()
        try model.showInline(address("a.png"))
        await model.load()
        XCTAssertEqual(asked, [])
        XCTAssertEqual(try model.phase(for: address("a.png")), .held)
    }

    func testAnAddressThatCanNeverLoadHasNothingToTap() throws {
        for address in ["http://site.example/a.png", "file:///a.png", "images/a.png"] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertEqual(model().phase(for: url), .unavailable, address)
        }
    }

    func testAnswerForAnEarlierTapIsDropped() async throws {
        let first = try address("a.png")
        let later = try address("b.png")
        let model = TapToLoadImageModel(
            fetch: { _ in
                self.tappedMeanwhile?.ask(for: later)
                return Data([1])
            },
            decode: { _ in UIImage() },
        )
        tappedMeanwhile = model
        model.ask(for: first)
        await model.load()
        XCTAssertEqual(model.phase(for: later), .loading)
        XCTAssertEqual(model.phase(for: first), .held)
    }

    func testACancelledLoadStartsAgain() async throws {
        let model = model()
        let url = try address("a.png")
        model.ask(for: url)
        let load = Task { @MainActor in await model.load() }
        load.cancel()
        await load.value
        XCTAssertEqual(model.phase(for: url), .loading)
        await model.load()
        guard case .loaded = model.phase(for: url) else { return XCTFail("expected a picture") }
    }
}
