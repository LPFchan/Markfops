import AppKit
import SwiftUI
import XCTest
@testable import Markfops

final class ReaderRevealTests: XCTestCase {
    func testInlineConstructRevealsWhenCursorIsInsideOrAtEitherEdge() {
        let text = "A **bold** word"
        let map = MarkdownSourceMap.parse(text)
        let bold = (text as NSString).range(of: "**bold**")

        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: bold.location + 4), [bold])
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: bold.location), [bold])
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: NSMaxRange(bold)), [bold])
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: 0), [])
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: (text as NSString).length), [])
    }

    func testHeadingRevealsWholeLineAndNestedInlineRevealsOutermost() {
        let heading = "# Head *em*\nbody"
        let headingMap = MarkdownSourceMap.parse(heading)
        let headingRange = (heading as NSString).range(of: "# Head *em*")
        XCTAssertEqual(ReaderReveal.ranges(in: headingMap, sourceCursor: 3), [headingRange])
        XCTAssertEqual(ReaderReveal.ranges(in: headingMap, sourceCursor: 9), [headingRange])
        XCTAssertEqual(ReaderReveal.ranges(in: headingMap, sourceCursor: (heading as NSString).length), [])

        let nested = "*a **b** c*"
        let nestedMap = MarkdownSourceMap.parse(nested)
        XCTAssertEqual(
            ReaderReveal.ranges(in: nestedMap, sourceCursor: 5),
            [NSRange(location: 0, length: (nested as NSString).length)]
        )

        let code = "x `code` y"
        let codeMap = MarkdownSourceMap.parse(code)
        XCTAssertEqual(
            ReaderReveal.ranges(in: codeMap, sourceCursor: 4),
            [(code as NSString).range(of: "`code`")]
        )

        let list = "- item"
        XCTAssertEqual(
            ReaderReveal.ranges(in: MarkdownSourceMap.parse(list), sourceCursor: 3),
            [NSRange(location: 0, length: 2)],
            "the item's marker reveals while the cursor is in the item"
        )
    }

    func testListMarkerRevealDoesNotRevealTheTextBeforeTheCursor() {
        let text = "1. Start. `-w` saves:\n\n   ```sh\n   mkdir x\n   ```\n"
        let source = text as NSString
        let map = MarkdownSourceMap.parse(text)
        let block = source.range(of: "```sh\n   mkdir x\n   ```")
        XCTAssertEqual(
            ReaderReveal.ranges(in: map, sourceCursor: source.range(of: "mkdir").location),
            [NSRange(location: 0, length: 3), block],
            "the item's marker and the code block, not the code span between them"
        )
        let reader = ReaderPresentation.build(
            text: text,
            sourceMap: map,
            revealedSourceRanges: ReaderReveal.ranges(in: map, sourceCursor: source.range(of: "mkdir").location)
        ).attributedString.string
        XCTAssertTrue(reader.contains(" -w "), "the code span keeps its backticks hidden in \(reader.debugDescription)")
        XCTAssertTrue(reader.contains("```sh"), "the fences show")
    }

    func testOnlyTheInnermostListItemRevealsItsMarker() {
        let text = "- a\n  - b\n- c"
        let source = text as NSString
        let map = MarkdownSourceMap.parse(text)
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: 2), [NSRange(location: 0, length: 2)])
        XCTAssertEqual(
            ReaderReveal.ranges(in: map, sourceCursor: source.range(of: "b").location),
            [source.range(of: "- ", options: [], range: NSRange(location: 4, length: 5))],
            "the nested item's marker, not the parent's"
        )
        XCTAssertEqual(
            ReaderReveal.ranges(in: map, sourceCursor: source.range(of: "c").location),
            [NSRange(location: source.range(of: "- c").location, length: 2)]
        )
        let ordered = "1. one\n2. two"
        XCTAssertEqual(ReaderReveal.ranges(in: MarkdownSourceMap.parse(ordered), sourceCursor: 9), [NSRange(location: 7, length: 3)])
        let task = "- [ ] do"
        XCTAssertEqual(ReaderReveal.ranges(in: MarkdownSourceMap.parse(task), sourceCursor: 7), [NSRange(location: 0, length: 6)])
    }

    func testFencedCodeBlockRevealsBothFencesAndQuoteRevealsItsMarkers() {
        let text = "Intro\n\n```swift\nlet x = 1\n```\n\nAfter **b**\n"
        let source = text as NSString
        let map = MarkdownSourceMap.parse(text)
        let closingFence = source.range(of: "```", options: .backwards)
        let block = NSRange(
            location: source.range(of: "```swift").location,
            length: NSMaxRange(closingFence) - source.range(of: "```swift").location
        )
        XCTAssertEqual(block, source.range(of: "```swift\nlet x = 1\n```"))
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: source.range(of: "x = 1").location), [block])
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: source.range(of: "```swift").location + 3), [block], "on the opening fence")
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: closingFence.location + 1), [block], "on the closing fence")
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: NSMaxRange(block)), [block], "at the end of the closing fence")
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: NSMaxRange(block) + 1), [], "on the empty line after the block")
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: source.range(of: "After").location), [])
        XCTAssertEqual(ReaderReveal.ranges(in: map, sourceCursor: 2), [])

        let indented = "para\n\n    code\n"
        XCTAssertEqual(ReaderReveal.ranges(in: MarkdownSourceMap.parse(indented), sourceCursor: 10), [])

        let quote = "> one\n> two *em*\n\npara"
        let quoteSource = quote as NSString
        let quoteMap = MarkdownSourceMap.parse(quote)
        let quoteRange = quoteSource.range(of: "> one\n> two *em*")
        XCTAssertEqual(ReaderReveal.ranges(in: quoteMap, sourceCursor: 3), [quoteRange])
        XCTAssertEqual(ReaderReveal.ranges(in: quoteMap, sourceCursor: quoteSource.range(of: "em").location), [quoteRange], "an inline inside the quote reveals with it")
        XCTAssertEqual(ReaderReveal.ranges(in: quoteMap, sourceCursor: quoteSource.range(of: "para").location), [])

        let nested = "> outer\n> > inner\n"
        let nestedMap = MarkdownSourceMap.parse(nested)
        XCTAssertEqual(
            ReaderReveal.ranges(in: nestedMap, sourceCursor: (nested as NSString).range(of: "inner").location),
            [(nested as NSString).range(of: "> outer\n> > inner")]
        )
    }
}

final class ReaderNewlineTests: XCTestCase {
    private func edit(_ text: String, at offset: Int, length: Int = 0) -> MarkdownSourceEdit {
        ReaderNewline.edit(
            in: text as NSString,
            sourceMap: MarkdownSourceMap.parse(text),
            selection: NSRange(location: offset, length: length)
        )
    }

