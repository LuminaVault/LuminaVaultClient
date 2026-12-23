import Foundation
import LuminaVaultShared
import XCTest
@testable import LuminaVaultClient

/// The same cases as the web app's `image-paths.test.ts`: the two readers must
/// find the same file for the same note.
final class NoteImagePathsTests: XCTestCase {
    private let workSpace = UUID()
    private var note: NotePlace {
        NotePlace(path: "work/plans/q3.md", spaceID: workSpace)
    }

    private func link(_ target: String) -> NoteImageReference {
        NoteImageReference(target: target, embed: false)
    }

    private func embed(_ target: String) -> NoteImageReference {
        NoteImageReference(target: target, embed: true)
    }

    private func file(_ path: String, space: UUID? = nil) -> VaultFileDTO {
        VaultFileDTO(id: UUID(), path: path, contentType: "image/png", sizeBytes: 1, sha256: "", spaceId: space)
    }

    func testLinkIsReadFromTheNoteFirstThenFromTheRoot() {
        XCTAssertEqual(NoteImagePaths.directPaths(link("img/a.png"), note: note), ["work/plans/img/a.png", "img/a.png"])
        XCTAssertEqual(NoteImagePaths.directPaths(link("../files/a.png"), note: note), ["work/files/a.png"])
        XCTAssertEqual(NoteImagePaths.directPaths(link("/files/a.png"), note: note), ["files/a.png"])
    }

    func testNoteAtTheRootHasOnePathToTry() {
        let root = NotePlace(path: "q3.md", spaceID: nil)
        XCTAssertEqual(NoteImagePaths.directPaths(link("img/a.png"), note: root), ["img/a.png"])
    }

    func testEmbedWithFolderIsReadFromTheRootFirst() {
        XCTAssertEqual(
            NoteImagePaths.directPaths(embed("img/a.png"), note: note),
            ["img/a.png", "work/plans/img/a.png"],
        )
    }

    func testBareEmbedHasNothingToTry() {
        XCTAssertEqual(NoteImagePaths.directPaths(embed("a.png"), note: note), [])
    }

    func testNeverLeavesTheVault() {
        XCTAssertEqual(NoteImagePaths.directPaths(link("../../../../me/export.png"), note: note), [])
        XCTAssertEqual(NoteImagePaths.directPaths(link("../../../a.png"), note: note), [])
        for target in ["a/../../b.png", "./../x/../b.png", "..//b.png", "/../b.png"] {
            for path in NoteImagePaths.directPaths(link(target), note: note) {
                XCTAssertFalse(path.split(separator: "/").contains(".."), "\(target) gave \(path)")
            }
        }
    }

    func testSkipsNamesTheServerRefusesAndFilesThatAreNotImages() {
        XCTAssertEqual(NoteImagePaths.directPaths(link("a?b.png"), note: note), [])
        XCTAssertEqual(NoteImagePaths.directPaths(link("..\\..\\me.png"), note: note), [])
        XCTAssertEqual(NoteImagePaths.directPaths(link("secret.md"), note: note), [])
        XCTAssertEqual(NoteImagePaths.directPaths(link("diagram.svg"), note: note), [])
    }

    func testSearchNameIsTheFileNameAsItWouldHaveBeenStored() {
        XCTAssertEqual(NoteImagePaths.searchName("deep/Pasted image 1.png"), "Pasted image 1.png")
        XCTAssertEqual(NoteImagePaths.searchName("Shot (1).png"), "Shot 1.png")
        XCTAssertEqual(NoteImagePaths.searchName("PHOTO.HEIC"), "PHOTO.HEIC")
        XCTAssertNil(NoteImagePaths.searchName("notes.md"))
        XCTAssertNil(NoteImagePaths.searchName("???.png"))
    }

    func testClosestNamedPrefersTheFolderThenTheSpaceThenAny() {
        let any = file("zoo/a.png", space: UUID())
        let space = file("work/a.png", space: workSpace)
        let folder = file("work/plans/a.png", space: workSpace)
        XCTAssertEqual(NoteImagePaths.closestNamed([any, space, folder], name: "a.png", note: note)?.path, folder.path)
        XCTAssertEqual(NoteImagePaths.closestNamed([any, space], name: "a.png", note: note)?.path, space.path)
        XCTAssertEqual(NoteImagePaths.closestNamed([any], name: "A.PNG", note: note)?.path, any.path)
    }

    func testClosestNamedTakesWholeNamesOnly() {
        XCTAssertNil(NoteImagePaths.closestNamed([file("work/plans/my-a.png")], name: "a.png", note: note))
    }

    func testVaultNameStemMatchesTheServerRule() {
        XCTAssertEqual(NoteImagePaths.vaultNameStem("My Note"), "My Note")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("日本 語"), "日本 語")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("v0.1_final-draft"), "v0.1_final-draft")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("cafe\u{301}"), "caf\u{e9}")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("a/b"), "a-b")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("Plans 🚀 2027"), "Plans 2027")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("Plan (v2)"), "Plan v2")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("a+b"), "a-b")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("tab\there too"), "tab here too")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("  -.hidden.- "), "hidden")
        XCTAssertEqual(NoteImagePaths.vaultNameStem("🚀"), "")
        XCTAssertEqual(NoteImagePaths.vaultNameStem(" ?? "), "")
    }

    func testIsImagePath() {
        for path in ["a.png", "a.JPG", "x/y.jpeg", "a.webp", "a.gif", "a.heic", "a.HEIF"] {
            XCTAssertTrue(NoteImagePaths.isImagePath(path), path)
        }
        for path in ["a.svg", "a.pdf", "png", "a.png.md", ""] {
            XCTAssertFalse(NoteImagePaths.isImagePath(path), path)
        }
    }
}
