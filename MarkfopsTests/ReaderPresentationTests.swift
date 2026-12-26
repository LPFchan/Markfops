import AppKit
import SwiftUI
import XCTest
@testable import Markfops

@MainActor
final class ReaderPresentationTests: XCTestCase {
    func testBlocksInsideAListItemKeepTheirOwnStyleAtTheItemIndent() throws {
        let text = "1. Run:\n\n   ```sh\n   mitmweb \\\n     -w out\n   ```\n\n   Reopen it later.\n"
        let presentation = ReaderPresentation.build(text: text, sourceMap: MarkdownSourceMap.parse(text))
        let output = presentation.attributedString
        let rendered = output.string as NSString
        func style(at fragment: String) -> NSParagraphStyle? {
            output.attribute(.paragraphStyle, at: rendered.range(of: fragment).location, effectiveRange: nil) as? NSParagraphStyle
        }

        XCTAssertTrue(output.string.contains("mitmweb \\\n  -w out\n"), "code lines lose only the item's indentation")
        XCTAssertFalse(output.string.contains("```"))
        XCTAssertFalse(output.string.contains("   "))
        XCTAssertNotNil(output.attribute(.readerCodeBlock, at: rendered.range(of: "mitmweb").location, effectiveRange: nil))

        let item = try XCTUnwrap(style(at: "Run:"))
        let code = try XCTUnwrap(style(at: "mitmweb"))
        let continuation = try XCTUnwrap(style(at: "Reopen"))
        XCTAssertEqual(code.headIndent, item.headIndent + ReaderTheme.default.bodyFontSize * 1.25, accuracy: 0.5)
        XCTAssertEqual(continuation.firstLineHeadIndent, item.headIndent, "a later paragraph hangs with the item text")
        XCTAssertEqual(continuation.headIndent, item.headIndent)
    }

    func testRawBlocksInsideAQuoteHideTheQuoteMarkers() {
        for text in [
            "> <div>\n> body\n> </div>\n",
            "> | a | b |\n> | - | - |\n> | 1 | 2 |\n",
            "> > <div>\n> > body\n> > </div>\n",
            "> > ```\n>  > code\n> > ```\n",
            "- > ```\n  > code\n  > ```\n",
            "> > <div>\n>   > body\n> > </div>\n",
        ] {
            let output = ReaderPresentation.build(text: text, sourceMap: MarkdownSourceMap.parse(text)).attributedString.string
            let leaked = output.split(separator: "\n").filter { $0.hasPrefix(">") }
            XCTAssertEqual(leaked, [], "quote markers leak into \(output.debugDescription)")
        }
    }

    func testQuotedCodeKeepsALiteralMarkerAfterTheQuotePrefix() {
        for text in ["> > ```\n>> >literal\n> > ```\n", "> > <div>\n>> >literal\n> > </div>\n"] {
            let output = ReaderPresentation.build(text: text, sourceMap: MarkdownSourceMap.parse(text)).attributedString.string
            XCTAssertTrue(output.contains(">literal"), "the content's own `>` is kept in \(output.debugDescription)")
        }
    }