    /// The source after Enter and where the caret lands in it.
    private func after(_ text: String, at offset: Int, length: Int = 0) -> (text: String, caret: Int) {
        let edit = edit(text, at: offset, length: length)
        XCTAssertEqual(edit.kept, [])
        XCTAssertEqual(edit.selection.length, 0)
        return ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement), edit.selection.location)
    }

    private func assertAfter(
        _ text: String, at offset: Int, length: Int = 0,
        is expected: String, caret: Int,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let result = after(text, at: offset, length: length)
        XCTAssertEqual(result.text, expected, file: file, line: line)
        XCTAssertEqual(result.caret, caret, file: file, line: line)
    }

    func testProseAndRawBlocksGetASingleNewline() {
        XCTAssertEqual(edit("Hello world", at: 5), MarkdownSourceEdit(
            range: NSRange(location: 5, length: 0), replacement: "\n",
            selection: NSRange(location: 6, length: 0), kept: []
        ))
        XCTAssertEqual(edit("Hello world", at: 11).replacement, "\n")
        XCTAssertEqual(edit("# Title", at: 7).replacement, "\n")
        XCTAssertEqual(edit("", at: 0).replacement, "\n")
        XCTAssertEqual(edit("para\n\nnext", at: 5).replacement, "\n")
        XCTAssertEqual(edit("---", at: 3).replacement, "\n")
        XCTAssertEqual(edit("```\ncode\n```", at: 6).replacement, "\n")
        XCTAssertEqual(edit("    indented", at: 8).replacement, "\n")
        XCTAssertEqual(edit("| a |\n|---|\n| 1 |", at: 2).replacement, "\n")
        XCTAssertEqual(edit("<div>\nx\n</div>", at: 7).replacement, "\n")
        XCTAssertEqual(edit("---\ntitle: x\n---\nbody", at: 6).replacement, "\n")
        XCTAssertEqual(edit("---\ntitle: x\n---\nbody", at: 20).replacement, "\n")
        // A code block inside an item is still code, not the next item.
        XCTAssertEqual(edit("- item\n\n  ```\n  code\n  ```", at: 16).replacement, "\n")
        // A selection is replaced by the break.
        assertAfter("Hello world", at: 5, length: 3, is: "Hello\nrld", caret: 6)
    }

    func testEnterContinuesAListWithTheSameMarker() {
        assertAfter("- item", at: 6, is: "- item\n- ", caret: 9)
        assertAfter("* item", at: 6, is: "* item\n* ", caret: 9)
        assertAfter("+ item", at: 6, is: "+ item\n+ ", caret: 9)
        assertAfter("- one\n- two", at: 11, is: "- one\n- two\n- ", caret: 14)
        // In the middle of the item the text after the caret becomes the new item.
        assertAfter("- item", at: 4, is: "- it\n- em", caret: 7)
        // A selection is replaced.
        assertAfter("- item", at: 3, length: 2, is: "- i\n- m", caret: 6)
        // A later paragraph of the item still continues the item.
        assertAfter("- item\n\n  second", at: 16, is: "- item\n\n  second\n- ", caret: 19)
    }

    func testEnterNumbersOrderedItemsAndKeepsTheirDelimiter() {
        assertAfter("1. one", at: 6, is: "1. one\n2. ", caret: 10)
        assertAfter("3. three", at: 8, is: "3. three\n4. ", caret: 12)
        assertAfter("3) three", at: 8, is: "3) three\n4) ", caret: 12)
        assertAfter("9. nine", at: 7, is: "9. nine\n10. ", caret: 12)
        XCTAssertEqual(ReaderNewline.nextMarker(after: "12) "), "13) ")
        XCTAssertEqual(ReaderNewline.nextMarker(after: "-   "), "- ")
    }

    func testEnterContinuesATaskItemWithAnUncheckedBox() {
        assertAfter("- [ ] task", at: 10, is: "- [ ] task\n- [ ] ", caret: 17)
        assertAfter("- [x] done", at: 10, is: "- [x] done\n- [ ] ", caret: 17)
        assertAfter("1. [x] done", at: 11, is: "1. [x] done\n2. [ ] ", caret: 19)
    }

    func testEnterKeepsTheIndentOfANestedItemAndTheQuoteAroundAList() {
        assertAfter("- a\n  - b", at: 9, is: "- a\n  - b\n  - ", caret: 14)
        assertAfter("1. a\n   - b", at: 11, is: "1. a\n   - b\n   - ", caret: 17)
        assertAfter("> - item", at: 8, is: "> - item\n> - ", caret: 13)
        assertAfter("- > quoted", at: 10, is: "- > quoted\n  > ", caret: 15)
    }

    func testEnterWithTheCaretBeforeAnItemsContentStartsAnItemAbove() {
        assertAfter("- a\n- b", at: 4, is: "- a\n- \n- b", caret: 9)
        assertAfter("- item", at: 0, is: "- \n- item", caret: 5)
    }

    func testEnterOnAnEmptyItemRemovesItsMarkerAndEndsTheList() {
        assertAfter("- item\n- ", at: 9, is: "- item\n", caret: 7)
        assertAfter("- ", at: 2, is: "", caret: 0)
        assertAfter("1. one\n2. ", at: 10, is: "1. one\n", caret: 7)
        assertAfter("- [ ] task\n- [ ] ", at: 17, is: "- [ ] task\n", caret: 11)
        // Inside a quote the quote stays.
        assertAfter("> - a\n> - ", at: 10, is: "> - a\n> ", caret: 8)
        assertAfter("para\n- ", at: 7, is: "para\n", caret: 5)
        // A nested empty item outdents one level.
        assertAfter("- a\n  - b\n  - ", at: 14, is: "- a\n  - b\n- ", caret: 12)
        assertAfter("1. a\n   - b\n   - ", at: 17, is: "1. a\n   - b\n- ", caret: 14)
        assertAfter("> - a\n>   - b\n>   - ", at: 20, is: "> - a\n>   - b\n> - ", caret: 18)
    }

    func testEnterContinuesAQuoteAndRemovesTheMarkersOfAnEmptyQuoteLine() {
        assertAfter("> quote", at: 7, is: "> quote\n> ", caret: 10)
        assertAfter("> quote", at: 4, is: "> qu\n> ote", caret: 7)
        assertAfter("> > deep", at: 8, is: "> > deep\n> > ", caret: 13)
        // A lazy continuation line continues the quote's markers.
        assertAfter("> a\nb", at: 5, is: "> a\nb\n> ", caret: 8)
        // The caret inside the markers acts at the content start.
        assertAfter("> quote", at: 0, is: "> \n> quote", caret: 5)
        // Only markers: remove them.
        assertAfter("> a\n> ", at: 6, is: "> a\n", caret: 4)
        assertAfter("> ", at: 2, is: "", caret: 0)
        assertAfter("> > a\n> > ", at: 10, is: "> > a\n", caret: 6)
        assertAfter("- > a\n  > ", at: 10, is: "- > a\n  ", caret: 8)
    }
}

@MainActor
final class ReaderOffsetMapEditingTests: XCTestCase {
    private func presentation(_ text: String, reveal: [NSRange] = []) -> ReaderPresentation {
        ReaderPresentation.build(
            text: text,
            sourceMap: MarkdownSourceMap.parse(text),
            revealedSourceRanges: reveal
        )
    }

