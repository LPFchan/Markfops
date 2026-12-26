import AppKit
import Observation
import SwiftUI
import XCTest
@testable import Markfops

@MainActor
final class UndoManagerTests: XCTestCase {
    func testHeadingNavigationUsesUTF16RangeForUnicodeText() {
        let heading = "## GPIO (XIAO ESP32-S3) 🔌"
        let text = "# Ninebot 🛴\n한국어 설명 🦊\r\n\(heading)\nBody"
        let expectedRange = (text as NSString).range(of: heading)
        let document = Document(rawText: text)
        let editor = makeEditor(for: document)

        editor.coordinator.scrollToLine(2)

        XCTAssertEqual(editor.textView.selectedRange().location, expectedRange.location)
        var highlightedRange = NSRange(location: NSNotFound, length: 0)
        XCTAssertNotNil(
            editor.textView.layoutManager?.temporaryAttribute(
                .backgroundColor,
                atCharacterIndex: expectedRange.location,
                effectiveRange: &highlightedRange
            )
        )
        XCTAssertEqual(highlightedRange, expectedRange)
        XCTAssertEqual(
            (text as NSString).substring(with: highlightedRange),
            heading
        )
    }

    func testTextViewUsesDocumentUndoManagerAndSupportsUndoRedo() {
        let document = Document(rawText: "Hello")
        let editor = makeEditor(for: document)
        replaceText(in: editor.textView, range: NSRange(location: 5, length: 0), with: "!")

        XCTAssertIdentical(editor.textView.undoManager, document.undoManager)
        XCTAssertTrue(document.undoManager.canUndo)
        document.undoManager.undo()
        XCTAssertEqual(editor.textView.string, "Hello")
        XCTAssertTrue(document.undoManager.canRedo)
        document.undoManager.redo()
        XCTAssertEqual(editor.textView.string, "Hello!")
    }

    func testUndoHistorySurvivesCoordinatorTeardownAndEditorRecreation() {
        let document = Document(rawText: "Hello")
        let original = makeEditor(for: document)
        replaceText(in: original.textView, range: NSRange(location: 5, length: 0), with: "!")
        original.coordinator.teardown()

        let recreated = makeEditor(for: document)
        XCTAssertTrue(document.undoManager.canUndo)
        document.undoManager.undo()
        XCTAssertEqual(document.rawText, "Hello")
        XCTAssertEqual(recreated.textView.string, "Hello")
        XCTAssertTrue(document.undoManager.canRedo)
        document.undoManager.redo()
        XCTAssertEqual(recreated.textView.string, "Hello!")
    }

    func testHostedDocumentSwitchRebuildsEditorAndPreservesEachHistory() {
        let first = Document(rawText: "First")
        let second = Document(rawText: "Second")
        let selection = HostedDocumentSelection(document: first)
        let hostingView = NSHostingView(rootView: HostedDocumentContent(selection: selection))
        hostingView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        settle(hostingView)
        guard let firstTextView = findTextView(in: hostingView) else {
            return XCTFail("The hosted editor did not create an NSTextView")
        }
        XCTAssertTrue(firstTextView.textStorage === first.textStorage)
        replaceText(in: firstTextView, range: NSRange(location: 5, length: 0), with: "!")

        selection.document = second
        settle(hostingView)
        guard let secondTextView = findTextView(in: hostingView) else {
            return XCTFail("The hosted editor did not recreate for the second document")
        }
        XCTAssertTrue(secondTextView.textStorage === second.textStorage)
        XCTAssertEqual(secondTextView.string, "Second")
        XCTAssertFalse(second.undoManager.canUndo)
        replaceText(in: secondTextView, range: NSRange(location: 6, length: 0), with: "!")

        selection.document = first
        settle(hostingView)
        guard let restoredFirstTextView = findTextView(in: hostingView) else {
            return XCTFail("The hosted editor did not recreate when switching back")
        }
        XCTAssertTrue(restoredFirstTextView.textStorage === first.textStorage)
        XCTAssertEqual(restoredFirstTextView.string, "First!")
        XCTAssertTrue(first.undoManager.canUndo)
        first.undoManager.undo()
        XCTAssertEqual(restoredFirstTextView.string, "First")
        XCTAssertEqual(second.rawText, "Second!")
        XCTAssertTrue(second.undoManager.canUndo)
    }