    func testPresentationHidesSyntaxAndStylesSupportedConstructs() throws {
        let text = """
        # Heading

        A *word* **bold** `code` [link](https://example.com) ![alt](image.png).
        - item
        1. ordered
        - [ ] todo
        > quote
        ```swift
        let value = 1
        ```
        ---
        """
        let presentation = ReaderPresentation.build(
            text: text,
            sourceMap: MarkdownSourceMap.parse(text)
        )
        let rendered = presentation.attributedString.string

        XCTAssertTrue(rendered.contains("Heading"))
        XCTAssertTrue(rendered.contains("•\titem"))
        XCTAssertTrue(rendered.contains("1.\tordered"))
        XCTAssertTrue(rendered.contains("☐\ttodo"))
        XCTAssertTrue(rendered.contains("quote"))
        XCTAssertTrue(rendered.contains("let value = 1"))
        XCTAssertTrue(rendered.contains("\u{200B}"))
        XCTAssertFalse(rendered.contains("#"))
        XCTAssertFalse(rendered.contains("*"))
        XCTAssertFalse(rendered.contains("`"))
        XCTAssertFalse(rendered.contains("["))
        XCTAssertFalse(rendered.contains("]"))
        XCTAssertFalse(rendered.contains("("))
        XCTAssertFalse(rendered.contains(")"))

        let headingRange = try XCTUnwrap(rendered.range(of: "Heading"))
        let headingNSRange = NSRange(headingRange, in: rendered)
        let headingFont = try XCTUnwrap(
            presentation.attributedString.attribute(.font, at: headingNSRange.location, effectiveRange: nil)
                as? NSFont
        )
        XCTAssertEqual(headingFont.pointSize, 32, accuracy: 0.1)

        let bodyRange = try XCTUnwrap(rendered.range(of: "word"))
        let bodyFont = try XCTUnwrap(
            presentation.attributedString.attribute(.font, at: NSRange(bodyRange, in: rendered).location, effectiveRange: nil)
                as? NSFont
        )
        XCTAssertTrue(bodyFont.fontDescriptor.symbolicTraits.contains(.italic))

        let strongRange = try XCTUnwrap(rendered.range(of: "bold"))
        let strongFont = try XCTUnwrap(
            presentation.attributedString.attribute(.font, at: NSRange(strongRange, in: rendered).location, effectiveRange: nil)
                as? NSFont
        )
        XCTAssertGreaterThan(NSFontManager.shared.weight(of: strongFont), 5)

        let codeRange = try XCTUnwrap(rendered.range(of: "code"))
        let codeLocation = NSRange(codeRange, in: rendered).location
        let codeFont = try XCTUnwrap(
            presentation.attributedString.attribute(.font, at: codeLocation, effectiveRange: nil)
                as? NSFont
        )
        XCTAssertTrue(codeFont.fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertNotNil(
            presentation.attributedString.attribute(
                .readerCodeSpan,
                at: codeLocation,
                effectiveRange: nil
            )
        )
        XCTAssertNil(
            presentation.attributedString.attribute(
                .backgroundColor,
                at: codeLocation,
                effectiveRange: nil
            )
        )

        let linkRange = try XCTUnwrap(rendered.range(of: "link"))
        XCTAssertNotNil(
            presentation.attributedString.attribute(
                .link,
                at: NSRange(linkRange, in: rendered).location,
                effectiveRange: nil
            )
        )
    }

    func testFrontMatterRendersRowsWithMonospacedKeys() throws {
        let text = """
        ---
        title: Reader check
        summary: |
          first line
          second line
        ---
        # Heading
        """
        let presentation = ReaderPresentation.build(
            text: text,
            sourceMap: MarkdownSourceMap.parse(text)
        )
        let rendered = presentation.attributedString.string

        XCTAssertTrue(rendered.contains("title\tReader check"))
        XCTAssertTrue(rendered.contains("summary\t|\n\t  first line\n\t  second line"))
        XCTAssertFalse(rendered.contains("---"))

        let titleLocation = NSRange(rendered.range(of: "title")!, in: rendered).location
        let titleFont = try XCTUnwrap(
            presentation.attributedString.attribute(
                .font,
                at: titleLocation,
                effectiveRange: nil
            ) as? NSFont
        )
        XCTAssertTrue(titleFont.fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertEqual(
            presentation.attributedString.attribute(
                .readerFrontMatter,
                at: titleLocation,
                effectiveRange: nil
            ) as? Bool,
            true
        )
    }

    func testLocalImagesBecomeAttachmentsAndMissingImagesStayAltText() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarkfopsReaderImages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let image = NSImage(size: NSSize(width: 40, height: 20))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: image.size)).fill()
        image.unlockFocus()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        let imageData = try XCTUnwrap(
            bitmap.representation(using: .png, properties: [:])
        )
        try imageData.write(to: directory.appendingPathComponent("local.png"))

        let localText = "![local alt](local.png)"
        let localPresentation = ReaderPresentation.build(
            text: localText,
            sourceMap: MarkdownSourceMap.parse(localText),
            baseURL: directory
        )
        XCTAssertTrue(localPresentation.attributedString.string.hasPrefix("\u{FFFC}"))
        XCTAssertTrue(
            localPresentation.attributedString.attribute(
                .attachment,
                at: 0,
                effectiveRange: nil
            ) is NSTextAttachment
        )
        XCTAssertTrue(localPresentation.attributedString.string.contains("local alt"))