    private func readerRange(of fragment: String, in presentation: ReaderPresentation) -> NSRange {
        let range = (presentation.attributedString.string as NSString).range(of: fragment)
        XCTAssertNotEqual(range.location, NSNotFound, "missing \(fragment)")
        return range
    }

    func testSourceRangeMapsCharactersAndIncludesHiddenSyntaxStrictlyInside() throws {
        let text = "Some **bold** and `code` [link](https://x.y) here\n- item\n\nsee ![alt](missing.png)"
        let built = presentation(text)
        let source = text as NSString
        let map = built.offsetMap
        XCTAssertEqual(
            built.attributedString.string,
            "Some bold and code link here\n•\titem\n\nsee alt"
        )

        XCTAssertEqual(
            map.sourceRange(forReaderRange: readerRange(of: "bold", in: built)),
            source.range(of: "bold")
        )
        XCTAssertEqual(
            map.sourceRange(forReaderRange: readerRange(of: " bold ", in: built)),
            source.range(of: " **bold** ")
        )
        XCTAssertEqual(
            map.sourceRange(forReaderRange: readerRange(of: "code link", in: built)),
            source.range(of: "code` [link")
        )
        XCTAssertEqual(
            map.sourceRange(forReaderRange: readerRange(of: "alt", in: built)),
            source.range(of: "alt")
        )
        XCTAssertNil(map.sourceRange(forReaderRange: readerRange(of: "•\titem", in: built)))
        XCTAssertNil(map.sourceRange(forReaderRange: readerRange(of: "\n•\t", in: built)))
        XCTAssertNil(map.sourceRange(forReaderRange: NSRange(location: 0, length: 10_000)))
    }

    func testDeletionRangeTakesASubstitutedGlyphsWholeSource() {
        let text = "Some **bold** here\n- item\n- [x] done\n\n---\n\n1. one\nafter"
        let built = presentation(text)
        let source = text as NSString
        let map = built.offsetMap
        XCTAssertEqual(
            built.attributedString.string,
            "Some bold here\n•\titem\n☑\tdone\n\n\u{200B}\n\n1.\tone\nafter"
        )

        // One-to-one text deletes as it does through the plain mapping.
        XCTAssertEqual(map.sourceRange(forDeletionOf: readerRange(of: "bold", in: built)), source.range(of: "bold"))
        XCTAssertEqual(map.sourceRange(forDeletionOf: readerRange(of: " bold ", in: built)), source.range(of: " **bold** "))

        // Any character of a marker deletes the whole marker run.
        let bullet = readerRange(of: "•\t", in: built)
        let dash = NSRange(location: source.range(of: "- item").location, length: 2)
        XCTAssertEqual(map.sourceRange(forDeletionOf: bullet), dash)
        XCTAssertEqual(map.sourceRange(forDeletionOf: NSRange(location: bullet.location + 1, length: 1)), dash)
        XCTAssertEqual(map.sourceRange(forDeletionOf: readerRange(of: "•\titem", in: built)), source.range(of: "- item"))
        XCTAssertEqual(map.sourceRange(forDeletionOf: readerRange(of: "\n•\t", in: built)), source.range(of: "\n- "))
        XCTAssertEqual(map.sourceRange(forDeletionOf: readerRange(of: "☑\t", in: built)), source.range(of: "- [x] "))
        let number = readerRange(of: "1.\t", in: built)
        XCTAssertEqual(
            map.sourceRange(forDeletionOf: NSRange(location: NSMaxRange(number) - 1, length: 1)),
            source.range(of: "1. ")
        )

        // A thematic break is one glyph standing for its whole line.
        XCTAssertEqual(map.sourceRange(forDeletionOf: readerRange(of: "\u{200B}", in: built)), source.range(of: "---"))
        XCTAssertEqual(map.sourceRange(forDeletionOf: readerRange(of: "\u{200B}\n", in: built)), source.range(of: "---\n"))

        XCTAssertNil(map.sourceRange(forDeletionOf: NSRange(location: 3, length: 0)))
        XCTAssertNil(map.sourceRange(forDeletionOf: NSRange(location: 0, length: 10_000)))

        let frontMatter = "---\ntitle: x\n---\nbody"
        let withFrontMatter = presentation(frontMatter)
        XCTAssertEqual(
            withFrontMatter.offsetMap.sourceRange(forDeletionOf: readerRange(of: "title", in: withFrontMatter)),
            (frontMatter as NSString).range(of: "---\ntitle: x\n---")
        )
    }

    func testInsertionOffsetSticksToContentNextToHiddenSyntax() {
        let text = "Some **bold** text"
        let built = presentation(text)
        let bold = readerRange(of: "bold", in: built)
        XCTAssertEqual(built.offsetMap.sourceInsertionOffset(forReaderOffset: bold.location), 7)
        XCTAssertEqual(built.offsetMap.sourceInsertionOffset(forReaderOffset: NSMaxRange(bold)), 11)
        XCTAssertEqual(built.offsetMap.sourceInsertionOffset(forReaderOffset: 2), 2)
        XCTAssertEqual(
            built.offsetMap.sourceRange(forReaderRange: NSRange(location: NSMaxRange(bold), length: 0)),
            NSRange(location: 11, length: 0)
        )

        let adjacent = presentation("**a**_b_")
        XCTAssertEqual(adjacent.attributedString.string, "ab")
        XCTAssertEqual(adjacent.offsetMap.sourceInsertionOffset(forReaderOffset: 0), 2)
        XCTAssertEqual(adjacent.offsetMap.sourceInsertionOffset(forReaderOffset: 1), 3)
        XCTAssertEqual(adjacent.offsetMap.sourceInsertionOffset(forReaderOffset: 2), 7)

        let code = presentation("x `code` y")
        let codeRange = readerRange(of: "code", in: code)
        XCTAssertEqual(code.offsetMap.sourceInsertionOffset(forReaderOffset: codeRange.location), 3)
        XCTAssertEqual(code.offsetMap.sourceInsertionOffset(forReaderOffset: NSMaxRange(codeRange)), 7)
    }

    func testInsertionOffsetLandsAfterBlockPrefixesAndListMarkers() {
        let heading = presentation("# Title\nbody")
        XCTAssertEqual(heading.offsetMap.sourceInsertionOffset(forReaderOffset: 0), 2)

        let quote = presentation("para\n> quote")
        let quoteRange = readerRange(of: "quote", in: quote)
        XCTAssertEqual(quote.offsetMap.sourceInsertionOffset(forReaderOffset: quoteRange.location), 7)

        let list = presentation("- item")
        let item = readerRange(of: "item", in: list)
        XCTAssertEqual(list.offsetMap.sourceInsertionOffset(forReaderOffset: item.location), 2)
        XCTAssertEqual(list.offsetMap.sourceInsertionOffset(forReaderOffset: 0), 0)

        let fenced = presentation("intro\n```swift\nlet x = 1\n```\n")
        let code = readerRange(of: "let x", in: fenced)
        XCTAssertEqual(
            fenced.offsetMap.sourceInsertionOffset(forReaderOffset: code.location),
            ("intro\n```swift\n" as NSString).length
        )
    }