    func testTabStackKeepsEachDocumentEditorMountedAcrossSelectionChanges() {
        let first = Document(rawText: "First")
        let second = Document(rawText: "Second")
        let selection = HostedTabSelection(documents: [first, second], activeID: first.id)
        let hostingView = NSHostingView(rootView: HostedTabContent(selection: selection))
        hostingView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = FocusTestWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        settle(hostingView)
        let initialTextViews = findTextViews(in: hostingView)
        XCTAssertEqual(initialTextViews.count, 1)
        let firstTextView = initialTextViews.first { $0.textStorage === first.textStorage }
        XCTAssertNotNil(firstTextView)
        XCTAssertTrue(firstTextView?.acceptsFirstResponder == true)
        XCTAssertFalse(firstTextView?.enclosingScrollView?.isHidden == true)
        XCTAssertIdentical(window.firstResponder, firstTextView)

        selection.activeID = second.id
        settle(hostingView)
        let selectedTextViews = findTextViews(in: hostingView)
        let secondTextView = selectedTextViews.first { $0.textStorage === second.textStorage }
        XCTAssertNotNil(secondTextView)
        XCTAssertFalse(firstTextView?.acceptsFirstResponder == true)
        XCTAssertTrue(firstTextView?.enclosingScrollView?.isHidden == true)
        XCTAssertTrue(secondTextView?.acceptsFirstResponder == true)
        XCTAssertFalse(secondTextView?.enclosingScrollView?.isHidden == true)
        XCTAssertIdentical(window.firstResponder, secondTextView)

        selection.activeID = first.id
        settle(hostingView)

        let restoredTextViews = findTextViews(in: hostingView)
        XCTAssertTrue(restoredTextViews.contains { $0 === firstTextView })
        XCTAssertTrue(restoredTextViews.contains { $0 === secondTextView })
        XCTAssertIdentical(window.firstResponder, firstTextView)
        XCTAssertTrue(firstTextView?.acceptsFirstResponder == true)
        XCTAssertFalse(secondTextView?.acceptsFirstResponder == true)
    }

    func testEditorFocusRetriesWhenHostJoinsWindowAfterMount() {
        let document = Document(rawText: "Body")
        let hostingView = NSHostingView(rootView: HostedDocumentContent(
            selection: HostedDocumentSelection(document: document)
        ))
        hostingView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        settle(hostingView)
        guard let textView = findTextView(in: hostingView) else {
            return XCTFail("The detached host did not mount its editor")
        }
        XCTAssertNil(textView.window)

        let window = FocusTestWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        settle(hostingView)

        XCTAssertIdentical(window.firstResponder, textView)
    }