        let missingText = "![missing alt](missing.png)"
        let missingPresentation = ReaderPresentation.build(
            text: missingText,
            sourceMap: MarkdownSourceMap.parse(missingText),
            baseURL: directory
        )
        XCTAssertFalse(missingPresentation.attributedString.string.contains("\u{FFFC}"))
        XCTAssertTrue(missingPresentation.attributedString.string.contains("missing alt"))
    }

    func testKoreanAndEmojiKeepFontsAfterAttributeFixing() {
        let text = "# 안녕 🦊\n한국어 설명과 emoji 🚀"
        let presentation = ReaderPresentation.build(
            text: text,
            sourceMap: MarkdownSourceMap.parse(text)
        )
        let fixed = presentation.attributedString.mutableCopy() as! NSMutableAttributedString
        fixed.fixAttributes(in: NSRange(location: 0, length: fixed.length))

        var fontCount = 0
        fixed.enumerateAttribute(.font, in: NSRange(location: 0, length: fixed.length)) { value, _, _ in
            XCTAssertNotNil(value as? NSFont)
            fontCount += 1
        }
        XCTAssertGreaterThan(fontCount, 0)
        XCTAssertTrue(fixed.string.contains("안녕 🦊"))
        XCTAssertTrue(fixed.string.contains("한국어 설명과 emoji 🚀"))
    }

    func testOffsetMapRoundTripsContentAndMapsHiddenSyntaxForward() throws {
        let text = "# Heading\nA *word* and `code`\n"
        let sourceMap = MarkdownSourceMap.parse(text)
        let presentation = ReaderPresentation.build(text: text, sourceMap: sourceMap)
        let rendered = presentation.attributedString.string as NSString

        for run in sourceMap.runs(in: NSRange(location: 0, length: (text as NSString).length))
        where run.role == .content && run.kind != .softBreak && run.kind != .lineBreak {
            for sourceOffset in run.range.location..<NSMaxRange(run.range) {
                let readerOffset = presentation.offsetMap.readerOffset(forSourceOffset: sourceOffset)
                XCTAssertLessThan(readerOffset, rendered.length)
                XCTAssertEqual(
                    rendered.character(at: readerOffset),
                    (text as NSString).character(at: sourceOffset)
                )
            }
        }

        let headingSyntax = try XCTUnwrap((text as NSString).range(of: "# ").location as Int?)
        let headingText = (text as NSString).range(of: "Heading")
        XCTAssertEqual(
            presentation.offsetMap.readerOffset(forSourceOffset: headingSyntax),
            presentation.offsetMap.readerOffset(forSourceOffset: headingText.location)
        )

        let headingReaderRange = try XCTUnwrap(presentation.offsetMap.readerRange(forSourceLine: 0))
        XCTAssertEqual(rendered.substring(with: headingReaderRange), "Heading")
    }

    func testReaderViewScrollsToAndReportsALateSourceLine() throws {
        let lines = (0..<180).map { index in
            index == 160 ? "## Target" : "Line \(index)"
        }
        let text = lines.joined(separator: "\n")
        let document = Document(rawText: text)
        document.headings = MarkdownSourceMap.parse(text).headings
        let bridge = ReaderBridge()
        let hostingView = NSHostingView(rootView: ReaderView(
            document: document,
            theme: .default,
            themeKey: "light",
            readerBridge: bridge,
            isActive: true
        ))
        hostingView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        settleReader(hostingView)

        XCTAssertTrue(bridge.scrollToSourceLineCentered(160))
        settleReader(hostingView)
        XCTAssertEqual(bridge.currentSourceLineAtViewportCenter(), 160)
    }

    private func settleReader(_ view: NSView) {
        for _ in 0..<8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            view.layoutSubtreeIfNeeded()
        }
    }

    private let em = ReaderTheme.default.bodyFontSize

    private func build(_ text: String, reveal: [NSRange] = []) -> ReaderPresentation {
        ReaderPresentation.build(
            text: text,
            sourceMap: MarkdownSourceMap.parse(text),
            revealedSourceRanges: reveal
        )
    }

    /// The paragraph style at the first character of `fragment` in the reader.
    private func style(of fragment: String, in presentation: ReaderPresentation) throws -> NSParagraphStyle {
        let rendered = presentation.attributedString.string as NSString
        let range = rendered.range(of: fragment)
        XCTAssertNotEqual(range.location, NSNotFound, "missing \(fragment)")
        return try XCTUnwrap(
            presentation.attributedString.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                as? NSParagraphStyle
        )
    }

    func testConsecutiveHeadingsStaySeparateSoEachDrawsItsRule() {
        let text = "## A\n## B\nx"
        let output = ReaderPresentation.build(text: text, sourceMap: MarkdownSourceMap.parse(text)).attributedString
        var headings: [NSRange] = []
        output.enumerateAttribute(.readerHeadingLevel, in: NSRange(location: 0, length: output.length)) { level, range, _ in
            if level != nil { headings.append(range) }
        }
        XCTAssertEqual(headings, [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)])
    }

    func testRevealedQuoteShowsItsMarkersInTheQuoteStyle() throws {
        let text = "> one\n> two\n"
        let revealed = build(text, reveal: [NSRange(location: 0, length: 11)])
        XCTAssertEqual(revealed.attributedString.string, "> one\n> two\n")
        let marker = revealed.attributedString
        XCTAssertEqual(marker.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, ReaderTheme.default.secondaryColor)
        XCTAssertEqual(marker.attribute(.readerBlockQuote, at: 0, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(try style(of: "> one", in: revealed).headIndent, em, accuracy: 0.01)
        XCTAssertEqual(revealed.offsetMap.sourceInsertionOffset(forReaderOffset: 0), 0, "the caret before a shown marker stays before it")
        XCTAssertEqual(revealed.offsetMap.sourceInsertionOffset(forReaderOffset: 2), 2)
        XCTAssertEqual(build(text).offsetMap.sourceInsertionOffset(forReaderOffset: 0), 2, "hidden markers are skipped")
    }
}
