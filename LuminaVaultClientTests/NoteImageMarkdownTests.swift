import Foundation
import XCTest
@testable import LuminaVaultClient

final class NoteImageMarkdownTests: XCTestCase {
    /// The images the rewritten markdown holds, read back the way the reader does.
    private func links(in source: String) -> [NoteImageLink] {
        let markdown = NoteImageMarkdown.render(source).markdown
        guard let regex = try? NSRegularExpression(pattern: #"\]\(<(luminavault-image://[^>]+)>\)"#) else { return [] }
        let text = markdown as NSString
        return regex.matches(in: markdown, range: NSRange(location: 0, length: text.length)).map {
            NoteImageLink(providerURL: URL(string: text.substring(with: $0.range(at: 1))), label: "")
        }
    }

    private func vault(_ target: String, embed: Bool = false) -> NoteImageLink.Source {
        .vault(NoteImageReference(target: target, embed: embed))
    }

    // MARK: - Vault images

    func testStandardImageIsAVaultImage() {
        let found = links(in: "Before ![A photo](img/photo.png) after.")
        XCTAssertEqual(found, [NoteImageLink(source: vault("img/photo.png"), width: nil, alt: "A photo")])
    }

    func testTextAroundAnImageIsKept() {
        let rendered = NoteImageMarkdown.render("Before ![a](a.png) after.").markdown
        XCTAssertTrue(rendered.hasPrefix("Before !["))
        XCTAssertTrue(rendered.hasSuffix(") after."))
    }

    func testPathFromTheVaultRoot() {
        XCTAssertEqual(links(in: "![](/assets/a.png)").first?.source, vault("/assets/a.png"))
    }

    func testPercentEncodedNameIsDecodedOnce() {
        XCTAssertEqual(links(in: "![](Trip/My%20Photo%201.png)").first?.source, vault("Trip/My Photo 1.png"))
        XCTAssertEqual(links(in: "![](100%25.png)").first?.source, vault("100%.png"))
        // A bare "%" in a file name is not an encoding.
        XCTAssertEqual(links(in: "![](50%.png)").first?.source, vault("50%.png"))
    }

    func testQueryAndFragmentAreNotPartOfTheFile() {
        XCTAssertEqual(links(in: "![](a.png?raw=1#top)").first?.source, vault("a.png"))
    }

    func testAddressInAngleBracketsMayHoldSpaces() {
        XCTAssertEqual(links(in: "![a](<My Photo (1).png>)").first?.source, vault("My Photo (1).png"))
    }

    func testAddressWithBalancedParentheses() {
        XCTAssertEqual(links(in: "![a](Shot(1).png) tail").first?.source, vault("Shot(1).png"))
    }

    func testTitleIsDropped() {
        XCTAssertEqual(
            links(in: #"![a](a.png "A title")"#),
            [NoteImageLink(source: vault("a.png"), width: nil, alt: "a")],
        )
    }

    func testImageInsideALinkKeepsTheLink() {
        let rendered = NoteImageMarkdown.render("[![a](a.png)](https://example.com/page)")
        XCTAssertTrue(rendered.markdown.hasPrefix("[![a](<luminavault-image://vault?"))
        XCTAssertTrue(rendered.markdown.hasSuffix(">)](https://example.com/page)"))
        XCTAssertEqual(rendered.remoteAddresses, [])
    }

    func testHTMLImage() {
        let found = links(in: #"<img src="img/a.png" alt="A &amp; B" width="120">"#)
        XCTAssertEqual(found, [NoteImageLink(source: vault("img/a.png"), width: 120, alt: "A & B")])
        XCTAssertEqual(links(in: "<IMG SRC='a.png'/>").first?.source, vault("a.png"))
        XCTAssertEqual(NoteImageMarkdown.render("<imgx src=a.png>").markdown, "<imgx src=a.png>")
    }

    // MARK: - Width

    func testWidthAfterABar() {
        XCTAssertEqual(
            links(in: "![photo|300](a.png)"),
            [NoteImageLink(source: vault("a.png"), width: 300, alt: "photo")],
        )
        XCTAssertEqual(links(in: "![photo|300x200](a.png)").first?.width, 300)
        XCTAssertEqual(links(in: "![|64](a.png)"), [NoteImageLink(source: vault("a.png"), width: 64, alt: "")])
    }

    func testABarThatIsNotAWidthStaysInTheText() {
        XCTAssertEqual(
            links(in: "![either|or](a.png)"),
            [NoteImageLink(source: vault("a.png"), width: nil, alt: "either|or")],
        )
        XCTAssertEqual(links(in: "![photo|99999](a.png)").first?.width, nil)
        XCTAssertEqual(links(in: "![photo|](a.png)"), [NoteImageLink(source: vault("a.png"), width: nil, alt: "photo")])
    }

    // MARK: - Obsidian embeds

    func testEmbedByName() {
        XCTAssertEqual(
            links(in: "![[photo.png]]"),
            [NoteImageLink(source: vault("photo.png", embed: true), width: nil, alt: "photo.png")],
        )
    }

    func testEmbedWithWidth() {
        XCTAssertEqual(
            links(in: "![[Pasted image 1.png|300]]"),
            [NoteImageLink(source: vault("Pasted image 1.png", embed: true), width: 300, alt: "Pasted image 1.png")],
        )
        XCTAssertEqual(links(in: "![[photo.png|300x200]]").first?.width, 300)
    }

    func testEmbedWithFolderTextAndAnchor() {
        XCTAssertEqual(
            links(in: "![[trips/photo.png|At the lake]]"),
            [NoteImageLink(source: vault("trips/photo.png", embed: true), width: nil, alt: "At the lake")],
        )
        XCTAssertEqual(links(in: "![[photo.png#crop|200]]").first?.source, vault("photo.png", embed: true))
        XCTAssertEqual(links(in: "![[photo.png|At the lake|200]]").first?.width, 200)
    }

    func testEmbedOfAnythingElseStaysAsText() {
        for source in [
            "![[Another note]]",
            "![[diagram.svg]]",
            "![[report.pdf|300]]",
            "![[photo.png]",
            "![[photo.png\n]]",
        ] {
            XCTAssertEqual(NoteImageMarkdown.render(source).markdown, source)
        }
    }

    func testEmbedIsNeverAnotherSite() {
        let rendered = NoteImageMarkdown.render("![[https://example.com/a.png]]")
        XCTAssertEqual(rendered.remoteAddresses, [])
        XCTAssertEqual(
            links(in: "![[https://example.com/a.png]]").first?.source,
            vault("https://example.com/a.png", embed: true),
        )
    }

    // MARK: - Other sites

    func testRemoteImagesAreListedInOrder() {
        let rendered = NoteImageMarkdown.render(
            "![a](https://one.example/a.png?q=1)\n\n![b](http://two.example/b.png) ![c](//three.example/c.png)",
        )
        XCTAssertEqual(
            rendered.remoteAddresses,
            ["https://one.example/a.png?q=1", "https://two.example/b.png", "https://three.example/c.png"],
        )
        XCTAssertEqual(
            links(in: "![a|80](HTTPS://one.example/a.png)").first?.source,
            .remote("https://one.example/a.png"),
        )
    }

    func testOtherSchemesBecomeTheirText() {
        XCTAssertEqual(NoteImageMarkdown.render("x ![the *text*](file:///etc/passwd) y").markdown, #"x the \*text\* y"#)
        XCTAssertEqual(NoteImageMarkdown.render("![a](javascript:alert(1))").markdown, "a")
        XCTAssertEqual(NoteImageMarkdown.render("![a](https://)").markdown, "a")
    }

    func testOurOwnSchemeWrittenByHandIsNotTrusted() {
        let source = "![x](luminavault-image://remote?src=https://evil.example/x.png)"
        let rendered = NoteImageMarkdown.render(source)
        XCTAssertEqual(rendered.markdown, "x")
        XCTAssertEqual(rendered.remoteAddresses, [])
    }

    func testDataImageIsLeftAlone() {
        let source = "![dot](data:image/png;base64,iVBORw0KGgo=)"
        XCTAssertEqual(NoteImageMarkdown.render(source).markdown, source)
    }

    // MARK: - Code and escapes

    func testCodeIsLeftUntouched() {
        let sources = [
            "```\n![a](a.png)\n![[b.png]]\n```\n",
            "```md\n![a](https://example.com/a.png)\n```",
            "~~~\n![a](a.png)\n~~~\n",
            "- item\n\n    ```\n    ![a](a.png)\n    ```\n",
            "> ```\n> ![a](a.png)\n> ```\n",
            "````\n```\n![a](a.png)\n```\n````\n",
            "Use `![a](a.png)` to add one.",
            "Use ``![[a.png]] and ` `` here.",
            "```\n![a](a.png)",
        ]
        for source in sources {
            let rendered = NoteImageMarkdown.render(source)
            XCTAssertEqual(rendered.markdown, source)
            XCTAssertEqual(rendered.remoteAddresses, [])
        }
    }

    func testImageAfterCodeIsStillRead() {
        XCTAssertEqual(links(in: "```\ncode\n```\n![a](a.png)").count, 1)
        XCTAssertEqual(links(in: "`code` ![a](a.png)").count, 1)
        XCTAssertEqual(links(in: "a lone ` backtick ![a](a.png)").count, 1)
        XCTAssertEqual(links(in: "```one line``` ![a](a.png)").count, 1)
    }

    func testEscapedImageIsLeftUntouched() {
        for source in [#"\![a](a.png)"#, #"!\[a](a.png)"#] {
            XCTAssertEqual(NoteImageMarkdown.render(source).markdown, source)
        }
    }

    func testTextThatIsNotAnImageIsLeftUntouched() {
        for source in [
            "Wow! [a link](a.png)",
            "![a] (a.png)",
            "![a](",
            "![a]()",
            "a < b and <b>bold</b>",
            "![unclosed",
        ] {
            XCTAssertEqual(NoteImageMarkdown.render(source).markdown, source)
        }
    }

    func testTextIsEscapedSoItCannotEndTheImage() {
        let found = links(in: #"![a \] b [c] *d*](a.png)"#)
        XCTAssertEqual(found.first?.alt, "a ] b [c] *d*")
        let rendered = NoteImageMarkdown.render(#"![a \] b](a.png)"#).markdown
        XCTAssertTrue(rendered.hasPrefix(#"![a \] b](<"#), rendered)
    }

    // MARK: - What a provider is handed

    func testLinkSurvivesTheURL() {
        let cases = [
            NoteImageLink(source: vault("a&b=c/d+e #1 (2) [3] é.png"), width: 300, alt: "x & y = z"),
            NoteImageLink(source: vault("photo.png", embed: true), width: nil, alt: ""),
            NoteImageLink(source: .remote("https://example.com/a.png?x=1&y=2#z"), width: 12, alt: "é ] )"),
        ]
        for link in cases {
            XCTAssertEqual(NoteImageLink(providerURL: link.url, label: "ignored"), link)
        }
    }

    func testAURLThatWasNotRewrittenGoesThroughTheSameRules() {
        XCTAssertEqual(
            NoteImageLink(providerURL: URL(string: "https://example.com/a.png"), label: "a").source,
            .remote("https://example.com/a.png"),
        )
        XCTAssertEqual(
            NoteImageLink(providerURL: URL(string: "http://example.com/a.png"), label: "a").source,
            .remote("https://example.com/a.png"),
        )
        XCTAssertEqual(
            NoteImageLink(providerURL: URL(string: "img/My%20Photo.png"), label: "a").source,
            vault("img/My Photo.png"),
        )
        XCTAssertEqual(NoteImageLink(providerURL: URL(string: "file:///etc/passwd"), label: "a").source, .unreadable)
        XCTAssertEqual(
            NoteImageLink(providerURL: URL(string: "luminavault-wikilink://note?target=a"), label: "a").source,
            .unreadable,
        )
        XCTAssertEqual(
            NoteImageLink(providerURL: nil, label: "a"),
            NoteImageLink(source: .unreadable, width: nil, alt: "a"),
        )
    }

    func testAHandWrittenURLOfOurSchemeIsStillAnotherSite() {
        let url = URL(string: "luminavault-image://remote?src=https://evil.example/x.png")
        XCTAssertEqual(NoteImageLink(providerURL: url, label: "").source, .remote("https://evil.example/x.png"))
        let odd = URL(string: "luminavault-image://remote?src=file:///etc/passwd")
        XCTAssertEqual(NoteImageLink(providerURL: odd, label: "").source, .unreadable)
        let nothing = URL(string: "luminavault-image://elsewhere?src=a.png")
        XCTAssertEqual(NoteImageLink(providerURL: nothing, label: "").source, .unreadable)
    }

    func testWhatIsShownInPlaceOfAHeldImage() {
        XCTAssertEqual(
            NoteImageLink.classify(src: "https://example.com/a.png", alt: "").heldMessage,
            "Image from example.com",
        )
        XCTAssertEqual(NoteImageLink.classify(src: "https://example.com/a.png", alt: "A chart").heldMessage, "A chart")
    }

    // MARK: - Where a code block ends

    func testAnUnclosedFenceInAQuoteEndsWithTheQuote() {
        let source = "> ```\n> ![a](a.png)\n\nAfter ![b](https://example.com/b.png)"
        let rendered = NoteImageMarkdown.render(source)
        XCTAssertTrue(rendered.markdown.hasPrefix("> ```\n> ![a](a.png)\n"))
        XCTAssertEqual(rendered.remoteAddresses, ["https://example.com/b.png"])
    }

    func testAnUnclosedFenceInAListItemEndsWithTheItem() {
        let source = "- item\n\n  ```\n  ![a](a.png)\n\nAfter ![b](https://example.com/b.png)"
        let rendered = NoteImageMarkdown.render(source)
        XCTAssertTrue(rendered.markdown.hasPrefix("- item\n\n  ```\n  ![a](a.png)\n"))
        XCTAssertEqual(rendered.remoteAddresses, ["https://example.com/b.png"])
    }

    func testAFenceRightAfterAListMarkerEndsWithTheItem() {
        let source = "1. ```\n   ![a](a.png)\nAfter ![b](https://example.com/b.png)"
        let rendered = NoteImageMarkdown.render(source)
        XCTAssertTrue(rendered.markdown.hasPrefix("1. ```\n   ![a](a.png)\n"))
        XCTAssertEqual(rendered.remoteAddresses, ["https://example.com/b.png"])
    }

    func testBackticksFourSpacesInAreNotAFence() {
        // An indented line, not a fence: the note below it is still read.
        let source = "Text\n\n    ```\n\nAfter ![b](https://example.com/b.png)"
        XCTAssertEqual(NoteImageMarkdown.render(source).remoteAddresses, ["https://example.com/b.png"])
    }

    func testAnUnclosedFenceOutsideAnythingStillRunsToTheEnd() {
        let source = "```\ncode\n\n![b](https://example.com/b.png)"
        let rendered = NoteImageMarkdown.render(source)
        XCTAssertEqual(rendered.markdown, source)
        XCTAssertEqual(rendered.remoteAddresses, [])
    }

    func testAClosedFenceInAQuoteOrAListIsStillOneBlock() {
        let sources = [
            "> ```\n> ![a](a.png)\n> ```\n> ![b](b.png)",
            "- item\n  ```\n  ![a](a.png)\n  ```\n  ![b](b.png)",
        ]
        for source in sources {
            XCTAssertEqual(links(in: source).map(\.source), [vault("b.png")], source)
        }
    }

    func testBackticksFourSpacesInDoNotCloseAFence() {
        let sources = [
            "```\n    ```\n![a](https://example.com/a.png)\n```\n![b](https://example.com/b.png)",
            "- item\n  ```\n      ```\n  ![a](https://example.com/a.png)\n  ```\n  ![b](https://example.com/b.png)",
            "> ```\n> > ```\n> ![a](https://example.com/a.png)\n> ```\n> ![b](https://example.com/b.png)",
        ]
        for source in sources {
            XCTAssertEqual(
                NoteImageMarkdown.render(source).remoteAddresses, ["https://example.com/b.png"], source,
            )
        }
    }

    func testAFenceIsMeasuredFromTheItemItSitsIn() {
        let sources = [
            // Back in the outer item after a nested one.
            "- x\n  - y\n\n  ```\n  ![a](https://example.com/a.png)\n     ```\n  ![b](https://example.com/b.png)",
            // A ">" inside the block is code, not a quote.
            "- x\n  ```\n  > q\n  ![a](https://example.com/a.png)\n  ```\n  ![b](https://example.com/b.png)",
            // The list before a quote says nothing about the quote.
            "- x\n\n> ```\n>     ```\n> ![a](https://example.com/a.png)\n> ```\n> ![b](https://example.com/b.png)",
        ]
        for source in sources {
            XCTAssertEqual(
                NoteImageMarkdown.render(source).remoteAddresses, ["https://example.com/b.png"], source,
            )
        }
    }

    func testAClosingFenceUpToThreeSpacesInStillCloses() {
        let source = "```\n![a](https://example.com/a.png)\n   ```\n![b](https://example.com/b.png)"
        XCTAssertEqual(NoteImageMarkdown.render(source).remoteAddresses, ["https://example.com/b.png"])
    }

    // MARK: - Long notes

    /// Reading ahead for nothing is what made this slow, so that is what is
    /// counted: no clock, and the same answer on any machine.
    func testImagesThatNeverCloseAreReadOnce() {
        for lines in [2000, 20000] {
            let source = String(repeating: "![abc\n", count: lines)
            let measured = NoteImageMarkdown.measured(source)
            XCTAssertEqual(measured.rendered.markdown, source)
            XCTAssertLessThanOrEqual(measured.wasted, 2 * source.count, "\(lines) lines")
        }
    }

    func testImagesAfterOpeningsThatNeverCloseAreStillRead() {
        let source = String(repeating: "![abc\n", count: 3000) + "\n![b](https://example.com/b.png)"
        XCTAssertEqual(NoteImageMarkdown.render(source).remoteAddresses, ["https://example.com/b.png"])
        // A "]" further down the paragraph closes the last opening, and only that one.
        let closed = String(repeating: "![abc\n", count: 50) + "](a.png)"
        XCTAssertEqual(links(in: closed).count, 1)
    }

    func testReadingAheadStopsAtItsBudget() {
        let shapes = [
            "![a](",
            "![[",
            "![a ![",
            "<img ",
            "`` ` ",
            "![a](<",
            "![a](x \"",
        ]
        for shape in shapes {
            let source = String(repeating: shape, count: 20000)
            let measured = NoteImageMarkdown.measured(source)
            XCTAssertEqual(measured.rendered.markdown, source, shape)
            XCTAssertEqual(measured.rendered.remoteAddresses, [], shape)
            // One more look, at most the whole note, after the budget is spent.
            XCTAssertLessThanOrEqual(
                measured.wasted, NoteImageMarkdown.budget(for: source.count) + source.count, shape,
            )
        }
    }

    func testAnOrdinaryLongNoteIsReadInFull() {
        let paragraph = "Some text with `code`, a lone ` tick, an ![a](a.png) and <b>bold</b>.\n\n"
        let source = String(repeating: paragraph, count: 2000)
        XCTAssertEqual(links(in: source).count, 2000)
    }
}