    func testModeSwitchDoesNotStealFocusFromAFieldEditor() {
        let document = Document(rawText: "Body")
        let hostingView = NSHostingView(rootView: HostedDocumentContent(
            selection: HostedDocumentSelection(document: document)
        ))
        hostingView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let textField = NSTextField(string: "Find")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        container.addSubview(hostingView)
        container.addSubview(textField)
        let window = FocusTestWindow(
            contentRect: container.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        settle(container)

        XCTAssertTrue(window.makeFirstResponder(textField))
        guard let fieldEditor = window.firstResponder as? NSTextView else {
            return XCTFail("The text field did not install its field editor")
        }
        XCTAssertFalse(fieldEditor is MarkdownNSTextView)

        document.mode = .preview
        settle(container)
        XCTAssertIdentical(window.firstResponder, fieldEditor)

        document.mode = .edit
        settle(container)

        XCTAssertIdentical(window.firstResponder, fieldEditor)
    }

    func testToolbarLayoutChangesKeepMountedDocumentEditorsAlive() {
        let first = Document(rawText: "First")
        let second = Document(rawText: "Second")
        let selection = HostedTabSelection(documents: [first, second], activeID: first.id)
        let hostingView = NSHostingView(rootView: HostedToolbarTabContent(selection: selection))
        hostingView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        settle(hostingView)
        guard let firstTextView = findTextViews(in: hostingView).first(where: {
            $0.textStorage === first.textStorage
        }) else {
            return XCTFail("The first editor was not mounted")
        }

        selection.activeID = second.id
        settle(hostingView)
        guard let secondTextView = findTextViews(in: hostingView).first(where: {
            $0.textStorage === second.textStorage
        }) else {
            return XCTFail("The second editor was not mounted")
        }

        selection.isCompact = true
        settle(hostingView)
        selection.isCompact = false
        settle(hostingView)

        let retainedTextViews = findTextViews(in: hostingView)
        XCTAssertTrue(retainedTextViews.contains { $0 === firstTextView })
        XCTAssertTrue(retainedTextViews.contains { $0 === secondTextView })
    }

    func testHostedDocumentSwitchRestoresScrollPositionForEachDocument() {
        let first = Document(rawText: longDocument(prefix: "First"))
        let second = Document(rawText: longDocument(prefix: "Second"))
        let selection = HostedDocumentSelection(document: first)
        let hostingView = NSHostingView(rootView: HostedDocumentContent(selection: selection))
        hostingView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        defer { window.orderOut(nil) }

        settle(hostingView)
        guard let firstTextView = findTextView(in: hostingView),
              let firstScrollView = firstTextView.enclosingScrollView else {
            return XCTFail("The first hosted editor did not create its scroll view")
        }
        firstTextView.layoutManager?.ensureLayout(for: firstTextView.textContainer!)
        settle(hostingView)

        let firstTargetY = (firstTextView.bounds.height - firstScrollView.contentView.bounds.height) * 0.55
        firstTextView.scroll(NSPoint(x: 0, y: firstTargetY))
        firstScrollView.reflectScrolledClipView(firstScrollView.contentView)
        NotificationCenter.default.post(
            name: NSScrollView.didLiveScrollNotification,
            object: firstScrollView
        )
        let savedRatio = first.scrollRatio
        XCTAssertGreaterThan(savedRatio, 0.4)

        selection.document = second
        settle(hostingView)
        selection.document = first
        settle(hostingView)

        guard let restoredTextView = findTextView(in: hostingView),
              let restoredScrollView = restoredTextView.enclosingScrollView else {
            return XCTFail("The restored editor did not create its scroll view")
        }
        let restoredRatio = waitForScrollRatio(
            savedRatio,
            in: restoredTextView,
            scrollView: restoredScrollView
        )
        let visibleRect = restoredScrollView.contentView.documentVisibleRect

        XCTAssertGreaterThan(visibleRect.minY, 0)
        XCTAssertEqual(restoredRatio, savedRatio, accuracy: 0.03)
    }

    func testWrappedEditorContentTracksHeadingAtViewportCenter() {
        let linesBeforeTarget = (0..<80).map { "Short line \($0)" }.joined(separator: "\n")
        let longWrappedLine = Array(repeating: "wrapped content", count: 2_000).joined(separator: " ")
        let text = "## First\n\(linesBeforeTarget)\n## Target\n\(longWrappedLine)"
        let document = Document(rawText: text)
        document.headings = MarkdownSourceMap.parse(text).headings
        guard let targetHeading = document.tocHeadings.last else {
            return XCTFail("The target heading was not parsed")
        }

        let selection = HostedDocumentSelection(document: document)
        let hostingView = NSHostingView(rootView: HostedDocumentContent(selection: selection))
        hostingView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        defer { window.orderOut(nil) }

        settle(hostingView)
        guard let textView = findTextView(in: hostingView),
              let scrollView = textView.enclosingScrollView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return XCTFail("The hosted editor did not create its scrollable text view")
        }
        layoutManager.ensureLayout(for: textContainer)
        settle(hostingView)

        let targetCharacterRange = (text as NSString).range(of: "## Target")
        let targetGlyphRange = layoutManager.glyphRange(
            forCharacterRange: targetCharacterRange,
            actualCharacterRange: nil
        )
        let targetRect = layoutManager.boundingRect(forGlyphRange: targetGlyphRange, in: textContainer)
        let targetY = targetRect.minY + textView.textContainerOrigin.y
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        NotificationCenter.default.post(
            name: NSScrollView.didLiveScrollNotification,
            object: scrollView
        )

        let ratioEstimatedLine = Int(
            (Double(max(document.lineCount - 1, 0)) * document.scrollRatio).rounded()
        )
        XCTAssertLessThan(ratioEstimatedLine, targetHeading.lineNumber)
        XCTAssertEqual(document.activeHeadingID, targetHeading.id)
    }

