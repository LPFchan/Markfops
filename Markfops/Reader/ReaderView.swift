import AppKit
import Observation
import os
import SwiftUI

@MainActor
final class ReaderBridge {
    weak var coordinator: ReaderView.Coordinator? {
        didSet {
            guard let coordinator else { return }
            if let request = bufferedViewportRestore {
                coordinator.setPendingViewportRestore(
                    sourceLine: request.sourceLine,
                    ratio: request.ratio,
                    applyImmediately: request.applyImmediately
                )
                bufferedViewportRestore = nil
            }
            if let heading = bufferedHeading {
                coordinator.pendingHeading = heading
                coordinator.scrollToHeading(heading)
                bufferedHeading = nil
            }
            if let cursor = bufferedSourceCursor {
                coordinator.receiveSourceCursor(cursor)
                bufferedSourceCursor = nil
            }
        }
    }

    private var bufferedViewportRestore: (
        sourceLine: Int?, ratio: Double, applyImmediately: Bool
    )?
    private var bufferedHeading: HeadingNode?
    private var bufferedSourceCursor: Int?

    func currentSourceLineAtViewportCenter() -> Int? {
        coordinator?.currentSourceLineAtViewportCenter()
    }

    func selectedText() -> String? {
        coordinator?.selectedText()
    }

    func find(_ query: String, forward: Bool) -> Bool {
        coordinator?.find(query, forward: forward) ?? false
    }

    func currentScrollRatio() -> Double? {
        coordinator?.currentScrollRatio()
    }

    @discardableResult
    func scrollToSourceLineCentered(_ sourceLine: Int) -> Bool {
        coordinator?.scrollToSourceLineCentered(sourceLine) ?? false
    }

    func scrollToRatio(_ ratio: Double) {
        coordinator?.scrollToRatio(ratio)
    }

    func scrollToHeading(_ heading: HeadingNode) {
        bufferedHeading = heading
        coordinator?.pendingHeading = heading
        coordinator?.scrollToHeading(heading)
    }

    func setPendingViewportRestore(
        sourceLine: Int?,
        ratio: Double,
        applyImmediately: Bool = true
    ) {
        guard let coordinator else {
            bufferedViewportRestore = (sourceLine, ratio, applyImmediately)
            return
        }
        bufferedViewportRestore = nil
        coordinator.setPendingViewportRestore(
            sourceLine: sourceLine,
            ratio: ratio,
            applyImmediately: applyImmediately
        )
    }

    /// The reader's text cursor as a source offset; a range selection collapses
    /// to its start.
    func currentSourceCursor() -> Int? {
        coordinator?.currentSourceCursor()
    }

    /// Hands the reader a source cursor to place (with its syntax reveal):
    /// now when the reader is already current, otherwise at its next build,
    /// whether that build comes from SwiftUI or from a morph.
    func setPendingSourceCursor(_ sourceCursor: Int) {
        guard let coordinator else {
            bufferedSourceCursor = sourceCursor
            return
        }
        bufferedSourceCursor = nil
        coordinator.receiveSourceCursor(sourceCursor)
    }

    func prepareForMorph(themeKey: String, sourceCursor: Int? = nil) {
        coordinator?.prepareForMorph(themeKey: themeKey, sourceCursor: sourceCursor)
    }

    func morphTextView() -> ReaderNSTextView? {
        coordinator?.textView
    }

    func morphScrollView() -> NSScrollView? {
        coordinator?.scrollView
    }

    func morphPresentation() -> ReaderPresentation? {
        coordinator?.presentation
    }
}

final class ReaderNSTextView: NSTextView {
    var onWindowAttachment: (() -> Void)?
    var readerTheme = ReaderTheme.default {
        didSet {
            updateReaderLayoutMetrics()
        }
    }

    /// Composition (Korean and other input methods) is the one case where text
    /// lives in the reader storage before the source has it. The coordinator
    /// decides whether it may start, and receives the final string on commit.
    var onCompositionStart: ((NSRange) -> Bool)?
    var onCompositionCommit: ((String, NSRange) -> Void)?
    var onCompositionEnd: (() -> Void)?
    /// Enter is decided by the coordinator: a newline, the next list item,
    /// or the next quote line (`ReaderNewline`).
    var onInsertNewline: (() -> Void)?
    /// Tab and Shift-Tab move list items one level; the coordinator returns
    /// false outside a list, where the keys keep their usual meaning.
    var onChangeListDepth: ((MarkdownListDepth.Direction) -> Bool)?
    /// Command-B and Command-I wrap the selection's source range in Markdown
    /// delimiters; the coordinator routes the edit like any other.
    var onWrapSelection: ((_ prefix: String, _ suffix: String) -> Void)?
    /// The heading commands rewrite the selection's lines; the coordinator
    /// routes the edit and animates the heading into its new size.
    var onApplyHeading: ((_ level: Int) -> Void)?
    private(set) var isUpdatingMarkedText = false
    private var isCommittingComposition = false

    /// `allowsUndo` stays off (the reader never registers its own undo), which
    /// makes NSTextView report no undo manager. Undo in formatted mode must
    /// reach the document's history, the one the routed source edits write to.
    override var undoManager: UndoManager? {
        delegate?.undoManager?(for: self) ?? super.undoManager
    }

    /// Command-Z travels the responder chain to the window, whose undo
    /// manager is not the document's. The reader answers the actions itself
    /// with the manager above, the way a text view that allows undo would.
    @objc func undo(_ sender: Any?) {
        undoManager?.undo()
    }

    @objc func redo(_ sender: Any?) {
        undoManager?.redo()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            return undoManager?.canUndo ?? false
        case #selector(redo(_:)):
            return undoManager?.canRedo ?? false
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    var isDocumentActive = true {
        didSet {
            guard !isDocumentActive,
                  let window,
                  let responderView = window.firstResponder as? NSView,
                  responderView === self || responderView.isDescendant(of: self) else { return }
            window.makeFirstResponder(nil)
        }
    }

    override var acceptsFirstResponder: Bool {
        isDocumentActive && super.acceptsFirstResponder
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            onWindowAttachment?()
        }
    }

    /// On the empty line after a final newline below a heading, the caret and
    /// any composition take the paragraph that typing there starts, not the
    /// heading's newline before them.
    override var typingAttributes: [NSAttributedString.Key: Any] {
        get {
            if let compositionAttributes { return compositionAttributes }
            if let attributes = (layoutManager as? ReaderLayoutManager)?.emptyLastLineAttributes,
               selectedRange().length == 0,
               selectedRange().location == textStorage?.length {
                return attributes
            }
            return super.typingAttributes
        }
        set { super.typingAttributes = newValue }
    }

    /// The style of the composition in progress. AppKit starts a composition
    /// where the last one ended with the style it saved before that one, but
    /// the commit in between can turn the line into another kind of block.
    var compositionAttributes: [NSAttributedString.Key: Any]?

    /// The caret's height as a multiple of its font's natural line height.
    /// Reader lines are much taller than their text, and a caret spanning the
    /// whole line towers over it.
    static let caretHeightMultiple: CGFloat = 1.2