    func testRevealedSyntaxIsEmittedOneToOneAndOtherSyntaxStaysHidden() throws {
        let text = "# Title\nSome **bold** and *em* text\n- item\n```\ncode\n```"
        let source = text as NSString
        let bold = source.range(of: "**bold**")
        let built = presentation(text, reveal: [bold])
        let rendered = built.attributedString.string

        XCTAssertEqual(rendered, "Title\nSome **bold** and em text\n•\titem\ncode\n")
        let opening = (rendered as NSString).range(of: "**")
        let record = try XCTUnwrap(built.offsetMap.records.first {
            $0.readerRange == opening
        })
        XCTAssertEqual(record.role, .syntax)
        XCTAssertFalse(record.isSubstitution)
        XCTAssertTrue(record.isOneToOne)
        XCTAssertEqual(record.sourceRange, NSRange(location: bold.location, length: 2))
        let color = built.attributedString.attribute(.foregroundColor, at: opening.location, effectiveRange: nil) as? NSColor
        XCTAssertEqual(color, ReaderTheme.default.secondaryColor)
        let font = try XCTUnwrap(
            built.attributedString.attribute(.font, at: opening.location, effectiveRange: nil) as? NSFont
        )
        XCTAssertGreaterThan(NSFontManager.shared.weight(of: font), 5)
        XCTAssertEqual(
            built.attributedString.attribute(.ligature, at: opening.location, effectiveRange: nil) as? Int,
            0
        )
        XCTAssertEqual(
            built.offsetMap.sourceRange(forReaderRange: (rendered as NSString).range(of: "**bold**")),
            bold
        )

        let everything = presentation(text, reveal: [NSRange(location: 0, length: source.length)])
        XCTAssertEqual(
            everything.attributedString.string,
            "# Title\nSome **bold** and *em* text\n- item\n```\ncode\n```"
        )
        let link = "[link](https://x.y)"
        let revealedLink = presentation(link, reveal: [NSRange(location: 0, length: (link as NSString).length)])
        XCTAssertEqual(revealedLink.attributedString.string, link)
        XCTAssertNil(revealedLink.attributedString.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertNotNil(revealedLink.attributedString.attribute(.link, at: 1, effectiveRange: nil))
    }

    func testCommonAffixesNeverSplitSurrogatePairs() {
        let old = "ab🦊cd" as NSString
        let new = "ab🦋cd" as NSString
        let affixes = ReaderView.Coordinator.commonAffixes(old, new)
        XCTAssertEqual(affixes.prefix, 2)
        XCTAssertEqual(affixes.suffix, 2)
        let same = ReaderView.Coordinator.commonAffixes("abc", "abc")
        XCTAssertEqual(same.prefix, 3)
        XCTAssertEqual(same.suffix, 0)
        let grown = ReaderView.Coordinator.commonAffixes("ab", "aXb")
        XCTAssertEqual(grown.prefix, 1)
        XCTAssertEqual(grown.suffix, 1)
    }
}

/// Hosts the real container offscreen in formatted mode and edits the reader.
/// The window is never ordered front and no input events are synthesized.
@MainActor
final class FormattedEditingContainerTests: XCTestCase {
    @MainActor
    private struct Host {
        let document: Markfops.Document
        let window: NSWindow
        let hosting: NSHostingView<EditorContainerView>
        let reader: ReaderNSTextView
        let coordinator: ReaderView.Coordinator

        func pump(seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                hosting.layoutSubtreeIfNeeded()
            }
        }

        func readerRange(of fragment: String) throws -> NSRange {
            let range = (reader.string as NSString).range(of: fragment)
            XCTAssertNotEqual(range.location, NSNotFound, "missing \(fragment) in reader")
            return range
        }

        func placeCaret(at offset: Int) {
            reader.setSelectedRange(NSRange(location: offset, length: 0))
        }

        func type(_ string: String) {
            reader.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        var layoutManager: ReaderLayoutManager? {
            reader.layoutManager as? ReaderLayoutManager
        }

        /// Overlay layers whose text is `character`, with their travel.
        func transitionEntries(for character: String) -> [RevealTransitionOverlay.ActiveEntry] {
            (coordinator.revealTransition?.activeEntries ?? []).filter { $0.entry.text.string == character }
        }
    }

    private var hosts: [Host] = []

    override func tearDown() async throws {
        for host in hosts {
            host.window.orderOut(nil)
        }
        hosts.removeAll()
        try await super.tearDown()
    }

    private func makeHost(text: String, size: NSSize = NSSize(width: 900, height: 700)) throws -> Host {
        let document = Document(rawText: text)
        document.headings = MarkdownSourceMap.parse(text).headings
        document.mode = .preview

        let hosting = NSHostingView(rootView: EditorContainerView(
            document: document,
            configuration: .default,
            scrollToHeading: nil,
            isSelected: true
        ))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        // Never ordered front: the operator is using the machine.
        var reader: ReaderNSTextView?
        for _ in 0..<100 where reader == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            hosting.layoutSubtreeIfNeeded()
            if let candidate = document.sharedReaderBridge.morphTextView(),
               document.sharedReaderBridge.morphPresentation() != nil,
               document.sharedEditorBridge.morphTextView() != nil {
                reader = candidate
            }
        }
        let readerView = try XCTUnwrap(reader, "reader should be mounted")
        let coordinator = try XCTUnwrap(document.sharedReaderBridge.coordinator)
        coordinator.playsRefusalSound = false
        let host = Host(
            document: document,
            window: window,
            hosting: hosting,
            reader: readerView,
            coordinator: coordinator
        )
        host.pump(seconds: 0.1)
        hosts.append(host)
        return host
    }