    func testEditorUserScrollReattachesOncePerGestureWithoutHeadingChange() {
        let text = "## One long section\n" + Array(repeating: "Body", count: 200).joined(separator: "\n")
        let document = Document(rawText: text)
        document.headings = MarkdownSourceMap.parse(text).headings
        document.syncActiveHeading(toSourceLine: 1)
        let originalHeadingID = document.activeHeadingID

        let editor = makeEditor(for: document)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        editor.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 3_000)
        scrollView.documentView = editor.textView
        editor.coordinator.attach(scrollView: scrollView)

        let liveScroll = Notification(name: NSScrollView.didLiveScrollNotification, object: scrollView)
        editor.coordinator.scrollViewDidLiveScroll(liveScroll)
        editor.coordinator.scrollViewDidLiveScroll(liveScroll)

        XCTAssertEqual(document.activeHeadingID, originalHeadingID)
        XCTAssertEqual(document.userContentScrollGeneration, 1)

        editor.coordinator.scrollViewDidEndLiveScroll(
            Notification(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        )
        editor.coordinator.scrollViewDidLiveScroll(liveScroll)

        XCTAssertEqual(document.userContentScrollGeneration, 2)
    }

    func testSidebarRestoreKeepsValidSourceDerivedHeadingWhenScrollRatioDisagrees() {
        let text = """
        # Document
        ## Earlier
        Body
        ## Remembered
        More body
        """
        let document = Document(rawText: text)
        document.headings = MarkdownSourceMap.parse(text).headings
        let rememberedHeading = document.tocHeadings.last!

        document.scrollRatio = 0
        document.syncActiveHeading(toSourceLine: rememberedHeading.lineNumber)
        document.reconcileActiveHeadingWithCurrentContent()

        XCTAssertEqual(document.activeHeadingID, rememberedHeading.id)
    }

    func testProgrammaticEditorScrollingDoesNotRegisterUserGesture() {
        let document = Document(rawText: longDocument(prefix: "Restore"))
        document.headings = MarkdownSourceMap.parse(document.rawText).headings
        let editor = makeEditor(for: document)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        editor.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 3_000)
        scrollView.documentView = editor.textView
        editor.coordinator.attach(scrollView: scrollView)

        editor.coordinator.scrollToRatio(0.5)