    /// The system caret view (macOS 14 and later) always spans the whole line,
    /// so it is hidden and `drawInsertionPoint` draws the caret instead.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if let indicator = subview as? NSTextInsertionIndicator {
            indicator.displayMode = .hidden
        }
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        let font = (typingAttributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: readerTheme.bodyFontSize)
        let natural = layoutManager?.defaultLineHeight(for: font) ?? font.pointSize
        let height = min(rect.height, natural * Self.caretHeightMultiple)
        var caret = rect
        caret.origin.y = rect.midY - height / 2
        caret.size.height = height
        caret.size.width = Self.caretWidth
        // The system caret's look: accent colored and two points wide.
        super.drawInsertionPoint(in: caret, color: .controlAccentColor, turnedOn: flag)
    }

    private static let caretWidth: CGFloat = 2

    /// The caret is drawn wider than the rect AppKit invalidates for it, so
    /// its redraws cover the extra width, or blinking leaves a sliver behind.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        var rect = rect
        rect.size.width += Self.caretWidth
        super.setNeedsDisplay(rect, avoidAdditionalLayout: flag)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged {
            updateReaderLayoutMetrics()
        }
    }

    override func setMarkedText(
        _ string: Any,
        selectedRange: NSRange,
        replacementRange: NSRange
    ) {
        // NSTextView's unmarkText clears its state through this method too;
        // during a commit that is bookkeeping, not a composition ending.
        guard !isCommittingComposition else {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            return
        }
        if !hasMarkedText(), let onCompositionStart {
            let target = replacementRange.location == NSNotFound
                ? self.selectedRange()
                : replacementRange
            guard onCompositionStart(target) else { return }
        }
        isUpdatingMarkedText = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        isUpdatingMarkedText = false
        if !hasMarkedText() {
            compositionAttributes = nil
            onCompositionEnd?()
        }
    }

    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText(), let onInsertNewline else {
            super.insertNewline(sender)
            return
        }
        onInsertNewline()
    }

    override func insertTab(_ sender: Any?) {
        if !hasMarkedText(), onChangeListDepth?(.deeper) == true { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if !hasMarkedText(), onChangeListDepth?(.shallower) == true { return }
        super.insertBacktab(sender)
    }

    /// Mirrors the editor's shortcuts so the same keys format in both modes.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command),
              !event.modifierFlags.contains(.shift),
              !event.modifierFlags.contains(.option) else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "b": wrapSelection(prefix: "**", suffix: "**"); return true
        case "i": wrapSelection(prefix: "*", suffix: "*"); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    func wrapSelection(prefix: String, suffix: String) {
        guard !hasMarkedText() else { return }
        onWrapSelection?(prefix, suffix)
    }

    /// Level 0 turns the selected lines back into paragraphs.
    func applyHeading(level: Int) {
        guard !hasMarkedText() else { return }
        onApplyHeading?(level)
    }

    /// An input method commits its composition through `insertText`. The
    /// committed string never enters the reader storage directly; it is routed
    /// to the source once and the reader is rebuilt from there.
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        // NSTextView's unmarkText re-inserts the marked text through this
        // method; while a commit is in flight that re-insert is dropped.
        guard !isCommittingComposition else { return }
        guard hasMarkedText(), let onCompositionCommit else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let committed = (insertString as? NSAttributedString)?.string
            ?? (insertString as? String)
            ?? ""
        let composedRange = markedRange()
        clearMarkedText()
        onCompositionCommit(committed, composedRange)
    }

    /// AppKit unmarks without inserting when focus moves away mid-composition.
    /// The editor keeps the composed syllable as regular text in that case, so
    /// the reader commits it to the source the same way.
    override func unmarkText() {
        guard hasMarkedText(), !isUpdatingMarkedText, let onCompositionCommit else {
            super.unmarkText()
            return
        }
        let composedRange = markedRange()
        let composed = (string as NSString).substring(with: composedRange)
        clearMarkedText()
        onCompositionCommit(composed, composedRange)
    }

    /// Takes the composition in progress out of the view without committing
    /// it, so a rebuild can put it back: its text and the selection inside it.
    func takeComposition() -> (string: String, selection: NSRange)? {
        guard hasMarkedText() else { return nil }
        let marked = markedRange()
        let selected = selectedRange()
        let composition = (
            (string as NSString).substring(with: marked),
            NSRange(location: max(0, selected.location - marked.location), length: selected.length)
        )
        clearMarkedText()
        return composition
    }

    private func clearMarkedText() {
        isCommittingComposition = true
        isUpdatingMarkedText = true
        super.unmarkText()
        isUpdatingMarkedText = false
        isCommittingComposition = false
        compositionAttributes = nil
    }

    /// Centers a column of at most maxContentWidth by widening the side insets.
    /// Only writes when the value changed: every write invalidates TextKit layout.
    func updateReaderLayoutMetrics() {
        let availableWidth = max(0, frame.width)
        let sideInset = max(
            max(readerTheme.contentInsets.left, readerTheme.contentInsets.right),
            (availableWidth - readerTheme.maxContentWidth) / 2
        )
        let inset = NSSize(width: sideInset, height: readerTheme.contentInsets.top)
        if textContainerInset != inset {
            textContainerInset = inset
        }
    }
}

