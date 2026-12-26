import AppKit
import XCTest
@testable import Markfops

@MainActor
final class TextViewCoordinatorTests: XCTestCase {
    private func makeHarness(
        text: String,
        viewportSize: NSSize = NSSize(width: 420, height: 140)
    ) -> (document: Document, scrollView: NSScrollView, textView: MarkdownNSTextView, coordinator: TextViewCoordinator) {
        let document = Document(rawText: text)
        let scrollView = NSScrollView(frame: NSRect(origin: .zero, size: viewportSize))
        scrollView.hasVerticalScroller = true
        let textView = MarkdownNSTextView(textStorage: document.textStorage)
        textView.frame = NSRect(origin: .zero, size: viewportSize)
        textView.minSize = NSSize(width: 0, height: viewportSize.height)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: viewportSize.width,
            height: .greatestFiniteMagnitude
        )
        scrollView.documentView = textView

        let coordinator = TextViewCoordinator(document: document)
        coordinator.textView = textView
        coordinator.attach(scrollView: scrollView)
        textView.delegate = coordinator
        return (document, scrollView, textView, coordinator)
    }

    func testStaleBackgroundHeadingParseDoesNotOverwriteNewerTextRevision() {
        let harness = makeHarness(text: "# Initial")
        defer { harness.coordinator.teardown() }

        let staleParseStarted = expectation(description: "stale background parse started")
        let releaseStaleParse = DispatchSemaphore(value: 0)
        let staleParseFinished = expectation(description: "stale background parse finished")
        let freshParseApplied = expectation(description: "fresh headings applied")

        harness.coordinator.headingRefreshDelay = 0.01
        harness.coordinator.headingParser = { text in
            if text.contains("Stale") {
                staleParseStarted.fulfill()
                _ = releaseStaleParse.wait(timeout: .now() + 5)
                let headings = MarkdownSourceMap.parse(text).headings
                staleParseFinished.fulfill()
                return headings
            }
            return MarkdownSourceMap.parse(text).headings
        }

        // First edit starts a slow background parse for "# Stale Heading".
        harness.textView.string = "# Stale Heading\n\nBody"
        harness.coordinator.textDidChange(
            Notification(name: NSText.didChangeNotification, object: harness.textView)
        )
        wait(for: [staleParseStarted], timeout: 2.0)

        // Second edit advances textRevision while the stale parse is still running.
        harness.textView.string = "# Fresh Heading\n\n## Fresh Section"
        harness.coordinator.textDidChange(
            Notification(name: NSText.didChangeNotification, object: harness.textView)
        )

        // Wait for the fresh edit's headings to land on the document.
        let pollTimer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { timer in
            let matched = MainActor.assumeIsolated {
                harness.document.headings.map(\.title) == ["Fresh Heading", "Fresh Section"]
            }
            if matched {
                timer.invalidate()
                freshParseApplied.fulfill()
            }
        }
        wait(for: [freshParseApplied], timeout: 2.0)
        pollTimer.invalidate()

        // Now let the older in-flight background parse finish and drain the main queue.
        releaseStaleParse.signal()
        wait(for: [staleParseFinished], timeout: 2.0)
        let drainMain = expectation(description: "drain main queue after stale parse")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            drainMain.fulfill()
        }
        wait(for: [drainMain], timeout: 2.0)

        XCTAssertEqual(
            harness.document.headings.map(\.title),
            ["Fresh Heading", "Fresh Section"],
            "Stale background heading parse must not overwrite headings from a newer textRevision"
        )
    }

    func testScrollToSourceLineCenteredHandlesMultiScalarEmojiAndCombiningMarks() {
        // Each line has multi-UTF-16-unit clusters (ZWJ family emoji = 11 UTF-16 code units,
        // 1 grapheme; fox emoji = 2 UTF-16 units; combining acute = 2 UTF-16 units, 1 grapheme)
        // so UTF-16 offsets far exceed Swift's grapheme String.count.
        var lines: [String] = []
        for index in 0..<60 {
            lines.append("Line \(index) 👨‍👩‍👧‍👦 🦊 cafe\u{0301} naive\u{0308}")
        }
        let text = lines.joined(separator: "\n")
        XCTAssertGreaterThan((text as NSString).length, text.count)

        let harness = makeHarness(text: text, viewportSize: NSSize(width: 360, height: 120))
        defer { harness.coordinator.teardown() }

        let lastLineIndex = lines.count - 1
        XCTAssertTrue(harness.coordinator.scrollToSourceLineCentered(lastLineIndex))

        let visibleRect = harness.scrollView.contentView.documentVisibleRect
        XCTAssertGreaterThan(visibleRect.minY, 0)
        let centeredLine = harness.coordinator.currentSourceLineAtViewportCenter()
        XCTAssertNotNil(centeredLine)
        XCTAssertGreaterThanOrEqual(centeredLine ?? 0, lastLineIndex - 6)
    }

    func testScrollToLineSafelyHandlesShortenedTextMidFade() {
        let lines = (0..<20).map { "Line \($0): some markdown heading text" }
        let harness = makeHarness(text: lines.joined(separator: "\n"))
        defer { harness.coordinator.teardown() }

        harness.coordinator.lineHighlightHoldDuration = 0.01
        harness.coordinator.lineHighlightFadeDuration = 0.06

        // Start a highlight fade on line 18 (high UTF-16 offset).
        harness.coordinator.scrollToLine(18)

        // Immediately shorten the document so the original lineRange is completely out of bounds.
        harness.textView.string = "Short"
        harness.document.rawText = "Short"

        // Let every scheduled fade step run; none may throw NSRangeException or leave stale attrs.
        let fadeComplete = expectation(description: "fade steps completed safely")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            fadeComplete.fulfill()
        }
        wait(for: [fadeComplete], timeout: 2.0)

        XCTAssertEqual(harness.textView.string, "Short")
        let tempAttrs = harness.textView.layoutManager?.temporaryAttributes(
            atCharacterIndex: 0,
            effectiveRange: nil
        )
        XCTAssertNil(tempAttrs?[.backgroundColor])
    }

    func testScrollToLineCancelsPreviousHighlightWhenSuperseded() {
        let lines = [
            "# First Heading",
            "Body paragraph",
            "## Second Heading",
        ]
        let harness = makeHarness(text: lines.joined(separator: "\n"))
        defer { harness.coordinator.teardown() }

        harness.coordinator.lineHighlightHoldDuration = 0.2
        harness.coordinator.lineHighlightFadeDuration = 0.2

        harness.coordinator.scrollToLine(0)
        let firstLineRange = TextViewCoordinator.sourceRange(forLine: 0, in: harness.textView.string)!
        XCTAssertNotNil(
            harness.textView.layoutManager?.temporaryAttributes(
                atCharacterIndex: firstLineRange.location,
                effectiveRange: nil
            )[.backgroundColor]
        )

        // Jumping to line 2 must immediately clear the temporary highlight on line 0.
        harness.coordinator.scrollToLine(2)
        XCTAssertNil(
            harness.textView.layoutManager?.temporaryAttributes(
                atCharacterIndex: firstLineRange.location,
                effectiveRange: nil
            )[.backgroundColor]
        )
        let secondLineRange = TextViewCoordinator.sourceRange(forLine: 2, in: harness.textView.string)!
        XCTAssertNotNil(
            harness.textView.layoutManager?.temporaryAttributes(
                atCharacterIndex: secondLineRange.location,
                effectiveRange: nil
            )[.backgroundColor]
        )
    }
}