        XCTAssertEqual(document.userContentScrollGeneration, 0)
        XCTAssertEqual(editor.coordinator.currentScrollRatio() ?? -1, 0.5, accuracy: 0.01)
    }

    func testEditorCanCenterARequestedSourceLine() {
        let text = (0..<240).map { "Line \($0)" }.joined(separator: "\n")
        let document = Document(rawText: text)
        let editor = makeEditor(for: document)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        editor.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 5_000)
        editor.textView.textContainer?.containerSize = NSSize(
            width: 560,
            height: CGFloat.greatestFiniteMagnitude
        )
        scrollView.documentView = editor.textView
        editor.coordinator.attach(scrollView: scrollView)
        editor.textView.layoutManager?.ensureLayout(for: editor.textView.textContainer!)

        XCTAssertTrue(editor.coordinator.scrollToSourceLineCentered(150))
        XCTAssertEqual(editor.coordinator.currentSourceLineAtViewportCenter(), 150)
    }

    func testHiddenEditorScrollDoesNotOverwriteActiveSurfaceRatio() {
        let document = Document(rawText: longDocument(prefix: "Hidden"))
        document.scrollRatio = 0.73
        let editor = makeEditor(for: document)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        editor.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 3_000)
        scrollView.documentView = editor.textView
        editor.coordinator.attach(scrollView: scrollView)
        editor.coordinator.isActive = false

        editor.coordinator.scrollViewDidLiveScroll(
            Notification(name: NSScrollView.didLiveScrollNotification, object: scrollView)
        )

        XCTAssertEqual(document.scrollRatio, 0.73, accuracy: 0.001)
        XCTAssertEqual(document.userContentScrollGeneration, 0)
    }

    private struct EditorFixture {
        let textView: MarkdownNSTextView
        let coordinator: TextViewCoordinator
    }

    private func makeEditor(for document: Markfops.Document) -> EditorFixture {
        let textView = MarkdownNSTextView(textStorage: document.textStorage)
        let coordinator = TextViewCoordinator(document: document)
        textView.delegate = coordinator
        coordinator.textView = textView
        textView.allowsUndo = true
        if textView.string != document.rawText {
            textView.setPlainTextWithoutUndo(document.rawText)
        }
        return EditorFixture(textView: textView, coordinator: coordinator)
    }

    private func replaceText(in textView: MarkdownNSTextView, range: NSRange, with replacement: String) {
        XCTAssertTrue(textView.shouldChangeText(in: range, replacementString: replacement))
        textView.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
    }

    private func longDocument(prefix: String) -> String {
        (0..<300).map { "## \(prefix) section \($0)\nBody line \($0)" }
            .joined(separator: "\n")
    }

    private func settle(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        view.layoutSubtreeIfNeeded()
    }

    private func waitForScrollRatio(
        _ expectedRatio: Double,
        in textView: MarkdownNSTextView,
        scrollView: NSScrollView,
        timeout: TimeInterval = 2
    ) -> Double {
        let deadline = Date(timeIntervalSinceNow: timeout)
        var ratio = 0.0

        repeat {
            textView.layoutManager?.ensureLayout(for: textView.textContainer!)
            scrollView.layoutSubtreeIfNeeded()
            let visibleRect = scrollView.contentView.documentVisibleRect
            ratio = Double((visibleRect.minY + visibleRect.height / 2) / textView.bounds.height)
            if abs(ratio - expectedRatio) <= 0.03 { return ratio }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        } while Date() < deadline

        return ratio
    }

    private func findTextView(in view: NSView) -> MarkdownNSTextView? {
        if let textView = view as? MarkdownNSTextView { return textView }
        for subview in view.subviews {
            if let textView = findTextView(in: subview) { return textView }
        }
        return nil
    }

    private func findTextViews(in view: NSView) -> [MarkdownNSTextView] {
        var matches: [MarkdownNSTextView] = []
        if let textView = view as? MarkdownNSTextView {
            matches.append(textView)
        }
        for subview in view.subviews {
            matches.append(contentsOf: findTextViews(in: subview))
        }
        return matches
    }
}

@Observable
private final class HostedDocumentSelection {
    var document: Markfops.Document

    init(document: Markfops.Document) {
        self.document = document
    }
}

private struct HostedDocumentContent: View {
    @Bindable var selection: HostedDocumentSelection

    var body: some View {
        EditorContainerView(
            document: selection.document,
            configuration: .default,
            scrollToHeading: nil
        )
    }
}

@MainActor
@Observable
private final class HostedTabSelection {
    let documents: [Markfops.Document]
    let registry = DocumentSurfaceRegistry()
    var activeID: UUID
    var isCompact = false

    init(documents: [Markfops.Document], activeID: UUID) {
        self.documents = documents
        self.activeID = activeID
    }
}

private struct HostedTabContent: View {
    @Bindable var selection: HostedTabSelection

    var body: some View {
        DocumentSurfaceStack(
            documents: selection.documents,
            activeID: selection.activeID,
            registry: selection.registry,
            configuration: .default,
            scrollToHeading: nil
        )
    }
}

private struct HostedToolbarTabContent: View {
    @Bindable var selection: HostedTabSelection

    var body: some View {
        DocumentSurfaceStack(
            documents: selection.documents,
            activeID: selection.activeID,
            registry: selection.registry,
            configuration: .default,
            scrollToHeading: nil
        )
        .modifier(DetailToolbarDefaultTitleRemoval(isCompact: selection.isCompact))
    }
}

private final class FocusTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}