struct ReaderView: NSViewRepresentable {
    let document: Document
    let theme: ReaderTheme
    let themeKey: String
    let readerBridge: ReaderBridge
    var isActive = true
    var isVisible: Bool? = nil

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.isHidden = !(isVisible ?? isActive)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textStorage = NSTextStorage()
        let layoutManager = ReaderLayoutManager()
        layoutManager.theme = theme
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        // Set once, before the container is attached: changing it on a live
        // text view inside a scroll view shifts the document frame origin.
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)

        let textView = ReaderNSTextView(frame: .zero, textContainer: textContainer)
        textView.readerTheme = theme
        textView.delegate = context.coordinator
        // Editable so it takes keyboard input; every change is refused by the
        // delegate and routed to the Markdown source instead.
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = true
        textView.allowsUndo = false
        textView.usesFindBar = false
        textView.isIncrementalSearchingEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = theme.backgroundColor
        scrollView.drawsBackground = true
        scrollView.backgroundColor = theme.backgroundColor
        textView.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: scrollView.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.updateReaderLayoutMetrics()
        textView.isDocumentActive = isActive

        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        context.coordinator.document = document
        context.coordinator.isActive = isActive
        context.coordinator.theme = theme
        textView.onWindowAttachment = { [weak coordinator = context.coordinator] in
            coordinator?.scheduleFocusIfAppropriate()
        }
        textView.onCompositionStart = { [weak coordinator = context.coordinator] readerRange in
            coordinator?.compositionWillStart(readerRange: readerRange) ?? false
        }
        textView.onCompositionCommit = { [weak coordinator = context.coordinator] string, readerRange in
            coordinator?.commitComposition(string, readerRange: readerRange)
        }
        textView.onCompositionEnd = { [weak coordinator = context.coordinator] in
            coordinator?.compositionDidEnd()
        }
        textView.onInsertNewline = { [weak coordinator = context.coordinator] in
            coordinator?.insertNewline()
        }
        textView.onChangeListDepth = { [weak coordinator = context.coordinator] direction in
            coordinator?.changeListDepth(direction) ?? false
        }
        textView.onWrapSelection = { [weak coordinator = context.coordinator] prefix, suffix in
            coordinator?.wrapSelection(prefix: prefix, suffix: suffix)
        }
        textView.onApplyHeading = { [weak coordinator = context.coordinator] level in
            coordinator?.applyHeading(level: level)
        }
        readerBridge.coordinator = context.coordinator
        scrollView.documentView = textView

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.scrollViewDidLiveScroll(_:)),
            name: NSScrollView.didLiveScrollNotification,
            object: scrollView
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.scrollViewDidEndLiveScroll(_:)),
            name: NSScrollView.didEndLiveScrollNotification,
            object: scrollView
        )
        context.coordinator.observeSourceChanges()

        if isActive {
            context.coordinator.rebuildIfNeeded(themeKey: themeKey)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ReaderNSTextView else { return }
        let becameActive = isActive && !context.coordinator.isActive
        let zoomAnchor = isActive && !becameActive && textView.readerTheme.bodyFontSize != theme.bodyFontSize
            ? textView.viewportAnchor()
            : nil

        scrollView.isHidden = !(isVisible ?? isActive)
        context.coordinator.document = document
        context.coordinator.isActive = isActive
        context.coordinator.theme = theme
        textView.isDocumentActive = isActive
        textView.readerTheme = theme
        (textView.layoutManager as? ReaderLayoutManager)?.theme = theme
        textView.backgroundColor = theme.backgroundColor
        scrollView.drawsBackground = true
        scrollView.backgroundColor = theme.backgroundColor
        textView.updateReaderLayoutMetrics()

        if isActive {
            context.coordinator.rebuildIfNeeded(themeKey: themeKey)
            if let zoomAnchor {
                textView.restoreViewport(to: zoomAnchor)
            }
            if becameActive {
                context.coordinator.scheduleFocusIfAppropriate()
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(document: document, theme: theme)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.teardown()
        if let textView = scrollView.documentView as? ReaderNSTextView {
            textView.onWindowAttachment = nil
            textView.onCompositionStart = nil
            textView.onCompositionCommit = nil
            textView.onCompositionEnd = nil
            textView.onInsertNewline = nil
            textView.onChangeListDepth = nil
            textView.onWrapSelection = nil
            textView.onApplyHeading = nil
            if textView.delegate === coordinator {
                textView.delegate = nil
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private static let log = Logger(subsystem: "plus.lost.Markfops", category: "formatted-editing")

        weak var textView: ReaderNSTextView?
        weak var scrollView: NSScrollView?
        var document: Document
        var theme: ReaderTheme
        var isActive = false
        var presentation: ReaderPresentation?
        private(set) var sourceMap: MarkdownSourceMap?
        var lastDocumentID: UUID?
        var lastTextRevision: UInt64?
        /// The source of the build on screen.
        private var lastSourceText = ""
        var lastThemeKey: String?
        /// Source ranges whose syntax the current build shows in place.
        private(set) var revealedSourceRanges: [NSRange] = []
        var lastRevealedSourceRanges: [NSRange] = []
        var pendingViewportSourceLine: Int?
        var pendingScrollRatio: Double?
        var pendingHeading: HeadingNode?
        /// A viewport restore landed since the last first build of a document.
        private var didRestoreViewport = false
        /// Source cursor arriving from a mode switch, placed (with its reveal)
        /// by the next build so the morph plans against the revealed text.
        var pendingSourceCursor: Int?
        /// Tests silence the refusal beep; the operator hears it in the app.
        var playsRefusalSound = true
        /// Count of edits refused because the map could not route them.
        private(set) var refusedEditCount = 0
        /// Animates syntax appearing or disappearing around the caret. Created
        /// on the first caret-driven reveal change that can animate.
        private(set) var revealTransition: RevealTransitionOverlay?
        /// What the last rebuild did about animating its reveal. Read by tests.
        private(set) var lastRevealTransitionOutcome = "idle"

        private var userScrollGesture = UserScrollGestureState()
        private var userScrollIdleResetItem: DispatchWorkItem?
        private var userScrollIdleResetGeneration = 0
        private var isApplyingPresentation = false
        private var isRoutingEdit = false
        private var compositionSourceRange: NSRange?
        private var isObservingSource = false
        private var isTornDown = false

        init(document: Document, theme: ReaderTheme) {
            self.document = document
            self.theme = theme
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    teardown()
                }
            }
        }

        func teardown() {
            isTornDown = true
            userScrollIdleResetItem?.cancel()
            userScrollIdleResetItem = nil
            NotificationCenter.default.removeObserver(self)
            revealTransition?.finishImmediately()
            textView = nil
            scrollView = nil
            userScrollGesture.end()
        }

        // MARK: - Building

        func rebuildIfNeeded(themeKey: String) {
            guard isActive else { return }
            let documentChanged = lastDocumentID != document.id
            let textChanged = lastTextRevision != document.textRevision
            if documentChanged || textChanged {
                // A fresh text invalidates the reveal; the next caret move restores it.
                revealedSourceRanges = []
            }
            let needsBuild = documentChanged
                || textChanged
                || lastThemeKey != themeKey
                || lastRevealedSourceRanges != revealedSourceRanges
                || presentation == nil
            let arrivingCursor = pendingSourceCursor
            pendingSourceCursor = nil
            guard needsBuild else {
                if let arrivingCursor {
                    deliverSourceCursor(arrivingCursor, themeKey: themeKey)
                }
                applyPendingViewportIfReady()
                return
            }

            let needsRatioScroll = documentChanged || presentation == nil
            performRebuild(themeKey: themeKey, sourceCursor: arrivingCursor)
            if let arrivingCursor {
                Self.log.debug("delivered source cursor \(arrivingCursor, privacy: .public) with a build")
            }

            guard needsRatioScroll else { return }
            didRestoreViewport = false
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive else { return }
                self.scrollView?.layoutSubtreeIfNeeded()
                // A mode switch places the new build on its anchor in the
                // same turn; the saved ratio is only for a build nothing placed.
                if !self.didRestoreViewport,
                   self.pendingViewportSourceLine == nil,
                   self.pendingScrollRatio == nil {
                    self.scrollToRatio(self.document.scrollRatio)
                }
                self.applyPendingViewportIfReady()
            }
        }

        /// A before snapshot a routed edit measured and remapped into the new
        /// text's offsets, with the new-text source ranges to measure after
        /// the rebuild.
        struct PreparedRevealTransition {
            let before: RevealTransitionSnapshot
            let sourceRanges: [NSRange]
        }

        /// What a routed edit hands over so its syntax animates into place:
        /// the old source range it replaces, the replacement's range in the
        /// new text, and where each old source offset lands (nil: removed).
        struct RoutedEditTransition {
            let oldRange: NSRange
            let newRange: NSRange
            let newOffset: (Int) -> Int?
        }

        /// Parses the source, builds the presentation with the reveal for
        /// `sourceCursor` (or the current reveal when nil), applies it to the
        /// storage as a minimal replacement, and places the caret at the cursor.
        /// With `animatesReveal`, a change that only shows or hides syntax
        /// animates: the old layout is measured before the replacement and the
        /// new one after it. Text changes never animate, so typing pays nothing,
        /// unless the edit measured its own before snapshot (`editTransition`).
        private func performRebuild(
            themeKey: String,
            sourceCursor requestedCursor: Int?,
            animatesReveal: Bool = false,
            editTransition: PreparedRevealTransition? = nil
        ) {
            finishRevealTransition()
            let textUnchanged = lastDocumentID == document.id
                && lastTextRevision == document.textRevision
            let map = textUnchanged && sourceMap != nil
                ? sourceMap!
                : MarkdownSourceMap.parse(document.rawText)
            // The appearance, the font size, or the file can change while a
            // syllable is being composed. It is not in the source yet, so it is
            // lifted out here and composed again at the same place below.
            var composition = textView?.takeComposition()
            var composedRange = NSRange(location: 0, length: 0)
            if composition != nil {
                if lastDocumentID == document.id, let compositionSourceRange {
                    composedRange = Self.shift(compositionSourceRange, from: lastSourceText, to: document.rawText)
                } else {
                    composition = nil
                }
            }
            let sourceCursor = (composition == nil ? requestedCursor : composedRange.location).map {
                max(0, min($0, (document.rawText as NSString).length))
            }
            let previousReveal = revealedSourceRanges
            let previousPresentation = presentation
            if let sourceCursor {
                revealedSourceRanges = ReaderReveal.ranges(in: map, sourceCursor: sourceCursor)
            }
            let built = ReaderPresentation.build(
                text: document.rawText,
                sourceMap: map,
                theme: theme,
                baseURL: document.fileURL?.deletingLastPathComponent(),
                revealedSourceRanges: revealedSourceRanges
            )
            let prepared: PreparedRevealTransition?
            if let editTransition {
                prepared = editTransition
            } else if animatesReveal {
                prepared = captureRevealTransition(
                    textUnchanged: textUnchanged,
                    previous: previousPresentation,
                    revealChanged: previousReveal != revealedSourceRanges,
                    sourceRanges: previousReveal + revealedSourceRanges
                )
            } else {
                skipRevealTransition("not a caret move")
                prepared = nil
            }
            sourceMap = map
            presentation = built
            lastDocumentID = document.id
            lastTextRevision = document.textRevision
            lastSourceText = document.rawText
            lastThemeKey = themeKey
            lastRevealedSourceRanges = revealedSourceRanges
            compositionSourceRange = nil

            applyPresentation(built)
            if let sourceCursor, let textView {
                let readerOffset = built.offsetMap.readerOffset(forSourceOffset: sourceCursor)
                isApplyingPresentation = true
                textView.setSelectedRange(NSRange(location: readerOffset, length: 0))
                isApplyingPresentation = false
            }
            if let composition, let textView {
                let start = built.offsetMap.readerOffset(forSourceOffset: composedRange.location)
                let end = built.offsetMap.readerOffset(forSourceOffset: NSMaxRange(composedRange))
                textView.setMarkedText(
                    composition.string,
                    selectedRange: composition.selection,
                    replacementRange: NSRange(location: start, length: end - start)
                )
            }
            if let prepared {
                startRevealTransition(from: prepared.before, built: built, sourceRanges: prepared.sourceRanges)
            }
        }

        // MARK: - Reveal transition

        /// Measures the paragraphs the reveal change touches, and the visible
        /// ones below them, while the storage still holds the old build.
        /// Returns nil, with the reason recorded, when the change should swap
        /// instantly.
        private func captureRevealTransition(
            textUnchanged: Bool,
            previous: ReaderPresentation?,
            revealChanged: Bool,
            sourceRanges: [NSRange]
        ) -> PreparedRevealTransition? {
            guard textUnchanged, let previous else {
                return skipRevealTransition("text changed")
            }
            guard revealChanged, !sourceRanges.isEmpty else {
                return skipRevealTransition("reveal unchanged")
            }
            guard let textView, textView.window != nil else {
                return skipRevealTransition("no window")
            }
            guard ModeMorphPolicy.canMorph(sourceLength: (document.rawText as NSString).length) else {
                return skipRevealTransition("policy")
            }
            let measured = RevealTransitionPlanner.sourceRangesExtendedToVisibleBottom(
                sourceRanges,
                in: textView,
                map: previous.offsetMap
            )
            do {
                let before = try RevealTransitionPlanner.snapshot(
                    in: textView,
                    offsetMap: previous.offsetMap,
                    sourceRanges: measured
                )
                return PreparedRevealTransition(before: before, sourceRanges: measured)
            } catch {
                return skipRevealTransition("measuring the old layout threw \(error)")
            }
        }

        /// Measures the paragraph an edit is about to replace, and the visible
        /// ones below it, while the storage still holds the old text, keyed by
        /// the new text's offsets. The same paragraphs are measured after the
        /// rebuild, shifted by the edit, so a glyph at the bottom edge slides
        /// out of view instead of fading. Returns nil, with the reason
        /// recorded, when the edit should swap instantly.
        private func captureEditTransition(_ request: RoutedEditTransition) -> PreparedRevealTransition? {
            finishRevealTransition()
            guard let textView, textView.window != nil, let presentation else {
                skipRevealTransition("no window")
                return nil
            }
            guard ModeMorphPolicy.canMorph(sourceLength: (document.rawText as NSString).length) else {
                skipRevealTransition("policy")
                return nil
            }
            let measured = RevealTransitionPlanner.sourceRangesExtendedToVisibleBottom(
                [request.oldRange],
                in: textView,
                map: presentation.offsetMap
            )
            do {
                let snapshot = try RevealTransitionPlanner.snapshot(
                    in: textView,
                    offsetMap: presentation.offsetMap,
                    sourceRanges: measured
                )
                // Everything measured beyond the edit lies after it and shifts.
                let extended = measured.dropFirst().map { range -> NSRange in
                    let start = request.newOffset(range.location) ?? range.location
                    let end = request.newOffset(NSMaxRange(range)) ?? NSMaxRange(range)
                    return NSRange(location: start, length: max(0, end - start))
                }
                return PreparedRevealTransition(
                    before: snapshot.remapped(through: request.newOffset),
                    sourceRanges: [request.newRange] + extended
                )
            } catch {
                skipRevealTransition("measuring the old layout threw \(error)")
                return nil
            }
        }

        private func startRevealTransition(
            from before: RevealTransitionSnapshot,
            built: ReaderPresentation,
            sourceRanges: [NSRange]
        ) {
            guard let textView else { return }
            let after: RevealTransitionSnapshot
            do {
                after = try RevealTransitionPlanner.snapshot(
                    in: textView,
                    offsetMap: built.offsetMap,
                    sourceRanges: sourceRanges
                )
            } catch {
                skipRevealTransition("measuring the new layout threw \(error)")
                return
            }
            let plan = RevealTransitionPlanner.plan(before: before, after: after)
            let overlay = revealTransition ?? RevealTransitionOverlay()
            revealTransition = overlay
            overlay.run(plan, in: textView)
            lastRevealTransitionOutcome = overlay.lastOutcome
        }

        @discardableResult
        private func skipRevealTransition(_ reason: String) -> PreparedRevealTransition? {
            lastRevealTransitionOutcome = "skipped: " + reason
            if reason != "not a caret move" {
                Self.log.info("reveal transition skipped: \(reason, privacy: .public)")
            }
            return nil
        }

        /// Jumps a running reveal animation to its end state. Called before any
        /// rebuild, storage replacement, caret move, or mode morph.
        private func finishRevealTransition() {
            revealTransition?.finishImmediately()
        }

        /// Replaces only the part of the storage that differs from the new
        /// presentation: the text between the common prefix and suffix, then
        /// any attribute runs in the untouched prefix and suffix that changed
        /// (a reveal or a construct change restyles text without changing it).
        private func applyPresentation(_ built: ReaderPresentation) {
            guard let textView, let storage = textView.textStorage else { return }
            finishRevealTransition()
            isApplyingPresentation = true
            defer { isApplyingPresentation = false }

            let fixed = NSMutableAttributedString(attributedString: built.attributedString)
            if fixed.length > 0 {
                fixed.fixAttributes(in: NSRange(location: 0, length: fixed.length))
            }
            let old = storage.string as NSString
            let new = fixed.string as NSString
            let (prefix, suffix) = Self.commonAffixes(old, new)
            let oldMiddle = NSRange(location: prefix, length: old.length - prefix - suffix)
            let newMiddle = NSRange(location: prefix, length: new.length - prefix - suffix)

            (textView.layoutManager as? ReaderLayoutManager)?.emptyLastLineAttributes = built.emptyLastLineAttributes
            storage.beginEditing()
            if oldMiddle.length > 0 || newMiddle.length > 0 {
                storage.replaceCharacters(in: oldMiddle, with: fixed.attributedSubstring(from: newMiddle))
            }
            Self.applyAttributeDifferences(
                from: fixed,
                to: storage,
                in: NSRange(location: 0, length: prefix)
            )
            Self.applyAttributeDifferences(
                from: fixed,
                to: storage,
                in: NSRange(location: NSMaxRange(newMiddle), length: suffix)
            )
            storage.endEditing()
            textView.updateReaderLayoutMetrics()
        }

        /// Where `range` of `old` is in `new`, which can differ from it in many
        /// places. An offset keeps its column in its line. When the line itself
        /// changed, it stays with the text around it in the line that took its
        /// place.
        private static func shift(_ range: NSRange, from old: String, to new: String) -> NSRange {
            guard old != new else { return range }
            let oldLines = (old as NSString).components(separatedBy: "\n")
            let newLines = (new as NSString).components(separatedBy: "\n")
            let difference = newLines.difference(from: oldLines)
            var removed = IndexSet(), inserted = IndexSet()
            for change in difference {
                switch change {
                case let .remove(offset, _, _): removed.insert(offset)
                case let .insert(offset, _, _): inserted.insert(offset)
                }
            }
            func shift(_ offset: Int) -> Int {
                var line = 0, column = offset
                while line < oldLines.count - 1, column > oldLines[line].utf16.count {
                    column -= oldLines[line].utf16.count + 1
                    line += 1
                }
                // The kept lines pair up in order; count those above this one.
                let keptAbove = line - removed.count(in: 0..<line)
                var target = 0, kept = 0
                while target < newLines.count, kept < keptAbove {
                    if !inserted.contains(target) { kept += 1 }
                    target += 1
                }
                if removed.contains(line) {
                    // Of the new lines in this place, the most similar one is
                    // this line edited; the others were added around it.
                    let old = oldLines[line] as NSString
                    var (prefix, suffix) = (0, 0)
                    var candidate = target
                    while inserted.contains(candidate) {
                        let common = commonAffixes(old, newLines[candidate] as NSString)
                        if common.prefix + common.suffix > prefix + suffix {
                            (prefix, suffix) = common
                            target = candidate
                        }
                        candidate += 1
                    }
                    let taken = inserted.contains(target) ? newLines[target] : ""
                    if column > prefix {
                        let length = oldLines[line].utf16.count
                        column = column >= length - suffix ? column + taken.utf16.count - length : prefix
                    }
                } else {
                    while inserted.contains(target) { target += 1 }
                }
                let start = newLines.prefix(target).reduce(0) { $0 + $1.utf16.count + 1 }
                return min(start + column, new.utf16.count)
            }
            let start = shift(range.location)
            return NSRange(location: start, length: max(0, shift(NSMaxRange(range)) - start))
        }

        /// UTF-16 lengths of the common prefix and suffix, never splitting a
        /// surrogate pair.
        static func commonAffixes(_ old: NSString, _ new: NSString) -> (prefix: Int, suffix: Int) {
            let limit = min(old.length, new.length)
            var prefix = 0
            while prefix < limit, old.character(at: prefix) == new.character(at: prefix) {
                prefix += 1
            }
            if prefix > 0, prefix < limit, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) {
                prefix -= 1
            }
            var suffix = 0
            while suffix < limit - prefix,
                  old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) {
                suffix += 1
            }
            if suffix > 0, suffix < limit - prefix,
               UTF16.isTrailSurrogate(old.character(at: old.length - suffix)) {
                suffix -= 1
            }
            return (prefix, suffix)
        }

        private static func applyAttributeDifferences(
            from new: NSAttributedString,
            to storage: NSTextStorage,
            in range: NSRange
        ) {
            var location = range.location
            let end = NSMaxRange(range)
            while location < end {
                var newRun = NSRange()
                let newAttributes = new.attributes(at: location, longestEffectiveRange: &newRun, in: range)
                var oldRun = NSRange()
                let oldAttributes = storage.attributes(at: location, longestEffectiveRange: &oldRun, in: range)
                let runEnd = min(NSMaxRange(newRun), NSMaxRange(oldRun))
                if !attributesMatch(newAttributes, oldAttributes) {
                    storage.setAttributes(newAttributes, range: NSRange(location: location, length: runEnd - location))
                }
                location = runEnd
            }
        }

        /// Attachments are fresh objects on every build; their identity must
        /// not count as a difference or an image would relayout per keystroke.
        private static func attributesMatch(
            _ lhs: [NSAttributedString.Key: Any],
            _ rhs: [NSAttributedString.Key: Any]
        ) -> Bool {
            var left = lhs
            var right = rhs
            left[.attachment] = nil
            right[.attachment] = nil
            return (left as NSDictionary).isEqual(to: right)
        }

        /// Builds the native reader synchronously when a mode morph needs the
        /// incoming text and offset map before SwiftUI's next update settles.
        func prepareForMorph(themeKey: String, sourceCursor: Int? = nil) {
            finishRevealTransition()
            let wasActive = isActive
            isActive = true
            if let sourceCursor {
                pendingSourceCursor = sourceCursor
            }
            rebuildIfNeeded(themeKey: themeKey)
            applyPendingViewportIfReady()
            isActive = wasActive
        }

        /// Takes a cursor from a mode switch. SwiftUI may update the reader
        /// before or after the container hands the cursor over, so a reader
        /// that is already current takes it now and one that is not keeps it
        /// for its next build.
        func receiveSourceCursor(_ sourceCursor: Int) {
            let isCurrent = isActive
                && presentation != nil
                && lastDocumentID == document.id
                && lastTextRevision == document.textRevision
            guard isCurrent, let themeKey = lastThemeKey else {
                pendingSourceCursor = sourceCursor
                return
            }
            pendingSourceCursor = nil
            deliverSourceCursor(sourceCursor, themeKey: themeKey)
        }

        /// Places the caret for a source cursor on an already current build:
        /// rebuilds when the cursor's reveal differs from the one shown,
        /// otherwise only moves the selection.
        private func deliverSourceCursor(_ sourceCursor: Int, themeKey: String) {
            guard let textView, let sourceMap, let presentation else { return }
            let bounded = max(0, min(sourceCursor, (document.rawText as NSString).length))
            let reveal = ReaderReveal.ranges(in: sourceMap, sourceCursor: bounded)
            if reveal != revealedSourceRanges {
                performRebuild(themeKey: themeKey, sourceCursor: bounded)
                Self.log.debug("delivered source cursor \(bounded, privacy: .public) with a reveal rebuild")
                return
            }
            let readerOffset = presentation.offsetMap.readerOffset(forSourceOffset: bounded)
            isApplyingPresentation = true
            textView.setSelectedRange(NSRange(location: readerOffset, length: 0))
            isApplyingPresentation = false
            Self.log.debug("delivered source cursor \(bounded, privacy: .public) to reader \(readerOffset, privacy: .public)")
        }

        /// The caret as a source offset, sticking to the visible character it
        /// sits next to. A range selection collapses to its start.
        func currentSourceCursor() -> Int? {
            guard let textView, let presentation else { return nil }
            let selection = textView.selectedRange()
            guard selection.location != NSNotFound else { return nil }
            let cursor = presentation.offsetMap.sourceInsertionOffset(forReaderOffset: selection.location)
            Self.log.debug("captured source cursor \(cursor, privacy: .public) from reader \(selection.location, privacy: .public)")
            return cursor
        }

        // MARK: - Source changes made elsewhere (undo, redo, reload)

        /// Nothing in the SwiftUI tree reads `rawText` on the reader's behalf,
        /// so an undo performed while formatted mode is showing would leave the
        /// reader stale. Observe the source directly and rebuild on the next turn.
        func observeSourceChanges() {
            guard !isObservingSource, !isTornDown else { return }
            isObservingSource = true
            withObservationTracking {
                _ = document.rawText
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isObservingSource = false
                    self.rebuildForExternalSourceChange()
                    self.observeSourceChanges()
                }
            }
        }

        private func rebuildForExternalSourceChange() {
            guard isActive,
                  !isRoutingEdit,
                  let themeKey = lastThemeKey,
                  lastDocumentID == document.id,
                  lastTextRevision != document.textRevision,
                  let textView else { return }
            let editorCursor = document.sharedEditorBridge.morphTextView()?.selectedRange().location
            let sourceLength = (document.rawText as NSString).length
            let cursor = min(max(0, editorCursor ?? sourceLength), sourceLength)
            performRebuild(themeKey: themeKey, sourceCursor: cursor)
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        // MARK: - Routing edits to the source

        func undoManager(for view: NSTextView) -> UndoManager? {
            document.undoManager
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard let readerTextView = self.textView, textView === readerTextView else { return false }
            if readerTextView.isUpdatingMarkedText || readerTextView.hasMarkedText() {
                return true
            }
            guard let replacementString else {
                // Attribute-only change (font panel, ruler): nothing to route.
                return false
            }
            routeEdit(readerRange: affectedCharRange, replacement: replacementString)
            return false
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextInRanges affectedRanges: [NSValue],
            replacementStrings: [String]?
        ) -> Bool {
            guard affectedRanges.count == 1 else {
                refuse("multiple ranges")
                return false
            }
            return self.textView(
                textView,
                shouldChangeTextIn: affectedRanges[0].rangeValue,
                replacementString: replacementStrings?.first
            )
        }

        /// Translates a reader edit into the exact source edit and applies it.
        @discardableResult
        func routeEdit(readerRange: NSRange, replacement: String) -> Bool {
            guard let presentation else {
                refuse("no presentation")
                return false
            }
            guard let sourceRange = presentation.offsetMap.sourceRange(forReaderRange: readerRange) else {
                return routeDeletionOfSubstitution(readerRange: readerRange, replacement: replacement)
            }
            // A keystroke that changes the line's block syntax (`# `, `> `,
            // `- `) changes what block the line is and animates like a
            // command; any other keystroke stays instant and measures nothing.
            var transition: RoutedEditTransition?
            let source = document.rawText as NSString
            if let sourceMap,
               !MarkdownBlockPrefix.isInsideRawBlock(sourceMap, offset: sourceRange.location),
               MarkdownBlockPrefix.changes(in: source, replacing: sourceRange, with: replacement) {
                let edit = MarkdownSourceEdit(range: sourceRange, replacement: replacement, selection: sourceRange, kept: [])
                transition = RoutedEditTransition(
                    oldRange: edit.range,
                    newRange: edit.newRange,
                    newOffset: edit.newOffset(forOldOffset:)
                )
            }
            return routeSourceEdit(
                sourceRange: sourceRange,
                replacement: replacement,
                readerRange: readerRange,
                transition: transition
            )
        }

        /// A reader range the one-to-one mapping refused holds a substituted
        /// glyph (a list marker, a thematic break, an image, the front
        /// matter). Deleting it deletes the construct's whole source, and the
        /// change animates like a heading change: the glyph fades out and the
        /// line's text slides. Typing over it stays refused; the glyph stands
        /// for more than one source character and the map cannot say which.
        private func routeDeletionOfSubstitution(readerRange: NSRange, replacement: String) -> Bool {
            guard replacement.isEmpty,
                  let presentation,
                  let sourceRange = presentation.offsetMap.sourceRange(forDeletionOf: readerRange) else {
                refuse("reader \(readerRange) is not routable")
                return false
            }
            Self.log.debug(
                "widened deletion of reader \(readerRange.location, privacy: .public)+\(readerRange.length, privacy: .public) to source \(sourceRange.location, privacy: .public)+\(sourceRange.length, privacy: .public)"
            )
            let edit = MarkdownSourceEdit(
                range: sourceRange,
                replacement: "",
                selection: NSRange(location: sourceRange.location, length: 0),
                kept: []
            )
            return routeSourceEdit(
                sourceRange: edit.range,
                replacement: edit.replacement,
                readerRange: readerRange,
                sourceSelection: edit.selection,
                transition: RoutedEditTransition(
                    oldRange: edit.range,
                    newRange: edit.newRange,
                    newOffset: edit.newOffset(forOldOffset:)
                )
            )
        }

        /// `sourceSelection` is the selection to show after the rebuild, as a
        /// source range; nil puts a caret after the replacement. Its start is
        /// the cursor the reveal is computed for. With `transition`, the edit
        /// animates its syntax into place; typing passes nil and stays instant.
        @discardableResult
        private func routeSourceEdit(
            sourceRange: NSRange,
            replacement: String,
            readerRange: NSRange,
            sourceSelection: NSRange? = nil,
            transition: RoutedEditTransition? = nil
        ) -> Bool {
            guard let textView, let themeKey = lastThemeKey else {
                refuse("reader not built")
                return false
            }
            isRoutingEdit = true
            defer { isRoutingEdit = false }
            let prepared = transition.flatMap { captureEditTransition($0) }
            guard document.sharedEditorBridge.applySourceEdit(in: sourceRange, with: replacement) else {
                refuse("editor unavailable for source \(sourceRange)")
                return false
            }
            let cursor = sourceSelection?.location
                ?? sourceRange.location + (replacement as NSString).length
            performRebuild(themeKey: themeKey, sourceCursor: cursor, editTransition: prepared)
            if let sourceSelection, sourceSelection.length > 0 {
                selectSource(sourceSelection)
            }
            textView.scrollRangeToVisible(textView.selectedRange())
            Self.log.debug(
                "routed reader \(readerRange.location, privacy: .public)+\(readerRange.length, privacy: .public) to source \(sourceRange.location, privacy: .public)+\(sourceRange.length, privacy: .public) replacement=\((replacement as NSString).length, privacy: .public)"
            )
            return true
        }

        /// Enter replaces the selection with a paragraph break in prose, a
        /// single newline in line-based blocks, or the next list item or
        /// quote line (`ReaderNewline`), then routes like any other edit. An
        /// Enter that writes or removes a marker animates it into place; a
        /// plain newline stays instant.
        func insertNewline() {
            guard let textView, let presentation, let sourceMap else {
                refuse("no presentation for newline")
                return
            }
            let readerRange = textView.selectedRange()
            guard let sourceRange = presentation.offsetMap.sourceRange(forReaderRange: readerRange) else {
                refuse("reader \(readerRange) is not routable")
                return
            }
            let edit = ReaderNewline.edit(
                in: document.rawText as NSString,
                sourceMap: sourceMap,
                selection: sourceRange
            )
            let transition = ReaderNewline.changesBlock(edit)
                ? RoutedEditTransition(
                    oldRange: edit.range,
                    newRange: edit.newRange,
                    newOffset: edit.newOffset(forOldOffset:)
                )
                : nil
            routeSourceEdit(
                sourceRange: edit.range,
                replacement: edit.replacement,
                readerRange: readerRange,
                sourceSelection: edit.selection,
                transition: transition
            )
        }

        /// Moves the selected list items one level deeper or shallower and
        /// slides them there. Returns false when the selection is not in a list.
        func changeListDepth(_ direction: MarkdownListDepth.Direction) -> Bool {
            guard let textView, let presentation, let sourceMap else { return false }
            let readerRange = textView.selectedRange()
            // Only line starts are rewritten, so a selection holding a bullet
            // or image, which has no exact source range, still has usable ends.
            let start = presentation.offsetMap.sourceInsertionOffset(forReaderOffset: readerRange.location)
            let end = readerRange.length == 0
                ? start
                : max(start, presentation.offsetMap.sourceInsertionOffset(forReaderOffset: NSMaxRange(readerRange)))
            guard let edit = MarkdownListDepth.edit(
                in: document.rawText as NSString,
                sourceMap: sourceMap,
                selection: NSRange(location: start, length: end - start),
                direction: direction
            ) else { return false }
            guard edit.range.length > 0 else { return true }
            routeSourceEdit(
                sourceRange: edit.range,
                replacement: edit.replacement,
                readerRange: readerRange,
                sourceSelection: edit.selection,
                transition: RoutedEditTransition(
                    oldRange: edit.range,
                    newRange: edit.newRange,
                    newOffset: edit.newOffset(forOldOffset:)
                )
            )
            return true
        }

        /// Wraps the selection's source range in `prefix` and `suffix`, or
        /// removes those delimiters when the selection already sits inside a
        /// construct made by them. The source text of the range is kept, so
        /// hidden syntax inside it survives. The wrapped content stays selected
        /// afterwards; a collapsed selection leaves the caret between the
        /// delimiters.
        func wrapSelection(prefix: String, suffix: String) {
            guard let textView, let presentation, let sourceMap else {
                refuse("no presentation for wrap")
                return
            }
            let readerRange = textView.selectedRange()
            guard let sourceRange = presentation.offsetMap.sourceRange(forReaderRange: readerRange) else {
                refuse("reader \(readerRange) is not routable")
                return
            }
            let edit = MarkdownWrapToggle.edit(
                in: document.rawText as NSString,
                sourceMap: sourceMap,
                selection: sourceRange,
                prefix: prefix,
                suffix: suffix
            )
            routeSourceEdit(
                sourceRange: edit.range,
                replacement: edit.replacement,
                readerRange: readerRange,
                sourceSelection: edit.selection,
                transition: RoutedEditTransition(
                    oldRange: edit.range,
                    newRange: edit.newRange,
                    newOffset: edit.newOffset(forOldOffset:)
                )
            )
        }

        /// Makes the lines the selection touches headings of `level` (0 for
        /// paragraphs), then selects their content. The caret lands on the
        /// heading line, so its prefix is revealed and fades in while the
        /// text crossfades to its new size and the paragraphs below slide.
        func applyHeading(level: Int) {
            guard let textView, let presentation else {
                refuse("no presentation for heading")
                return
            }
            let readerRange = textView.selectedRange()
            guard let sourceRange = presentation.offsetMap.sourceRange(forReaderRange: readerRange) else {
                refuse("reader \(readerRange) is not routable")
                return
            }
            let source = document.rawText as NSString
            guard let edit = MarkdownHeadingEdit.edit(in: source, selection: sourceRange, level: level) else {
                refuse("heading \(level) cannot rewrite source \(sourceRange)")
                return
            }
            guard source.substring(with: edit.range) != edit.replacement else {
                selectSource(edit.selection)
                return
            }
            routeSourceEdit(
                sourceRange: edit.range,
                replacement: edit.replacement,
                readerRange: readerRange,
                sourceSelection: edit.selection,
                transition: RoutedEditTransition(
                    oldRange: edit.range,
                    newRange: edit.newRange,
                    newOffset: edit.newOffset(forOldOffset:)
                )
            )
        }

        /// Selects a source range in the reader without touching the reveal.
        private func selectSource(_ sourceSelection: NSRange) {
            guard let textView, let presentation else { return }
            let start = presentation.offsetMap.readerOffset(forSourceOffset: sourceSelection.location)
            let end = presentation.offsetMap.readerOffset(forSourceOffset: NSMaxRange(sourceSelection))
            isApplyingPresentation = true
            textView.setSelectedRange(NSRange(location: min(start, end), length: abs(end - start)))
            isApplyingPresentation = false
        }

        private func refuse(_ reason: String) {
            refusedEditCount += 1
            Self.log.notice("refused edit: \(reason, privacy: .public)")
            if playsRefusalSound {
                NSSound.beep()
            }
        }

        // MARK: - Find

        func selectedText() -> String? {
            guard let textView else { return nil }
            let selection = textView.selectedRange()
            guard selection.location != NSNotFound, selection.length > 0 else { return nil }
            return (textView.string as NSString).substring(with: selection)
        }

        /// Searches the formatted text, so hidden syntax is not matched, from
        /// the selection onward (or backward) and wraps around once. A match
        /// is selected and scrolled into view.
        func find(_ query: String, forward: Bool) -> Bool {
            guard let textView, !query.isEmpty else { return false }
            let content = textView.string as NSString
            let selection = textView.selectedRange()
            let options: NSString.CompareOptions = forward ? [.caseInsensitive] : [.caseInsensitive, .backwards]
            let searchRange: NSRange
            let wrappedRange: NSRange
            if forward {
                let start = min(NSMaxRange(selection), content.length)
                searchRange = NSRange(location: start, length: content.length - start)
                wrappedRange = NSRange(location: 0, length: start)
            } else {
                let end = max(selection.location, 0)
                searchRange = NSRange(location: 0, length: end)
                wrappedRange = NSRange(location: end, length: content.length - end)
            }
            let primary = content.range(of: query, options: options, range: searchRange)
            let match = primary.location != NSNotFound
                ? primary
                : content.range(of: query, options: options, range: wrappedRange)
            guard match.location != NSNotFound else { return false }
            textView.setSelectedRange(match)
            textView.scrollRangeToVisible(match)
            return true
        }

        // MARK: - Reveal tracking

        func textViewDidChangeSelection(_ notification: Notification) {
            guard isActive,
                  !isApplyingPresentation,
                  !isRoutingEdit,
                  let textView,
                  notification.object as? NSTextView === textView,
                  !textView.hasMarkedText(),
                  !textView.isUpdatingMarkedText else { return }
            // Any caret move or drag ends a running reveal animation.
            finishRevealTransition()
            let selection = textView.selectedRange()
            // A range selection keeps the current reveal: rebuilding the storage
            // under a mouse drag would shift the drag anchor.
            guard selection.length == 0 else { return }
            updateReveal(forReaderCaret: selection.location)
        }

        func updateReveal(forReaderCaret caret: Int) {
            guard let presentation, let sourceMap, let themeKey = lastThemeKey else { return }
            let sourceCursor = presentation.offsetMap.sourceInsertionOffset(forReaderOffset: caret)
            let reveal = ReaderReveal.ranges(in: sourceMap, sourceCursor: sourceCursor)
            guard reveal != revealedSourceRanges else { return }
            performRebuild(themeKey: themeKey, sourceCursor: sourceCursor, animatesReveal: true)
        }

        // MARK: - Composition

        func compositionWillStart(readerRange: NSRange) -> Bool {
            guard let presentation,
                  let sourceRange = presentation.offsetMap.sourceRange(forReaderRange: readerRange) else {
                refuse("composition at reader \(readerRange) is not routable")
                return false
            }
            compositionSourceRange = sourceRange
            textView?.compositionAttributes = compositionAttributes(at: readerRange.location, in: presentation)
            return true
        }

        /// The style of the text a composition at `caret` continues: the
        /// character before it, or the one after it at a line start. A revealed
        /// marker's dimming and gutter kern are not for the text after it. Nil
        /// on the empty last line, which has its own style.
        private func compositionAttributes(
            at caret: Int,
            in presentation: ReaderPresentation
        ) -> [NSAttributedString.Key: Any]? {
            guard let storage = textView?.textStorage, storage.length > 0 else { return nil }
            let startsLine = caret == 0 || (storage.string as NSString).character(at: caret - 1) == 0x0A
            if startsLine, caret == storage.length { return nil }
            let source = startsLine ? caret : caret - 1
            var attributes = storage.attributes(at: source, effectiveRange: nil)
            attributes[.attachment] = nil
            attributes[.kern] = nil
            let marker = presentation.offsetMap.records.first {
                $0.role == .syntax && NSLocationInRange(source, $0.readerRange)
            }
            switch marker?.kind {
            case .listItem, .heading: attributes[.foregroundColor] = theme.bodyColor
            default: break
            }
            return attributes
        }

        func commitComposition(_ string: String, readerRange: NSRange) {
            guard let sourceRange = compositionSourceRange else {
                compositionDidEnd()
                return
            }
            compositionSourceRange = nil
            if !routeSourceEdit(sourceRange: sourceRange, replacement: string, readerRange: readerRange) {
                compositionDidEnd()
            }
        }

        /// Composition ended without a commit: put the storage back to the
        /// presentation so no marked text lingers.
        func compositionDidEnd() {
            compositionSourceRange = nil
            guard let presentation else { return }
            applyPresentation(presentation)
        }

        // MARK: - Viewport

        func setPendingViewportRestore(
            sourceLine: Int?,
            ratio: Double,
            applyImmediately: Bool
        ) {
            pendingViewportSourceLine = sourceLine
            pendingScrollRatio = max(0, min(1, ratio))
            if applyImmediately {
                applyPendingViewportIfReady()
            }
        }

        func scheduleFocusIfAppropriate() {
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.isActive,
                      let textView = self.textView,
                      textView.isDocumentActive,
                      let window = textView.window else { return }

                if let fieldEditor = window.firstResponder as? NSTextView,
                   !(fieldEditor is MarkdownNSTextView),
                   !(fieldEditor is ReaderNSTextView) {
                    return
                }
                _ = self.focusTextView()
            }
        }

        @discardableResult
        func focusTextView() -> Bool {
            guard isActive,
                  let textView,
                  textView.isDocumentActive else { return false }
            textView.window?.makeFirstResponder(textView)
            return textView.window?.firstResponder === textView
        }

        func currentSourceLineAtViewportCenter() -> Int? {
            guard let textView,
                  let scrollView,
                  let presentation else { return nil }
            let visibleRect = scrollView.contentView.documentVisibleRect
            let point = NSPoint(
                x: textView.textContainerOrigin.x + 1,
                y: visibleRect.midY
            )
            let readerOffset = min(
                max(0, textView.characterIndexForInsertion(at: point)),
                textView.string.utf16.count
            )
            let sourceOffset = presentation.offsetMap.sourceOffset(forReaderOffset: readerOffset)
            return document.sourceLine(containingUTF16Offset: sourceOffset)
        }

        func currentScrollRatio() -> Double? {
            guard let textView, let scrollView else { return nil }
            let totalHeight = textView.bounds.height
            guard totalHeight > 0 else { return nil }
            let visibleRect = scrollView.contentView.documentVisibleRect
            let centerY = visibleRect.minY + visibleRect.height / 2
            return max(0, min(1, Double(centerY / totalHeight)))
        }

        func scrollToRatio(_ ratio: Double) {
            guard let textView, let scrollView else { return }
            let totalHeight = textView.bounds.height
            let visibleHeight = scrollView.contentView.bounds.height
            let scrollableHeight = max(0, totalHeight - visibleHeight)
            let centerY = CGFloat(ratio) * totalHeight
            let targetY = max(0, min(scrollableHeight, centerY - visibleHeight / 2))
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            syncActiveHeading()
        }

        @discardableResult
        func scrollToSourceLineCentered(_ sourceLine: Int) -> Bool {
            guard let presentation,
                  let range = presentation.offsetMap.readerRange(forSourceLine: sourceLine) else {
                return false
            }
            return scrollToReaderRangeCentered(range)
        }

        func scrollToHeading(_ heading: HeadingNode) {
            pendingHeading = heading
            guard isActive else { return }
            if scrollToSourceLineCentered(heading.lineNumber) {
                pendingHeading = nil
            }
        }

        @objc func scrollViewDidLiveScroll(_ notification: Notification) {
            guard isActive,
                  let scrollView,
                  notification.object as? NSScrollView === scrollView else { return }
            if userScrollGesture.begin() {
                document.registerUserContentScroll()
            }
            scheduleUserScrollIdleReset()
            document.scrollRatio = currentScrollRatio() ?? 0
            document.syncActiveHeadingToScrollPosition()
        }

        @objc func scrollViewDidEndLiveScroll(_ notification: Notification) {
            guard notification.object as? NSScrollView === scrollView else { return }
            userScrollIdleResetItem?.cancel()
            userScrollIdleResetItem = nil
            userScrollGesture.end()
        }

        private func applyPendingViewportIfReady() {
            guard isActive, presentation != nil else { return }

            if let sourceLine = pendingViewportSourceLine {
                let fallbackRatio = pendingScrollRatio
                pendingViewportSourceLine = nil
                pendingScrollRatio = nil
                if !scrollToSourceLineCentered(sourceLine), let ratio = fallbackRatio {
                    scrollToRatio(ratio)
                }
                didRestoreViewport = true
            } else if let ratio = pendingScrollRatio {
                pendingScrollRatio = nil
                scrollToRatio(ratio)
                didRestoreViewport = true
            }

            if let pendingHeading, scrollToSourceLineCentered(pendingHeading.lineNumber) {
                self.pendingHeading = nil
            }
        }

        private func scrollToReaderRangeCentered(_ range: NSRange) -> Bool {
            guard let textView,
                  let scrollView,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else { return false }

            let boundedLocation = max(0, min(range.location, textView.string.utf16.count))
            let boundedLength = max(
                0,
                min(range.length, textView.string.utf16.count - boundedLocation)
            )
            let boundedRange = NSRange(location: boundedLocation, length: boundedLength)
            let targetEnd = min(
                textView.string.utf16.count,
                max(boundedLocation + max(boundedLength, 1), boundedLocation + 1)
            )
            let glyphEnd = layoutManager.glyphIndexForCharacter(at: targetEnd)
            layoutManager.ensureLayout(forGlyphRange: NSRange(location: 0, length: glyphEnd))

            var glyphRange = layoutManager.glyphRange(
                forCharacterRange: boundedRange,
                actualCharacterRange: nil
            )
            if glyphRange.length == 0, glyphEnd > 0 {
                glyphRange = NSRange(location: max(0, glyphEnd - 1), length: 1)
            }
            guard glyphRange.length > 0 else { return false }

            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textView.textContainerOrigin.x
            rect.origin.y += textView.textContainerOrigin.y

            let visibleHeight = scrollView.contentView.bounds.height
            // Centering needs half a viewport of text below the target. On a
            // fresh build the view has not grown that far yet, and the clip
            // view would hold the scroll at the top.
            layoutManager.ensureLayout(
                forBoundingRect: NSRect(x: 0, y: 0, width: textContainer.size.width, height: rect.midY + visibleHeight / 2),
                in: textContainer
            )
            let neededHeight = layoutManager.usedRect(for: textContainer).maxY + textView.textContainerOrigin.y * 2
            if textView.frame.height < neededHeight {
                textView.setFrameSize(NSSize(width: textView.frame.width, height: neededHeight))
            }
            let scrollableHeight = max(0, textView.bounds.height - visibleHeight)
            let targetY = max(0, min(scrollableHeight, rect.midY - visibleHeight / 2))
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            document.scrollRatio = currentScrollRatio() ?? document.scrollRatio
            syncActiveHeading()
            return true
        }

        private func syncActiveHeading() {
            guard let sourceLine = currentSourceLineAtViewportCenter() else { return }
            document.syncActiveHeading(toSourceLine: sourceLine)
        }

        private func scheduleUserScrollIdleReset() {
            userScrollIdleResetItem?.cancel()
            let generation = userScrollIdleResetGeneration
            let workItem = DispatchWorkItem { [weak self] in
                guard let self, self.userScrollIdleResetGeneration == generation else { return }
                self.userScrollGesture.end()
                self.userScrollIdleResetItem = nil
            }
            userScrollIdleResetItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
        }
    }
}