    func testTypingInAParagraphEditsTheSourceAndKeepsTheCaretAfterIt() throws {
        let host = try makeHost(text: "Hello world\n")
        host.placeCaret(at: 5)
        host.type(",")

        XCTAssertEqual(host.document.rawText, "Hello, world\n")
        XCTAssertEqual(host.reader.string, "Hello, world\n")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 6, length: 0))
        XCTAssertTrue(host.document.isDirty)
        XCTAssertEqual(host.document.sharedEditorBridge.morphTextView()?.string, "Hello, world\n")
        XCTAssertEqual(host.coordinator.refusedEditCount, 0)
    }

    func testCaretInsideBoldRevealsSyntaxAndTypingStaysInside() throws {
        let host = try makeHost(text: "Some **bold** text")
        XCTAssertEqual(host.reader.string, "Some bold text")

        let bold = try host.readerRange(of: "bold")
        host.placeCaret(at: bold.location + 2)
        XCTAssertEqual(host.reader.string, "Some **bold** text")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 9, length: 0))

        host.type("X")
        XCTAssertEqual(host.document.rawText, "Some **boXld** text")
        XCTAssertEqual(host.reader.string, "Some **boXld** text")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 10, length: 0))

        // Leaving the construct hides its syntax again.
        host.placeCaret(at: 0)
        XCTAssertEqual(host.reader.string, "Some boXld text")
    }

    func testTypingAtTheVisibleCaretAfterRevealedSyntaxLandsOutsideTheConstruct() throws {
        let host = try makeHost(text: "Some **bold** text")
        let bold = try host.readerRange(of: "bold")
        host.placeCaret(at: NSMaxRange(bold))
        XCTAssertEqual(host.reader.string, "Some **bold** text")
        // The caret sticks to the "d" it was next to, before the closing marks.
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 11, length: 0))

        host.placeCaret(at: 13)
        host.type("X")
        XCTAssertEqual(host.document.rawText, "Some **bold**X text")
        // The caret is now outside the construct, so its syntax hides again.
        XCTAssertEqual(host.reader.string, "Some boldX text")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 10, length: 0))
    }

    func testBackspaceAtTheEndOfABoldWordRemovesOnlyThatCharacter() throws {
        let host = try makeHost(text: "Some **bold** text")
        let bold = try host.readerRange(of: "bold")
        host.placeCaret(at: NSMaxRange(bold))
        host.reader.deleteBackward(nil)
        XCTAssertEqual(host.document.rawText, "Some **bol** text")
        XCTAssertEqual(host.reader.string, "Some **bol** text")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 10, length: 0))
    }

    func testDeletingASelectionAcrossHiddenSyntaxRemovesTheSyntaxToo() throws {
        let host = try makeHost(text: "Some **bold** text")
        let selection = try host.readerRange(of: " bold ")
        host.reader.setSelectedRange(selection)
        host.reader.deleteBackward(nil)
        XCTAssertEqual(host.document.rawText, "Sometext")
        XCTAssertEqual(host.reader.string, "Sometext")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 4, length: 0))
    }

    func testTypingOverAListMarkerIsRefusedButASelectionOverItDeletesItsSource() throws {
        let host = try makeHost(text: "- item\n- two\n\nAfter")
        host.placeCaret(at: try host.readerRange(of: "After").location)
        host.pump(seconds: 0.05)
        XCTAssertEqual(host.reader.string, "•\titem\n•\ttwo\n\nAfter")
        let marker = try host.readerRange(of: "•\titem")
        host.reader.setSelectedRange(marker)
        host.type("x")
        XCTAssertEqual(host.document.rawText, "- item\n- two\n\nAfter")
        XCTAssertEqual(host.reader.string, "•\titem\n•\ttwo\n\nAfter")
        XCTAssertEqual(host.coordinator.refusedEditCount, 1)

        host.reader.setSelectedRange(try host.readerRange(of: "•\ttwo"))
        host.reader.deleteBackward(nil)
        XCTAssertEqual(host.document.rawText, "- item\n\n\nAfter", "the bullet's whole source goes with the selection")
        XCTAssertEqual(host.coordinator.refusedEditCount, 1)
    }

    func testBackspaceIntoATaskBoxOrAThematicBreakRemovesTheWholeConstruct() throws {
        let host = try makeHost(text: "- [ ] task\n\nbefore\n\n---\n\nafter")
        host.placeCaret(at: try host.readerRange(of: "before").location)
        host.pump(seconds: 0.05)
        XCTAssertEqual(host.reader.string, "☐\ttask\n\nbefore\n\n\u{200B}\n\nafter")
        host.reader.setSelectedRange(NSRange(location: 1, length: 1))
        host.reader.deleteBackward(nil)
        XCTAssertEqual(host.document.rawText, "task\n\nbefore\n\n---\n\nafter", "the box and its marker go together")
        host.placeCaret(at: try host.readerRange(of: "before").location)
        host.pump(seconds: 0.05)
        XCTAssertEqual(host.reader.string, "task\n\nbefore\n\n\u{200B}\n\nafter")

        let rule = try host.readerRange(of: "\u{200B}")
        host.placeCaret(at: NSMaxRange(rule))
        host.reader.deleteBackward(nil)
        XCTAssertEqual(host.document.rawText, "task\n\nbefore\n\n\n\nafter")
        XCTAssertEqual(host.reader.string, "task\n\nbefore\n\n\n\nafter")
        XCTAssertEqual(host.coordinator.refusedEditCount, 0)
    }

    func testBackspaceIntoTheFrontMatterRemovesItAndTypingIntoItIsRefused() throws {
        let host = try makeHost(text: "---\ntitle: x\n---\nbody")
        let title = try host.readerRange(of: "title")
        host.placeCaret(at: title.location + 2)
        host.type("y")
        XCTAssertEqual(host.document.rawText, "---\ntitle: x\n---\nbody")
        XCTAssertEqual(host.coordinator.refusedEditCount, 1)

        host.reader.deleteBackward(nil)
        XCTAssertEqual(host.document.rawText, "\nbody")
        XCTAssertEqual(host.reader.string, "\nbody")
        XCTAssertEqual(host.coordinator.refusedEditCount, 1)
    }

    func testTabAndShiftTabMoveAListItemInTheReaderAndUndo() throws {
        let host = try makeHost(text: "- one\n- two\n\npara")
        host.placeCaret(at: try host.readerRange(of: "two").location + 1)
        host.reader.insertTab(nil)
        XCTAssertEqual(host.document.rawText, "- one\n  - two\n\npara")
        XCTAssertEqual(host.reader.selectedRange().location, try host.readerRange(of: "two").location + 1)
        host.reader.insertTab(nil)
        XCTAssertEqual(host.document.rawText, "- one\n  - two\n\npara", "nothing left to nest under")
        host.reader.insertBacktab(nil)
        XCTAssertEqual(host.document.rawText, "- one\n- two\n\npara")

        // A selection over the bullets has no exact source range.
        host.reader.setSelectedRange(NSUnionRange(try host.readerRange(of: "one"), try host.readerRange(of: "two")))
        host.reader.insertTab(nil)
        XCTAssertEqual(host.document.rawText, "- one\n- two\n\npara")
        XCTAssertEqual(host.coordinator.refusedEditCount, 0)

        host.placeCaret(at: try host.readerRange(of: "para").location)
        host.reader.insertTab(nil)
        XCTAssertEqual(host.document.rawText, "- one\n- two\n\n\tpara", "outside a list Tab types a tab")
    }

    func testNestingANewEmptyItemInTheReaderKeepsItAnItem() throws {
        let host = try makeHost(text: "- item")
        host.placeCaret(at: 6)
        host.reader.insertNewline(nil)
        host.reader.insertTab(nil)
        XCTAssertEqual(host.document.rawText, "- item\n  - ")
        XCTAssertEqual(host.reader.string, "•\titem\n- ")
        XCTAssertNil(host.reader.textStorage?.attribute(.readerHeadingLevel, at: 2, effectiveRange: nil))
        host.type("x")
        XCTAssertEqual(host.document.rawText, "- item\n  - x")
        XCTAssertEqual(host.coordinator.refusedEditCount, 0)
    }

    func testComposingInANewItemUnderTextNeverTurnsIntoAHeading() throws {
        let host = try makeHost(text: "판매\n- 토렌트\n- SSD")
        host.placeCaret(at: 2)
        let anywhere = NSRange(location: NSNotFound, length: 0)
        let storage = try XCTUnwrap(host.reader.textStorage)
        func assertNoHeading(_ step: String) {
            storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
                XCTAssertNil(attributes[.readerHeadingLevel], "\(step) at \(range)")
                XCTAssertEqual((attributes[.font] as? NSFont)?.pointSize, 16, "\(step) at \(range)")
            }
        }
        host.reader.insertNewline(nil)
        for key in ["-", " "] {
            host.type(key)
            assertNoHeading("typed \(key)")
        }
        for syllable in ["시", "놀"] {
            host.reader.setMarkedText(syllable, selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
            assertNoHeading("composing \(syllable)")
            let color = storage.attribute(.foregroundColor, at: host.reader.markedRange().location, effectiveRange: nil) as? NSColor
            XCTAssertEqual(color, .textColor, "the marker's dimming does not reach the text")
            host.reader.insertText(syllable, replacementRange: anywhere)
            assertNoHeading("committed \(syllable)")
        }
        XCTAssertEqual(host.document.rawText, "판매\n- 시놀\n- 토렌트\n- SSD")
    }

    func testCompositionTakesTheStyleOfTheBlockItsLineJustBecame() throws {
        let host = try makeHost(text: "제목\n--\n끝")
        // Composing after the underline turns the heading back into text.
        host.placeCaret(at: 2)
        let anywhere = NSRange(location: NSNotFound, length: 0)
        host.placeCaret(at: try host.readerRange(of: "--").location + 2)
        for syllable in ["가", "나"] {
            host.reader.setMarkedText(syllable, selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
            if syllable == "나" {
                let attributes = try XCTUnwrap(host.reader.textStorage?.attributes(at: host.reader.markedRange().location, effectiveRange: nil))
                XCTAssertEqual((attributes[.font] as? NSFont)?.pointSize, 16)
                XCTAssertNil(attributes[.readerHeadingLevel])
            }
            host.reader.insertText(syllable, replacementRange: anywhere)
        }
        XCTAssertEqual(host.document.rawText, "제목\n--가나\n끝")
    }

    /// Every source line of text is one body line tall whatever block it is
    /// in, and an empty line adds exactly one more.
    func testLinesOfTextKeepOnePitchAcrossBlocks() throws {
        let host = try makeHost(text: "하나\ntwo\n- 셋\n- four\n  - `five`\n\nsix\n1. 일곱 😀\n2. eight\n> 아홉\n> かな 漢字")
        host.placeCaret(at: 0)
        let layout = try XCTUnwrap(host.reader.layoutManager)
        var tops: [CGFloat] = []
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, used, _, _, _ in
            tops.append(used.maxY)
        }
        let pitches = zip(tops.dropFirst(), tops).map { $0 - $1 }
        for pitch in pitches {
            XCTAssertEqual(pitch, pitches[0], accuracy: 0.5, "\(pitches)")
        }
    }

    func testARebuildDuringACompositionKeepsIt() throws {
        let anywhere = NSRange(location: NSNotFound, length: 0)
        let changes: [(String, (Host) -> Void)] = [
            ("appearance", { $0.window.appearance = NSAppearance(named: .darkAqua) }),
            ("lines added above", { $0.document.rawText = "외부\n" + $0.document.rawText }),
            ("lines added below", { $0.document.rawText += "\n끝" }),
            ("lines added above and below", { $0.document.rawText = "외부\n" + $0.document.rawText + "\n끝" }),
            ("its line and others edited", {
                $0.document.rawText = "외부\n" + $0.document.rawText.replacingOccurrences(of: "- 시", with: "- 새 시") + "\n끝"
            }),
            ("its line edited and one added right above", {
                $0.document.rawText = $0.document.rawText.replacingOccurrences(of: "- 시", with: "- 외부\n- 새 시")
            }),
            ("the line above it deleted", {
                $0.document.rawText = $0.document.rawText.replacingOccurrences(of: "- 위\n", with: "") + "\n끝"
            }),
        ]
        for (name, change) in changes {
            for selected in [0, 1] {
                let host = try makeHost(text: "- 위\n- 시놀로A\n- SSD")
                host.window.appearance = NSAppearance(named: .aqua)
                host.pump(seconds: 0.1)
                let place = try host.readerRange(of: "A")
                host.reader.setSelectedRange(NSRange(location: place.location, length: selected))
                host.reader.setMarkedText("지", selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
                let presentation = host.document.sharedReaderBridge.morphPresentation()?.attributedString
                change(host)
                host.pump(seconds: 0.3)
                let label = "\(name), \(selected) selected"
                XCTAssertFalse(presentation === host.document.sharedReaderBridge.morphPresentation()?.attributedString, "\(label): rebuilt")
                XCTAssertTrue(host.reader.hasMarkedText(), label)
                let composed = selected == 0 ? "시놀로지A" : "시놀로지"
                XCTAssertTrue(host.reader.string.contains(composed + "\n"), "\(label): \(host.reader.string)")

                // The input method goes on with the same syllable.
                host.reader.setMarkedText("집", selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
                let expected = host.document.rawText.replacingOccurrences(
                    of: "시놀로A",
                    with: selected == 0 ? "시놀로집A" : "시놀로집"
                )
                host.reader.insertText("집", replacementRange: anywhere)
                XCTAssertEqual(host.document.rawText, expected, label)
                XCTAssertEqual(host.coordinator.refusedEditCount, 0, label)
            }
        }
    }

    func testFontSizeResizesBothModesAndKeepsTheMiddleLineInPlace() throws {
        let text = (0..<200).map { "Paragraph \($0) with enough words to wrap when the text gets bigger." }.joined(separator: "\n\n")
        for mode in [EditMode.preview, .edit] {
            let host = try makeHost(text: text)
            host.document.mode = mode
            host.pump(seconds: 1)
            let view: NSTextView = mode == .preview ? host.reader : try XCTUnwrap(host.document.sharedEditorBridge.morphTextView())
            if mode == .preview {
                host.document.sharedReaderBridge.scrollToSourceLineCentered(200)
            } else {
                host.document.sharedEditorBridge.scrollToSourceLineCentered(200)
            }
            func pointSize() -> CGFloat? {
                (view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize
            }
            func anchor() throws -> ViewportAnchor { try XCTUnwrap(view.viewportAnchor()) }
            let before = try anchor()
            let size = try XCTUnwrap(pointSize())

            var configuration = EditorConfiguration.default
            configuration.fontSize += 5
            host.hosting.rootView = EditorContainerView(document: host.document, configuration: configuration, scrollToHeading: nil, isSelected: true)
            host.pump(seconds: 0.2)

            XCTAssertEqual(pointSize(), size + 5, "\(mode)")
            let after = try anchor()
            let source = view.string as NSString
            XCTAssertEqual(
                source.paragraphRange(for: NSRange(location: after.character, length: 0)).location,
                source.paragraphRange(for: NSRange(location: before.character, length: 0)).location,
                accuracy: 80, "\(mode)"
            )
        }
    }

    func testEnterAtTheEndOfAListItemStartsTheNextItemAndEnterOnAnEmptyItemEndsTheList() throws {
        let host = try makeHost(text: "- item")
        host.placeCaret(at: 6)
        host.reader.insertNewline(nil)
        XCTAssertEqual(host.document.rawText, "- item\n- ")
        XCTAssertEqual(host.reader.string, "•\titem\n- ", "the new item's marker is revealed under the caret")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 9, length: 0))

        host.reader.insertNewline(nil)
        XCTAssertEqual(host.document.rawText, "- item\n")
        XCTAssertEqual(host.reader.string, "•\titem\n")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 7, length: 0))
        XCTAssertEqual(host.coordinator.refusedEditCount, 0)
    }

    func testCaretInsideAFencedBlockShowsTheFencesAndTypingRoutesInside() throws {
        let host = try makeHost(text: "Intro\n\n```swift\nlet x = 1\n```\n\nAfter\n")
        XCTAssertEqual(host.reader.string, "Intro\n\nlet x = 1\n\nAfter\n")

        let code = try host.readerRange(of: "let x")
        host.placeCaret(at: code.location + 4)
        XCTAssertEqual(host.reader.string, "Intro\n\n```swift\nlet x = 1\n```\n\nAfter\n")
        // The caret keeps its source position, now past the shown fence line.
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: try host.readerRange(of: "let x").location + 4, length: 0))

        host.type("X")
        XCTAssertEqual(host.document.rawText, "Intro\n\n```swift\nlet Xx = 1\n```\n\nAfter\n")
        XCTAssertEqual(host.reader.string, "Intro\n\n```swift\nlet Xx = 1\n```\n\nAfter\n")
        XCTAssertEqual(host.coordinator.refusedEditCount, 0)

        // Editing the info string on the shown fence line routes there too.
        let info = try host.readerRange(of: "swift")
        host.placeCaret(at: NSMaxRange(info))
        host.type("!")
        XCTAssertEqual(host.document.rawText, "Intro\n\n```swift!\nlet Xx = 1\n```\n\nAfter\n")
        XCTAssertTrue(host.reader.string.contains("```swift!\n"))

        // Leaving the block hides the fences again.
        host.placeCaret(at: 0)
        XCTAssertEqual(host.reader.string, "Intro\n\nlet Xx = 1\n\nAfter\n")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 0, length: 0))

        // A caret on the empty line after the block does not reveal it.
        let after = try host.readerRange(of: "After")
        host.placeCaret(at: after.location - 1)
        XCTAssertEqual(host.reader.string, "Intro\n\nlet Xx = 1\n\nAfter\n")
    }

    func testCaretInsideAQuoteShowsItsMarkers() throws {
        let host = try makeHost(text: "Intro\n\n> one\n> two\n")
        XCTAssertEqual(host.reader.string, "Intro\n\none\ntwo\n")
        let two = try host.readerRange(of: "two")
        host.placeCaret(at: two.location + 1)
        XCTAssertEqual(host.reader.string, "Intro\n\n> one\n> two\n")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: try host.readerRange(of: "two").location + 1, length: 0))
        host.type("X")
        XCTAssertEqual(host.document.rawText, "Intro\n\n> one\n> tXwo\n")
        host.placeCaret(at: 0)
        XCTAssertEqual(host.reader.string, "Intro\n\none\ntXwo\n")
    }

    func testAListMarkerRevealsWhileTheCaretIsOnItsItem() throws {
        let host = try makeHost(text: "- item\n- two\n\nAfter")
        XCTAssertEqual(host.reader.string, "•\titem\n•\ttwo\n\nAfter")
        host.placeCaret(at: try host.readerRange(of: "item").location)
        host.pump(seconds: 0.05)
        XCTAssertEqual(host.reader.string, "- item\n•\ttwo\n\nAfter")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 2, length: 0), "the caret stays on the same source character")
        host.reader.deleteBackward(nil)
        XCTAssertEqual(host.document.rawText, "-item\n- two\n\nAfter", "the revealed marker deletes character by character")
        host.reader.deleteBackward(nil)
        XCTAssertEqual(host.document.rawText, "item\n- two\n\nAfter")
        host.placeCaret(at: try host.readerRange(of: "After").location)
        host.pump(seconds: 0.05)
        XCTAssertEqual(host.reader.string, "item\n•\ttwo\n\nAfter")
    }

    func testCommandZAndShiftCommandZReachTheDocumentHistoryFromTheReader() throws {
        let host = try makeHost(text: "Hello world")
        host.window.makeFirstResponder(host.reader)
        host.placeCaret(at: 5)
        host.type("!")
        XCTAssertEqual(host.document.rawText, "Hello! world")
        XCTAssertTrue(host.reader.tryToPerform(NSSelectorFromString("undo:"), with: nil))
        host.pump(seconds: 0.1)
        XCTAssertEqual(host.document.rawText, "Hello world")
        XCTAssertEqual(host.reader.string, "Hello world")
        XCTAssertTrue(host.reader.tryToPerform(NSSelectorFromString("redo:"), with: nil))
        host.pump(seconds: 0.1)
        XCTAssertEqual(host.document.rawText, "Hello! world")
        XCTAssertEqual(host.reader.string, "Hello! world")
        let undoItem = NSMenuItem(title: "Undo", action: NSSelectorFromString("undo:"), keyEquivalent: "")
        XCTAssertTrue(host.reader.validateUserInterfaceItem(undoItem))
        let redoItem = NSMenuItem(title: "Redo", action: NSSelectorFromString("redo:"), keyEquivalent: "")
        XCTAssertFalse(host.reader.validateUserInterfaceItem(redoItem))
    }

    @MainActor
    func testFindSelectsMatchesInTheFormattedTextAndWraps() throws {
        let host = try makeHost(text: "One **two** three\n\ntwo again")
        let controller = FindController()
        controller.attach(editorBridge: host.document.sharedEditorBridge, readerBridge: host.document.sharedReaderBridge, mode: .preview)
        controller.searchText = "TWO"
        controller.findNext()
        XCTAssertTrue(controller.lastMatchFound)
        XCTAssertEqual(host.reader.selectedRange(), try host.readerRange(of: "two"), "matches the formatted text, not the source")
        controller.findNext()
        let second = (host.reader.string as NSString).range(of: "two again")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: second.location, length: 3))
        controller.findNext()
        XCTAssertEqual(host.reader.selectedRange(), try host.readerRange(of: "two"), "wraps around")
        controller.searchText = "**"
        controller.findNext()
        XCTAssertFalse(controller.lastMatchFound, "hidden syntax is not searchable in formatted mode")
    }

    func testAnEditFarFromTheViewportTopDoesNotMoveTheScrollPosition() throws {
        let text = (0..<200).map { "Line \($0) has some words in it." }.joined(separator: "\n")
        let host = try makeHost(text: text)
        let scrollView = try XCTUnwrap(host.reader.enclosingScrollView)
        host.document.sharedReaderBridge.scrollToRatio(0.5)
        host.pump(seconds: 0.05)
        let origin = scrollView.contentView.bounds.origin
        XCTAssertGreaterThan(origin.y, 100)

        let centerLine = try XCTUnwrap(host.document.sharedReaderBridge.currentSourceLineAtViewportCenter())
        let presentation = try XCTUnwrap(host.document.sharedReaderBridge.morphPresentation())
        let lineRange = try XCTUnwrap(presentation.offsetMap.readerRange(forSourceLine: centerLine))
        host.placeCaret(at: NSMaxRange(lineRange))
        host.type(" more")
        XCTAssertTrue(host.document.rawText.contains("Line \(centerLine) has some words in it. more"))
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, origin.y, accuracy: 0.5)
        host.pump(seconds: 0.2)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, origin.y, accuracy: 0.5)
    }

    func testCompositionCommitsToTheSourceExactlyOnce() throws {
        let host = try makeHost(text: "Hello world")
        host.placeCaret(at: 5)
        let anywhere = NSRange(location: NSNotFound, length: 0)
        host.reader.setMarkedText("ㅎ", selectedRange: NSRange(location: 0, length: 1), replacementRange: anywhere)
        XCTAssertTrue(host.reader.hasMarkedText())
        XCTAssertEqual(host.document.rawText, "Hello world")
        XCTAssertEqual(host.reader.string, "Helloㅎ world")
        host.reader.setMarkedText("하", selectedRange: NSRange(location: 0, length: 1), replacementRange: anywhere)
        XCTAssertEqual(host.reader.string, "Hello하 world")
        XCTAssertEqual(host.document.rawText, "Hello world")

        host.reader.insertText("한", replacementRange: anywhere)
        XCTAssertFalse(host.reader.hasMarkedText())
        XCTAssertEqual(host.document.rawText, "Hello한 world")
        XCTAssertEqual(host.reader.string, "Hello한 world")
        XCTAssertEqual(host.reader.selectedRange(), NSRange(location: 6, length: 0))
        XCTAssertEqual(host.coordinator.refusedEditCount, 0)

        host.document.undoManager.undo()
        host.pump(seconds: 0.1)
        XCTAssertEqual(host.document.rawText, "Hello world")
        XCTAssertFalse(host.document.undoManager.canUndo)
    }

    // MARK: - Reveal transition

    private func skipUnlessTransitionsRun() throws {
        try XCTSkipIf(
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            "Reduce Motion keeps the instant swap"
        )
    }

    func testTypingDuringARevealAnimationFinishesItFirst() throws {
        try skipUnlessTransitionsRun()
        let host = try makeHost(text: "Some **bold** text")
        let bold = try host.readerRange(of: "bold")
        host.placeCaret(at: bold.location + 2)
        let overlay = try XCTUnwrap(host.coordinator.revealTransition)
        XCTAssertTrue(overlay.isRunning)

        host.type("X")
        XCTAssertEqual(host.document.rawText, "Some **boXld** text")
        XCTAssertEqual(host.reader.string, "Some **boXld** text")
        XCTAssertFalse(overlay.isRunning, "a keystroke ends the animation")
        XCTAssertNil(overlay.superview)
        XCTAssertEqual(host.layoutManager?.hiddenCharacterRanges ?? [NSRange()], [])
        XCTAssertEqual(host.coordinator.lastRevealTransitionOutcome, "skipped: not a caret move")
    }

    // MARK: - Heading commands

    private func pointSize(_ font: NSFont?) -> CGFloat {
        font?.pointSize ?? 0
    }

    /// Movers in the paragraph below a changed heading, by their first letter.
    private func below(_ host: Host, letter: String) -> [RevealTransitionOverlay.ActiveEntry] {
        host.transitionEntries(for: letter).filter { $0.entry.isMover && !$0.entry.crossfades }
    }

    func testHeadingOneOnAParagraphCrossfadesTheWordsFadesThePrefixInAndSlidesTheParagraphBelow() throws {
        try skipUnlessTransitionsRun()
        let host = try makeHost(text: "Hello world\n\nBelow paragraph\n")
        host.placeCaret(at: 3)

        host.reader.applyHeading1()

        XCTAssertEqual(host.document.rawText, "# Hello world\n\nBelow paragraph\n")
        XCTAssertEqual(host.reader.string, "# Hello world\n\nBelow paragraph\n", "the prefix is revealed")
        XCTAssertEqual(host.reader.selectedRange(), try host.readerRange(of: "Hello world"))
        let overlay = try XCTUnwrap(host.coordinator.revealTransition)
        XCTAssertTrue(overlay.isRunning, host.coordinator.lastRevealTransitionOutcome)
        XCTAssertTrue(overlay.lastOutcome.contains("paragraphs"), overlay.lastOutcome)

        let hash = host.transitionEntries(for: "#")
        XCTAssertEqual(hash.count, 1)
        XCTAssertTrue(hash.allSatisfy { $0.entry.from == nil && $0.entry.to != nil }, "the hash fades in")
        let prefixSpace = host.transitionEntries(for: " ").filter { $0.entry.key == .source(1) }
        XCTAssertEqual(prefixSpace.count, 1)
        XCTAssertTrue(prefixSpace.allSatisfy { $0.entry.from == nil }, "the space after it fades in")
        let word = ["H", "e", "l", "o"].flatMap { host.transitionEntries(for: $0) }
            .filter { (2..<7).map(RevealGlyphKey.source).contains($0.entry.key) }
        XCTAssertEqual(word.count, 5)
        XCTAssertTrue(word.allSatisfy { $0.entry.crossfades })
        for glyph in word {
            XCTAssertLessThan(pointSize(glyph.entry.from?.font), pointSize(glyph.entry.to?.font), "body to heading size")
            XCTAssertNotNil(glyph.fromLayer)
        }
        let belowMovers = below(host, letter: "B")
        XCTAssertEqual(belowMovers.count, 1, "the paragraph below moves")
        let mover = try XCTUnwrap(belowMovers.first)
        XCTAssertNotEqual(mover.from.y, mover.to.y)
        XCTAssertEqual(mover.from.x, mover.to.x, accuracy: 0.5)

        host.pump(seconds: 0.06)
        XCTAssertTrue(overlay.isRunning, "still animating after 60 ms")
        let y = try XCTUnwrap(mover.layer.presentation()?.position.y)
        XCTAssertGreaterThan(y, min(mover.from.y, mover.to.y))
        XCTAssertLessThan(y, max(mover.from.y, mover.to.y))

        host.pump(seconds: 0.4)
        XCTAssertFalse(overlay.isRunning)
        XCTAssertNil(overlay.superview)
        XCTAssertEqual(overlay.layer?.sublayers?.count ?? 0, 0)
        XCTAssertEqual(host.layoutManager?.hiddenCharacterRanges ?? [NSRange()], [])
        XCTAssertEqual(host.reader.string, "# Hello world\n\nBelow paragraph\n")
        XCTAssertEqual(host.reader.selectedRange(), try host.readerRange(of: "Hello world"))
        XCTAssertEqual(host.coordinator.refusedEditCount, 0)
    }
}
