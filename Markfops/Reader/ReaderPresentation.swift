import AppKit
import Foundation

extension NSAttributedString.Key {
    static let readerCodeSpan = NSAttributedString.Key("com.markfops.reader.codeSpan")
    static let readerCodeBlock = NSAttributedString.Key("com.markfops.reader.codeBlock")
    static let readerBlockQuote = NSAttributedString.Key("com.markfops.reader.blockQuote")
    static let readerHeadingLevel = NSAttributedString.Key("com.markfops.reader.headingLevel")
    static let readerThematicBreak = NSAttributedString.Key("com.markfops.reader.thematicBreak")
    static let readerFrontMatter = NSAttributedString.Key("com.markfops.reader.frontMatter")
}

struct ReaderTheme {
    var bodyFontSize: CGFloat
    var bodyColor: NSColor
    var backgroundColor: NSColor
    var secondaryColor: NSColor
    var linkColor: NSColor
    var codeBackgroundColor: NSColor
    var separatorColor: NSColor
    var contentInsets: NSEdgeInsets
    var maxContentWidth: CGFloat

    static var `default`: ReaderTheme { ReaderTheme(bodyFontSize: 16) }

    /// The theme for an editor font size. Body text is one point larger than
    /// the editor's, so both modes take the same step when the size changes.
    init(editorFontSize: CGFloat) {
        self.init(bodyFontSize: editorFontSize + 1)
    }

    /// The column widens with the text, so a line holds the same amount of it.
    private init(bodyFontSize: CGFloat) {
        self.bodyFontSize = bodyFontSize
        bodyColor = .textColor
        backgroundColor = .textBackgroundColor
        secondaryColor = .secondaryLabelColor
        linkColor = .linkColor
        codeBackgroundColor = NSColor.textColor.withAlphaComponent(0.06)
        separatorColor = .separatorColor
        contentInsets = NSEdgeInsets(top: 40, left: 32, bottom: 80, right: 32)
        maxContentWidth = 780 * bodyFontSize / 16
    }
}

struct ReaderOffsetMap {
    struct Record: Equatable {
        let sourceRange: NSRange
        let readerRange: NSRange
        let kind: MarkdownSourceMap.Kind
        let role: MarkdownSourceMap.Role
        let isSubstitution: Bool
        /// True for hidden syntax that opens an inline construct (`**`, `[`, a
        /// backtick). An insertion point at its reader boundary lands after it,
        /// next to the content; a closing delimiter keeps the point before it.
        let isOpeningDelimiter: Bool

        init(
            sourceRange: NSRange,
            readerRange: NSRange,
            kind: MarkdownSourceMap.Kind,
            role: MarkdownSourceMap.Role,
            isSubstitution: Bool,
            isOpeningDelimiter: Bool = false
        ) {
            self.sourceRange = sourceRange
            self.readerRange = readerRange
            self.kind = kind
            self.role = role
            self.isSubstitution = isSubstitution
            self.isOpeningDelimiter = isOpeningDelimiter
        }

        /// One reader character per source character, so a reader range inside
        /// this record maps to a source range by plain offset arithmetic.
        var isOneToOne: Bool {
            !isSubstitution && readerRange.length == sourceRange.length
        }

        var isInlineSyntax: Bool {
            switch kind {
            case .emphasis, .strong, .strikethrough, .codeSpan, .link, .image,
                 .autolink, .inlineHTML, .lineBreak:
                return true
            default:
                return false
            }
        }
    }

    let records: [Record]
    private let sourceToReader: [Int]
    private let readerToSource: [Int]
    private let sourceLineStarts: [Int]
    private let sourceLength: Int
    private let readerLength: Int

    init(
        records: [Record],
        sourceToReader: [Int],
        readerToSource: [Int],
        sourceLineStarts: [Int],
        sourceLength: Int,
        readerLength: Int
    ) {
        self.records = records
        self.sourceToReader = sourceToReader
        self.readerToSource = readerToSource
        self.sourceLineStarts = sourceLineStarts
        self.sourceLength = sourceLength
        self.readerLength = readerLength
    }

    /// Maps a source UTF-16 boundary to the nearest reader boundary. Source
    /// syntax that is hidden by the reader points at the next visible position.
    func readerOffset(forSourceOffset offset: Int) -> Int {
        guard !sourceToReader.isEmpty else { return 0 }
        let bounded = max(0, min(offset, sourceLength))
        return max(0, min(sourceToReader[bounded], readerLength))
    }

    /// Maps a reader UTF-16 boundary back to the nearest source boundary.
    func sourceOffset(forReaderOffset offset: Int) -> Int {
        guard !readerToSource.isEmpty else { return 0 }
        let bounded = max(0, min(offset, readerLength))
        return max(0, min(readerToSource[bounded], sourceLength))
    }

    /// Returns the reader range corresponding to one zero-based source line.
    /// Hidden leading syntax therefore maps to the first visible content on the line.
    func readerRange(forSourceLine lineNumber: Int) -> NSRange? {
        guard lineNumber >= 0, lineNumber < sourceLineStarts.count else { return nil }

        let sourceStart = sourceLineStarts[lineNumber]
        let sourceEnd: Int
        if lineNumber + 1 < sourceLineStarts.count {
            let nextLineStart = sourceLineStarts[lineNumber + 1]
            sourceEnd = nextLineStart > sourceStart ? nextLineStart - 1 : nextLineStart
        } else {
            sourceEnd = sourceLength
        }

        let readerStart = readerOffset(forSourceOffset: sourceStart)
        let readerEnd = readerOffset(forSourceOffset: max(sourceStart, sourceEnd))
        return NSRange(
            location: min(readerStart, readerEnd),
            length: abs(readerEnd - readerStart)
        )
    }

    /// Maps a reader range to the source range an edit of it must replace,
    /// computed from the characters at both ends rather than from boundaries.
    /// Hidden syntax strictly inside the range is part of the result; hidden
    /// syntax at either boundary is not. Returns nil when either end character
    /// is not mapped one-to-one or a substituted construct (list marker, image,
    /// front matter, thematic break, raw HTML) lies inside the range, and for
    /// an insertion point strictly inside such a construct's glyphs, where no
    /// source position corresponds to it.
    func sourceRange(forReaderRange readerRange: NSRange) -> NSRange? {
        guard readerRange.location >= 0,
              NSMaxRange(readerRange) <= readerLength else { return nil }
        guard readerRange.length > 0 else {
            if let index = visibleRecordIndex(containingReaderOffset: readerRange.location),
               !records[index].isOneToOne,
               records[index].readerRange.location < readerRange.location {
                return nil
            }
            return NSRange(
                location: sourceInsertionOffset(forReaderOffset: readerRange.location),
                length: 0
            )
        }

        guard let firstIndex = visibleRecordIndex(containingReaderOffset: readerRange.location),
              let lastIndex = visibleRecordIndex(containingReaderOffset: NSMaxRange(readerRange) - 1) else {
            return nil
        }
        let first = records[firstIndex]
        let last = records[lastIndex]
        guard first.isOneToOne, last.isOneToOne else { return nil }
        for index in firstIndex...lastIndex
        where records[index].readerRange.length > 0 && !records[index].isOneToOne {
            return nil
        }

        let sourceStart = first.sourceRange.location
            + (readerRange.location - first.readerRange.location)
        let sourceEnd = last.sourceRange.location
            + (NSMaxRange(readerRange) - 1 - last.readerRange.location) + 1
        guard sourceEnd >= sourceStart else { return nil }
        return NSRange(location: sourceStart, length: sourceEnd - sourceStart)
    }

    /// The source range a deletion of `readerRange` removes. Where every
    /// character maps one-to-one this is `sourceRange(forReaderRange:)`. A
    /// record that is not one-to-one at either end (a list marker, a
    /// thematic break, an image, the front matter) has no source character
    /// per reader character, so the deletion takes its whole source range:
    /// deleting into a bullet removes `- `, deleting into a rendered image
    /// removes the image. Returns nil for an empty or invalid range, or when
    /// an end character has no record.
    func sourceRange(forDeletionOf readerRange: NSRange) -> NSRange? {
        guard readerRange.length > 0,
              readerRange.location >= 0,
              NSMaxRange(readerRange) <= readerLength else { return nil }
        guard let firstIndex = visibleRecordIndex(containingReaderOffset: readerRange.location),
              let lastIndex = visibleRecordIndex(containingReaderOffset: NSMaxRange(readerRange) - 1) else {
            return nil
        }
        let first = records[firstIndex]
        let last = records[lastIndex]
        let sourceStart = first.isOneToOne
            ? first.sourceRange.location + (readerRange.location - first.readerRange.location)
            : first.sourceRange.location
        let sourceEnd = last.isOneToOne
            ? last.sourceRange.location + (NSMaxRange(readerRange) - last.readerRange.location)
            : NSMaxRange(last.sourceRange)
        guard sourceEnd >= sourceStart else { return nil }
        return NSRange(location: sourceStart, length: sourceEnd - sourceStart)
    }

    /// The source boundary where an insertion point at a reader boundary lands.
    /// The point sticks to the visible character it sits next to: it stays
    /// before a hidden closing delimiter, moves past a hidden opening
    /// delimiter, and moves past hidden block syntax (`# `, `> `, fences) so
    /// typing at the visual start of a heading or quote line stays inside it.
    func sourceInsertionOffset(forReaderOffset readerOffset: Int) -> Int {
        let offset = max(0, min(readerOffset, readerLength))
        guard !records.isEmpty else { return sourceOffset(forReaderOffset: offset) }

        var index = lowerBound(readerLocation: offset)
        var source: Int?
        if index > 0 {
            let previous = records[index - 1]
            if previous.readerRange.length > 0, NSMaxRange(previous.readerRange) == offset {
                source = NSMaxRange(previous.sourceRange)
            } else if previous.readerRange.length > 0, NSMaxRange(previous.readerRange) > offset {
                // Inside a visible record.
                return previous.isOneToOne
                    ? previous.sourceRange.location + (offset - previous.readerRange.location)
                    : sourceOffset(forReaderOffset: offset)
            }
        }

        while index < records.count,
              records[index].readerRange.location == offset,
              records[index].readerRange.length == 0 {
            let hidden = records[index]
            if source == nil {
                source = hidden.sourceRange.location
            }
            if hidden.isInlineSyntax {
                if hidden.isOpeningDelimiter {
                    source = NSMaxRange(hidden.sourceRange)
                } else {
                    break
                }
            } else {
                source = NSMaxRange(hidden.sourceRange)
            }
            index += 1
        }

        if let source { return max(0, min(source, sourceLength)) }
        if index < records.count, records[index].readerRange.location == offset {
            return records[index].sourceRange.location
        }
        return sourceOffset(forReaderOffset: offset)
    }

    /// Index of the first record whose reader location is at or past `location`.
    private func lowerBound(readerLocation location: Int) -> Int {
        var low = 0
        var high = records.count
        while low < high {
            let middle = (low + high) / 2
            if records[middle].readerRange.location < location {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    private func visibleRecordIndex(containingReaderOffset offset: Int) -> Int? {
        var index = lowerBound(readerLocation: offset + 1)
        while index > 0 {
            index -= 1
            let record = records[index]
            guard record.readerRange.length > 0 else { continue }
            return NSLocationInRange(offset, record.readerRange) ? index : nil
        }
        return nil
    }
}

struct ReaderPresentation {
    let attributedString: NSAttributedString
    let offsetMap: ReaderOffsetMap
    /// The attributes of the empty line after a final newline when typing
    /// there starts a paragraph below a heading or thematic break. TextKit
    /// would size that line and its caret like the block above it.
    var emptyLastLineAttributes: [NSAttributedString.Key: Any]?

    /// - Parameter revealedSourceRanges: source ranges whose otherwise hidden
    ///   syntax is emitted one-to-one, Typora-style, around the text cursor.
    static func build(
        text: String,
        sourceMap: MarkdownSourceMap,
        theme: ReaderTheme = .default,
        baseURL: URL? = nil,
        revealedSourceRanges: [NSRange] = []
    ) -> ReaderPresentation {
        Builder(
            text: text,
            sourceMap: sourceMap,
            theme: theme,
            baseURL: baseURL,
            revealedSourceRanges: revealedSourceRanges
        ).build()
    }
}

private struct ReaderSemanticContext {
    var blockKind: MarkdownSourceMap.Kind?
    var blockRange: NSRange?
    var inlineKinds: [MarkdownSourceMap.Kind]
    var linkRange: NSRange?
    var imageRange: NSRange?
    var listDepth: Int
    var listItemRange: NSRange?
    /// The innermost paragraph holding the offset, so its soft-broken source
    /// lines read as one paragraph.
    var paragraphRange: NSRange?
    /// Whether the offset's source line opens and closes that paragraph; only
    /// the paragraph's edges carry its spacing.
    var paragraphEdges: (isFirst: Bool, isLast: Bool)?
    /// A paragraph after the first in its list item: it has no marker, so its
    /// first line hangs with the rest.
    var listContinuation: Bool
    var quoteDepth: Int

    static var empty: ReaderSemanticContext {
        ReaderSemanticContext(
            blockKind: nil,
            blockRange: nil,
            inlineKinds: [],
            linkRange: nil,
            imageRange: nil,
            listDepth: 0,
            listItemRange: nil,
            paragraphRange: nil,
            paragraphEdges: nil,
            listContinuation: false,
            quoteDepth: 0
        )
    }
}

private final class ReaderPresentationBuilder {
    /// Body text line height, as a multiple of the font's own.
    static let bodyLineHeightMultiple: CGFloat = 1.65

    let text: NSString
    let sourceMap: MarkdownSourceMap
    let theme: ReaderTheme
    let baseURL: URL?
    let revealedSourceRanges: [NSRange]

    var output = NSMutableAttributedString()
    var records: [ReaderOffsetMap.Record] = []
    var sourceToReader: [Int]
    var readerToSource: [Int] = [0]
    var skipNewlineAt: Int?
    var sourceLineStarts: [Int] = [0]
    var handledImageRanges: [NSRange] = []
    var handledRawBlockRanges: [NSRange] = []
    /// Reader offsets of the lone newlines that stand for empty source lines,
    /// sized after emission by `absorbSpacingIntoBlankLines`.
    private var blankLineReaderOffsets: [Int] = []
    private var listMarkers: [(range: NSRange, revealed: Bool, item: NSRange?)] = []
    /// Fonts and paragraph styles repeat across thousands of runs; creating
    /// them per run (italic goes through a descriptor lookup) dominated the
    /// build time, which now runs on every keystroke in formatted mode.
    private var fontCache: [String: NSFont] = [:]
    private var paragraphStyleCache: [String: NSParagraphStyle] = [:]

    init(
        text: String,
        sourceMap: MarkdownSourceMap,
        theme: ReaderTheme,
        baseURL: URL?,
        revealedSourceRanges: [NSRange] = []
    ) {
        self.text = text as NSString
        self.sourceMap = sourceMap
        self.theme = theme
        self.baseURL = baseURL
        self.revealedSourceRanges = revealedSourceRanges
        self.sourceToReader = Array(repeating: -1, count: self.text.length + 1)

        for index in 0..<self.text.length where self.text.character(at: index) == 0x0A {
            sourceLineStarts.append(index + 1)
        }
    }

    func build() -> ReaderPresentation {
        let fullRange = NSRange(location: 0, length: text.length)
        for run in sourceMap.runs(in: fullRange) {
            emit(run)
        }
        absorbSpacingIntoBlankLines()

        // The source map covers the complete source. This fill is defensive for
        // zero-width boundaries and makes the forward lookup total even if a
        // future parser extension introduces a gap.
        var nextReaderOffset = output.length
        for index in stride(from: sourceToReader.count - 1, through: 0, by: -1) {
            if sourceToReader[index] < 0 {
                sourceToReader[index] = nextReaderOffset
            } else {
                nextReaderOffset = sourceToReader[index]
            }
        }
        // After the fill: a widened item reaches its end through the map.
        fitListMarkersToGutter()

        return ReaderPresentation(
            attributedString: output,
            offsetMap: ReaderOffsetMap(
                records: records,
                sourceToReader: sourceToReader,
                readerToSource: readerToSource,
                sourceLineStarts: sourceLineStarts,
                sourceLength: text.length,
                readerLength: output.length
            ),
            emptyLastLineAttributes: emptyLastLineAttributes()
        )
    }

    private func emptyLastLineAttributes() -> [NSAttributedString.Key: Any]? {
        let string = output.string as NSString
        guard string.length > 0, string.character(at: string.length - 1) == 0x0A else { return nil }
        let lastLine = string.paragraphRange(for: NSRange(location: string.length - 1, length: 0)).location
        guard output.attribute(.readerHeadingLevel, at: lastLine, effectiveRange: nil) != nil
            || output.attribute(.readerThematicBreak, at: lastLine, effectiveRange: nil) != nil else { return nil }
        return attributes(for: .paragraph, context: .empty)
    }

    private func emit(_ run: MarkdownSourceMap.Run) {
        if handledImageRanges.contains(where: {
            $0.location <= run.range.location
                && NSMaxRange(run.range) <= NSMaxRange($0)
        }) {
            return
        }
        if handledRawBlockRanges.contains(where: {
            $0.location <= run.range.location
                && NSMaxRange(run.range) <= NSMaxRange($0)
        }) {
            return
        }

        var range = run.range

        if let skipNewlineAt,
           range.location <= skipNewlineAt,
           NSMaxRange(range) > skipNewlineAt,
           let newlineLength = newlineLength(at: skipNewlineAt),
           newlineLength > 0 {
                let omittedRange = NSRange(location: skipNewlineAt, length: newlineLength)
                markOmitted(
                    omittedRange,
                    kind: .codeBlock(fenced: true),
                    role: .syntax
                )
                range = NSRange(
                    location: skipNewlineAt + newlineLength,
                    length: NSMaxRange(range) - skipNewlineAt - newlineLength
                )
                self.skipNewlineAt = nil
        }

        guard range.length > 0 else { return }
        let adjustedRun = MarkdownSourceMap.Run(
            range: range,
            kind: run.kind,
            role: run.role
        )
        let context = context(at: range.location)

        switch adjustedRun.role {
        case .content:
            emitContent(adjustedRun, context: context)
        case .syntax:
            emitSyntax(adjustedRun, context: context)
        }
    }

    private func emitContent(
        _ run: MarkdownSourceMap.Run,
        context: ReaderSemanticContext
    ) {
        let rawText = text.substring(with: run.range)

        if case .codeBlock = context.blockKind {
            // Revealed fence lines sit above and below the content and take
            // the block's edge spacing, so the content stops being an edge.
            let fences = revealedFences(in: context)
            appendBlockText(
                rawText,
                sourceRange: run.range,
                kind: run.kind,
                role: run.role,
                context: context,
                edgeLines: (!fences.opening, !fences.closing)
            )
            return
        }

        if case .table = context.blockKind {
            emitRawBlockIfNeeded(context: context)
            return
        }
        if case .htmlBlock = context.blockKind {
            emitRawBlockIfNeeded(context: context)
            return
        }

        if isRawKind(run.kind) || context.blockKind.map(isRawKind) == true {
            appendBlockText(
                rawText,
                sourceRange: run.range,
                kind: run.kind,
                role: run.role,
                context: context,
                raw: true
            )
            return
        }

        switch run.kind {
        case .softBreak:
            append(
                " ",
                sourceRange: run.range,
                kind: run.kind,
                role: run.role,
                attributes: attributes(for: run.kind, context: context)
            )
        case .lineBreak:
            append(
                "\n",
                sourceRange: run.range,
                kind: run.kind,
                role: run.role,
                attributes: attributes(for: run.kind, context: context)
            )
        default:
            let isCodeSpan = context.inlineKinds.contains(.codeSpan)
            if isCodeSpan {
                padBeforeCodeSpan()
            }
            appendContentText(
                rawText,
                sourceRange: run.range,
                kind: run.kind,
                role: run.role,
                context: context
            )
            if isCodeSpan {
                padAfterCodeSpan()
            }
        }
    }

    /// Inline code capsules need room on both sides. Kerning the neighbouring
    /// characters adds that room without adding characters, so the offset map
    /// stays intact.
    private var codeSpanPadding: CGFloat { theme.bodyFontSize * 0.3 }

    private func padBeforeCodeSpan() {
        guard output.length > 0 else { return }
        let previous = NSRange(location: output.length - 1, length: 1)
        let previousCharacter = (output.string as NSString).character(at: previous.location)
        guard previousCharacter != 0x0A,
              output.attribute(.readerCodeSpan, at: previous.location, effectiveRange: nil) == nil else { return }
        output.addAttribute(.kern, value: codeSpanPadding, range: previous)
    }

    private func padAfterCodeSpan() {
        guard output.length > 0 else { return }
        let last = NSRange(location: output.length - 1, length: 1)
        let lastCharacter = (output.string as NSString).character(at: last.location)
        guard lastCharacter != 0x0A else { return }
        output.addAttribute(.kern, value: codeSpanPadding, range: last)
    }

    private func appendContentText(
        _ string: String,
        sourceRange: NSRange,
        kind: MarkdownSourceMap.Kind,
        role: MarkdownSourceMap.Role,
        context: ReaderSemanticContext
    ) {
        let source = string as NSString
        var localStart = 0

        while localStart < source.length {
            let remaining = NSRange(location: localStart, length: source.length - localStart)
            let newline = source.range(of: "\n", options: [], range: remaining)
            let localEnd = newline.location == NSNotFound
                ? source.length
                : NSMaxRange(newline)
            var localRange = NSRange(location: localStart, length: localEnd - localStart)
            localStart = localEnd
            let atLineStart = isAtLineStart(sourceRange.location + localRange.location, inQuote: context.quoteDepth > 0)

            // A source line's indentation (a nested item's, a continuation
            // line's) is layout in Markdown; the paragraph indents carry it here.
            var indent = 0
            while atLineStart, indent < localRange.length,
                  [0x20, 0x09].contains(source.character(at: localRange.location + indent)) {
                indent += 1
            }
            if indent > 0 {
                markOmitted(
                    NSRange(location: sourceRange.location + localRange.location, length: indent),
                    kind: kind,
                    role: .syntax
                )
                localRange.location += indent
                localRange.length -= indent
            }
            guard localRange.length > 0 else { continue }

            let absoluteRange = NSRange(
                location: sourceRange.location + localRange.location,
                length: localRange.length
            )
            let lineContext = self.context(at: absoluteRange.location)
            let line = source.substring(with: localRange)
            let isBlankLine = line == "\n"
                && (lineContext.blockKind == nil || isListItem(lineContext.blockKind) || lineContext.listDepth > 0)
                && atLineStart
            if isBlankLine {
                blankLineReaderOffsets.append(output.length)
            }
            append(
                line,
                sourceRange: absoluteRange,
                kind: kind,
                role: role,
                attributes: attributes(
                    for: kind,
                    context: lineContext,
                    blankLine: isBlankLine
                )
            )
        }
    }

    private func emitRawBlockIfNeeded(context: ReaderSemanticContext) {
        guard let blockRange = context.blockRange,
              !handledRawBlockRanges.contains(blockRange) else { return }
        appendBlockText(
            text.substring(with: blockRange),
            sourceRange: blockRange,
            kind: context.blockKind ?? .text,
            role: .content,
            context: context,
            raw: true
        )
        handledRawBlockRanges.append(blockRange)
    }

    private func emitSyntax(
        _ run: MarkdownSourceMap.Run,
        context: ReaderSemanticContext
    ) {
        switch run.kind {
        case let .listItem(ordered, taskState):
            if isRevealed(run.range) {
                let start = output.length
                emitHiddenSyntax(run, context: context)
                listMarkers.append((NSRange(location: start, length: output.length - start), true, context.listItemRange))
                return
            }
            let start = output.length
            append(
                listMarker(for: run.range, ordered: ordered, taskState: taskState),
                sourceRange: run.range,
                kind: run.kind,
                role: run.role,
                attributes: attributes(for: run.kind, context: context),
                isSubstitution: true
            )
            listMarkers.append((NSRange(location: start, length: output.length - start), false, context.listItemRange))
        case .thematicBreak:
            append(
                "\u{200B}",
                sourceRange: run.range,
                kind: run.kind,
                role: run.role,
                attributes: attributes(for: run.kind, context: context, thematicBreak: true),
                isSubstitution: true
            )
        case .frontMatter:
            emitFrontMatter(run.range)
        case .image:
            if let imageRange = context.imageRange,
               let image = localImage(for: imageRange) {
                emitImage(image, sourceRange: imageRange)
                handledImageRanges.append(imageRange)
            } else {
                emitHiddenSyntax(run, context: context)
            }
        case .htmlBlock:
            if case .htmlBlock = context.blockKind {
                emitRawBlockIfNeeded(context: context)
            } else {
                appendBlockText(
                    text.substring(with: run.range),
                    sourceRange: run.range,
                    kind: run.kind,
                    role: run.role,
                    context: context,
                    raw: true
                )
            }
        case .inlineHTML:
            if case .htmlBlock = context.blockKind {
                emitRawBlockIfNeeded(context: context)
            } else {
                append(
                    text.substring(with: run.range),
                    sourceRange: run.range,
                    kind: run.kind,
                    role: run.role,
                    attributes: attributes(for: run.kind, context: context, raw: true),
                    isSubstitution: true
                )
            }
        case .codeBlock(fenced: true):
            if isRevealed(run.range) {
                emitRevealedFence(run, context: context)
                return
            }
            markOmitted(run.range, kind: run.kind, role: run.role)
            if let newlineLength = newlineLength(at: NSMaxRange(run.range)), newlineLength > 0 {
                skipNewlineAt = NSMaxRange(run.range)
            }
        default:
            emitHiddenSyntax(run, context: context)
        }
    }

    private func isRevealed(_ range: NSRange) -> Bool {
        revealedSourceRanges.contains { revealed in
            revealed.location <= range.location && NSMaxRange(range) <= NSMaxRange(revealed)
        }
    }

    /// A fence line shown in place, dimmed, in the block's monospaced style.
    /// It keeps its newline (the run after it is not trimmed), so it stands on
    /// its own line and carries the block's edge spacing: the opening fence
    /// the space before the block, the closing fence the space after it.
    private func emitRevealedFence(
        _ run: MarkdownSourceMap.Run,
        context: ReaderSemanticContext
    ) {
        let isOpening = fencedBlock(touching: run.range)?.openingFence == run.range
        var attributes = attributes(
            for: run.kind,
            context: context,
            blockLine: (isOpening, !isOpening)
        )
        attributes[.foregroundColor] = theme.secondaryColor
        append(
            text.substring(with: run.range),
            sourceRange: run.range,
            kind: run.kind,
            role: run.role,
            attributes: attributes
        )
    }

    /// The fence syntax runs of the fenced block whose span touches `range`.
    private func fencedBlock(
        touching range: NSRange
    ) -> (openingFence: NSRange, closingFence: NSRange?)? {
        guard let span = innermostContentSpan(
            kind: .codeBlock(fenced: true),
            touching: range,
            in: sourceMap.span
        ) else { return nil }
        let fences = span.children
            .filter { $0.role == .syntax && $0.kind == .codeBlock(fenced: true) }
            .map(\.range)
        guard let opening = fences.first else { return nil }
        return (opening, fences.count > 1 ? fences.last : nil)
    }

    /// Which fences of the code block around `context` are shown. Cheap when
    /// nothing in the block is revealed, which is the case for every keystroke
    /// outside it.
    private func revealedFences(
        in context: ReaderSemanticContext
    ) -> (opening: Bool, closing: Bool) {
        guard let blockRange = context.blockRange,
              revealedSourceRanges.contains(where: { NSIntersectionRange(blockRange, $0).length > 0 }),
              let fences = fencedBlock(touching: blockRange) else {
            return (false, false)
        }
        return (
            isRevealed(fences.openingFence),
            fences.closingFence.map(isRevealed) ?? false
        )
    }

    /// Syntax the reader normally hides. Inside the revealed range it is emitted
    /// one-to-one in the surrounding style, dimmed, so it can be edited in place.
    private func emitHiddenSyntax(
        _ run: MarkdownSourceMap.Run,
        context: ReaderSemanticContext
    ) {
        if isRevealed(run.range) {
            var attributes = attributes(for: run.kind, context: context)
            attributes[.foregroundColor] = theme.secondaryColor
            attributes[.link] = nil
            attributes[.strikethroughStyle] = nil
            append(
                text.substring(with: run.range),
                sourceRange: run.range,
                kind: run.kind,
                role: run.role,
                attributes: attributes
            )
            return
        }
        markOmitted(
            run.range,
            kind: run.kind,
            role: run.role,
            isOpeningDelimiter: isOpeningDelimiter(run)
        )
    }

    /// Whether hidden inline syntax opens its construct. Delimiters sit at the
    /// start of their span (`**`, `[`, `<`) or, for code spans, just before it.
    private func isOpeningDelimiter(_ run: MarkdownSourceMap.Run) -> Bool {
        switch run.kind {
        case .emphasis, .strong, .strikethrough, .codeSpan, .link, .image, .autolink, .inlineHTML:
            break
        default:
            return false
        }
        guard let span = innermostContentSpan(kind: run.kind, touching: run.range, in: sourceMap.span) else {
            return false
        }
        return run.range.location <= span.range.location
    }

    private func innermostContentSpan(
        kind: MarkdownSourceMap.Kind,
        touching range: NSRange,
        in span: MarkdownSourceMap.Span
    ) -> MarkdownSourceMap.Span? {
        let touches = span.range.location <= NSMaxRange(range)
            && range.location <= NSMaxRange(span.range)
        guard touches else { return nil }
        for child in span.children {
            if let found = innermostContentSpan(kind: kind, touching: range, in: child) {
                return found
            }
        }
        return span.role == .content && span.kind == kind ? span : nil
    }

    /// Lands each item's first line on its head indent. A revealed marker's
    /// last character is kerned out to the gutter (a substituted marker's tab
    /// does that on its own); a marker too wide for the gutter widens the
    /// item's head indent instead, so wrapped lines still start with the text;
    /// the rest of the item (later paragraphs, panels, nested lists) shifts with it.
    private func fitListMarkersToGutter() {
        let gutter = theme.bodyFontSize * 2
        let minimumGap = theme.bodyFontSize * 0.4
        let string = output.string as NSString
        for (range, revealed, item) in listMarkers where range.length > 0 {
            let glyphs = revealed ? range : NSRange(location: range.location, length: range.length - 1)
            let width = output.attributedSubstring(from: glyphs).size().width
            if revealed, width < gutter {
                output.addAttribute(.kern, value: gutter - width, range: NSRange(location: NSMaxRange(range) - 1, length: 1))
                continue
            }
            let needed = revealed ? width : width + minimumGap
            guard needed > gutter,
                  let style = output.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            else { continue }
            let indent = style.firstLineHeadIndent + needed
            let delta = indent - style.headIndent
            let markerParagraph = string.paragraphRange(for: range)
            adjustParagraphStyles(in: markerParagraph) {
                $0.headIndent = indent
                $0.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            }
            guard let item else { continue }
            let itemEnd = min(output.length, sourceToReader[min(NSMaxRange(item), text.length)])
            guard itemEnd > NSMaxRange(markerParagraph) else { continue }
            adjustParagraphStyles(in: NSRange(
                location: NSMaxRange(markerParagraph),
                length: itemEnd - NSMaxRange(markerParagraph)
            )) {
                $0.headIndent += delta
                $0.firstLineHeadIndent += delta
                $0.tabStops = $0.tabStops.map {
                    NSTextTab(textAlignment: $0.alignment, location: $0.location + delta, options: $0.options)
                }
            }
        }
    }

    private func listMarker(
        for range: NSRange,
        ordered: Bool,
        taskState: MarkdownSourceMap.TaskState?
    ) -> String {
        let source = text.substring(with: range)
        var marker = source
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if ordered {
            var end = marker.startIndex
            while end < marker.endIndex,
                  marker[end].isNumber {
                end = marker.index(after: end)
            }
            if end < marker.endIndex,
               marker[end] == "." || marker[end] == ")" {
                marker = String(marker[...end])
            } else {
                marker = "1."
            }
        } else {
            marker = "•"
        }

        if let taskState {
            let box = taskState == .checked ? "☑" : "☐"
            if ordered {
                marker += " " + box
            } else {
                marker = box
            }
        }
        // The tab lands the text on the item's head indent, so the first line
        // starts where its wrapped lines do.
        return marker + "\t"
    }

    private func append(
        _ string: String,
        sourceRange: NSRange,
        kind: MarkdownSourceMap.Kind,
        role: MarkdownSourceMap.Role,
        attributes: [NSAttributedString.Key: Any],
        isSubstitution: Bool = false
    ) {
        append(
            NSAttributedString(string: string, attributes: attributes),
            sourceRange: sourceRange,
            kind: kind,
            role: role,
            isSubstitution: isSubstitution
        )
    }

    private func append(
        _ attributedString: NSAttributedString,
        sourceRange: NSRange,
        kind: MarkdownSourceMap.Kind,
        role: MarkdownSourceMap.Role,
        isSubstitution: Bool = false
    ) {
        let readerStart = output.length
        output.append(attributedString)
        let readerLength = attributedString.length
        let sourceEnd = NSMaxRange(sourceRange)

        guard sourceRange.location >= 0,
              sourceEnd <= text.length else { return }

        if sourceRange.length == readerLength {
            for offset in 0..<sourceRange.length {
                sourceToReader[sourceRange.location + offset] = readerStart + offset
            }
        } else {
            for offset in 0..<sourceRange.length {
                sourceToReader[sourceRange.location + offset] = readerStart
            }
        }
        sourceToReader[sourceEnd] = readerStart + readerLength

        if readerLength > 0 {
            if sourceRange.length == readerLength {
                for offset in 1...readerLength {
                    readerToSource.append(sourceRange.location + offset)
                }
            } else {
                if readerLength > 1 {
                    for _ in 0..<(readerLength - 1) {
                        readerToSource.append(sourceRange.location)
                    }
                }
                readerToSource.append(sourceEnd)
            }
        }

        records.append(ReaderOffsetMap.Record(
            sourceRange: sourceRange,
            readerRange: NSRange(location: readerStart, length: readerLength),
            kind: kind,
            role: role,
            isSubstitution: isSubstitution
        ))
    }

    /// Length of a line's container prefix: `quotes` quote markers, each
    /// with up to three spaces before it and one optional space after, and
    /// up to `indent` columns of indentation between them.
    private func containerPrefixLength(in line: NSString, from start: Int, to end: Int, quotes: Int, indent: Int) -> Int {
        var index = start, quotesLeft = quotes, indentLeft = indent
        while index < end {
            if quotesLeft > 0 {
                var marker = index
                while marker < end, marker - index < 3, isBlank(line.character(at: marker)) { marker += 1 }
                if marker < end, line.character(at: marker) == 0x3E {
                    indentLeft = max(0, indentLeft - (marker - index))
                    quotesLeft -= 1
                    index = marker + 1
                    if index < end, isBlank(line.character(at: index)) { index += 1 }
                    continue
                }
            }
            guard indentLeft > 0, isBlank(line.character(at: index)) else { break }
            indentLeft -= 1
            index += 1
        }
        return index - start
    }

    /// Whether only a container prefix (indentation, and `>` markers inside
    /// a quote) precedes `location` on its source line.
    private func isAtLineStart(_ location: Int, inQuote: Bool) -> Bool {
        var index = location
        while index > 0 {
            let character = text.character(at: index - 1)
            if character == 0x0A { return true }
            guard isBlank(character) || inQuote && character == 0x3E else { return false }
            index -= 1
        }
        return true
    }

    private func isBlank(_ character: unichar) -> Bool {
        character == 0x20 || character == 0x09
    }

    private func appendBlockText(
        _ string: String,
        sourceRange: NSRange,
        kind: MarkdownSourceMap.Kind,
        role: MarkdownSourceMap.Role,
        context: ReaderSemanticContext,
        raw: Bool = false,
        edgeLines: (first: Bool, last: Bool) = (true, true)
    ) {
        // A block inside a list item or quote repeats the container's prefix
        // on every source line: one `>` per quote level plus indentation up
        // to the block's own column. That is layout, not text.
        var containerIndent = 0
        if let block = context.blockRange {
            let lineStart = text.lineRange(for: NSRange(location: block.location, length: 0)).location
            var quoteWidth = 0, quotes = 0, index = lineStart
            while index < block.location {
                if quotes < context.quoteDepth, text.character(at: index) == 0x3E {
                    quotes += 1
                    quoteWidth += 1
                    if index + 1 < block.location, isBlank(text.character(at: index + 1)) {
                        quoteWidth += 1
                        index += 1
                    }
                }
                index += 1
            }
            containerIndent = block.location - lineStart - quoteWidth
        }

        let source = string as NSString
        var lines: [(indent: NSRange, text: NSRange)] = []
        var localStart = 0
        while localStart < source.length {
            let remaining = NSRange(location: localStart, length: source.length - localStart)
            let newline = source.range(of: "\n", options: [], range: remaining)
            let localEnd = newline.location == NSNotFound ? source.length : NSMaxRange(newline)
            let lineStart = sourceRange.location + localStart
            var indent = 0
            if lineStart == 0 || text.character(at: lineStart - 1) == 0x0A {
                indent = containerPrefixLength(
                    in: source,
                    from: localStart,
                    to: localEnd,
                    quotes: context.quoteDepth,
                    indent: containerIndent
                )
            }
            lines.append((
                NSRange(location: lineStart, length: indent),
                NSRange(location: lineStart + indent, length: localEnd - localStart - indent)
            ))
            localStart = localEnd
        }
        let lastText = lines.lastIndex { $0.text.length > 0 }

        for (index, line) in lines.enumerated() {
            if line.indent.length > 0 {
                markOmitted(line.indent, kind: kind, role: .syntax)
            }
            guard line.text.length > 0 else { continue }
            let atFirstLine = index == 0 && edgeLines.first
            let atLastLine = index == lastText && edgeLines.last
            append(
                text.substring(with: line.text),
                sourceRange: line.text,
                kind: kind,
                role: role,
                attributes: attributes(
                    for: kind,
                    context: context,
                    raw: raw,
                    blockLine: (atFirstLine, atLastLine)
                )
            )
        }
    }

    private func emitFrontMatter(_ sourceRange: NSRange) {
        guard let frontMatter = MarkdownFrontMatter.extract(
            from: text.substring(with: sourceRange)
        ) else {
            append(
                text.substring(with: sourceRange),
                sourceRange: sourceRange,
                kind: .frontMatter,
                role: .syntax,
                attributes: attributes(
                    for: .frontMatter,
                    context: ReaderSemanticContext.empty,
                    raw: true
                ),
                isSubstitution: true
            )
            return
        }

        let rows = MarkdownFrontMatter.rows(from: frontMatter.value)
        let keyFont = makeFont(
            size: theme.bodyFontSize * 0.875,
            weight: .regular,
            italic: false,
            monospaced: true
        )
        let valueFont = makeFont(
            size: theme.bodyFontSize,
            weight: .regular,
            italic: false,
            monospaced: false
        )
        let keyWidth = rows.map { row in
            (row.key as NSString).size(withAttributes: [.font: keyFont]).width
        }.max() ?? 0
        let tabLocation = min(
            max(theme.bodyFontSize * 7, keyWidth + theme.bodyFontSize),
            theme.maxContentWidth * 0.5
        )
        let paragraphStyle = frontMatterParagraphStyle(tabLocation: tabLocation)
        let keyAttributes: [NSAttributedString.Key: Any] = [
            .font: keyFont,
            .foregroundColor: theme.secondaryColor,
            .paragraphStyle: paragraphStyle,
            .ligature: 0,
            .readerFrontMatter: true,
        ]
        let valueAttributes: [NSAttributedString.Key: Any] = [
            .font: valueFont,
            .foregroundColor: theme.bodyColor,
            .paragraphStyle: paragraphStyle,
            .ligature: 0,
            .readerFrontMatter: true,
        ]

        let rendered = NSMutableAttributedString()
        for (index, row) in rows.enumerated() {
            if index > 0 {
                rendered.append(NSAttributedString(string: "\n", attributes: valueAttributes))
            }
            if !row.key.isEmpty {
                rendered.append(NSAttributedString(string: row.key, attributes: keyAttributes))
                rendered.append(NSAttributedString(string: "\t", attributes: valueAttributes))
            }
            let firstValue = row.valueLines.first ?? ""
            rendered.append(NSAttributedString(string: firstValue, attributes: valueAttributes))
            for continuation in row.valueLines.dropFirst() {
                rendered.append(NSAttributedString(string: "\n\t", attributes: valueAttributes))
                rendered.append(NSAttributedString(string: continuation, attributes: valueAttributes))
            }
        }
        if rendered.length > 0 {
            rendered.append(NSAttributedString(string: "\n", attributes: valueAttributes))
        }

        append(
            rendered,
            sourceRange: sourceRange,
            kind: .frontMatter,
            role: .syntax,
            isSubstitution: true
        )
    }

    private func emitImage(_ image: NSImage, sourceRange: NSRange) {
        let imageAttachment = ReaderImageAttachment(image: roundedImage(image, radius: 6))
        let imageParagraph = NSMutableParagraphStyle()
        imageParagraph.alignment = .center
        imageParagraph.lineHeightMultiple = 1
        imageParagraph.paragraphSpacingBefore = theme.bodyFontSize * 0.75
        imageParagraph.paragraphSpacing = theme.bodyFontSize * 0.25

        let rendered = NSMutableAttributedString()
        let attachmentString = NSAttributedString(attachment: imageAttachment)
        rendered.append(attachmentString)
        rendered.addAttributes([
            .font: makeFont(
                size: theme.bodyFontSize,
                weight: .regular,
                italic: false,
                monospaced: false
            ),
            .paragraphStyle: imageParagraph,
            .ligature: 0,
        ], range: NSRange(location: 0, length: rendered.length))

        let source = text.substring(with: sourceRange)
        let altText = imageAltText(in: source)
        if !altText.isEmpty {
            let altParagraph = imageParagraph.mutableCopy() as! NSMutableParagraphStyle
            altParagraph.paragraphSpacingBefore = 0
            altParagraph.paragraphSpacing = theme.bodyFontSize * 0.75
            rendered.append(NSAttributedString(string: "\n\(altText)", attributes: [
                .font: makeFont(
                    size: theme.bodyFontSize * 0.875,
                    weight: .regular,
                    italic: true,
                    monospaced: false
                ),
                .foregroundColor: theme.secondaryColor,
                .paragraphStyle: altParagraph,
                .ligature: 0,
            ]))
        }
        rendered.append(NSAttributedString(string: "\n", attributes: [
            .font: makeFont(
                size: theme.bodyFontSize,
                weight: .regular,
                italic: false,
                monospaced: false
            ),
            .paragraphStyle: imageParagraph,
            .ligature: 0,
        ]))

        append(
            rendered,
            sourceRange: sourceRange,
            kind: .image,
            role: .content,
            isSubstitution: true
        )
    }

    private func imageAltText(in source: String) -> String {
        guard let opening = source.firstIndex(of: "["),
              let closing = source[opening...].firstIndex(of: "]"),
              opening < closing else { return "" }
        return String(source[source.index(after: opening)..<closing])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func localImage(for sourceRange: NSRange) -> NSImage? {
        guard let destination = linkDestination(for: sourceRange) as? URL,
              destination.isFileURL,
              FileManager.default.fileExists(atPath: destination.path) else {
            return nil
        }
        return NSImage(contentsOf: destination)
    }

    private func roundedImage(_ image: NSImage, radius: CGFloat) -> NSImage {
        let rounded = NSImage(size: image.size)
        rounded.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        let path = NSBezierPath(
            roundedRect: NSRect(origin: .zero, size: image.size),
            xRadius: radius,
            yRadius: radius
        )
        path.addClip()
        image.draw(
            in: NSRect(origin: .zero, size: image.size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        rounded.unlockFocus()
        return rounded
    }

    private func markOmitted(
        _ sourceRange: NSRange,
        kind: MarkdownSourceMap.Kind,
        role: MarkdownSourceMap.Role,
        isOpeningDelimiter: Bool = false
    ) {
        let sourceEnd = NSMaxRange(sourceRange)
        guard sourceRange.location >= 0, sourceEnd <= text.length else { return }
        for offset in sourceRange.location..<sourceEnd {
            sourceToReader[offset] = output.length
        }
        sourceToReader[sourceEnd] = output.length
        records.append(ReaderOffsetMap.Record(
            sourceRange: sourceRange,
            readerRange: NSRange(location: output.length, length: 0),
            kind: kind,
            role: role,
            isSubstitution: false,
            isOpeningDelimiter: isOpeningDelimiter
        ))
    }

    private func newlineLength(at offset: Int) -> Int? {
        guard offset >= 0, offset < text.length else { return nil }
        let first = text.character(at: offset)
        if first == 0x0D {
            return offset + 1 < text.length && text.character(at: offset + 1) == 0x0A ? 2 : 1
        }
        return first == 0x0A ? 1 : nil
    }

    /// An empty line between blocks of one list item is the same gap as one
    /// between top-level blocks.
    private func isListItem(_ kind: MarkdownSourceMap.Kind?) -> Bool {
        if case .listItem = kind { return true }
        return false
    }

    private func isPanelKind(_ kind: MarkdownSourceMap.Kind) -> Bool {
        switch kind {
        case .codeBlock, .table, .htmlBlock:
            return true
        default:
            return false
        }
    }

    private func isRawKind(_ kind: MarkdownSourceMap.Kind) -> Bool {
        switch kind {
        case .table, .htmlBlock, .inlineHTML, .frontMatter:
            return true
        default:
            return false
        }
    }

    private func context(at offset: Int) -> ReaderSemanticContext {
        // Top-level blocks are sorted and do not overlap, so the block holding
        // the offset is found by binary search instead of a walk over them all.
        let root = sourceMap.span
        let blocks = root.children
        var low = 0
        var high = blocks.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(blocks[middle].range) <= offset {
                low = middle + 1
            } else {
                high = middle
            }
        }
        var index = low
        while index < blocks.count, blocks[index].range.location <= offset {
            let block = blocks[index]
            if block.range.length > 0, offset < NSMaxRange(block.range),
               var found = findContext(in: block, at: offset, current: .empty) {
                // A list or quote marker belongs to no paragraph, but it opens
                // the reader line, and TextKit spaces a line by its first
                // character; it takes the edges of the paragraph it introduces.
                let paragraph = found.paragraphRange ?? paragraph(onLineOf: offset, in: block)
                found.paragraphEdges = paragraph.map { paragraphEdges(at: offset, in: $0) }
                return found
            }
            index += 1
        }
        return .empty
    }

    /// The paragraph holding the rest of `offset`'s source line.
    private func paragraph(onLineOf offset: Int, in block: MarkdownSourceMap.Span) -> NSRange? {
        var lineEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: NSRange(location: offset, length: 0))
        func search(_ span: MarkdownSourceMap.Span) -> NSRange? {
            guard span.range.location <= lineEnd, NSMaxRange(span.range) > offset else { return nil }
            if span.role == .content, span.kind == .paragraph {
                return span.range
            }
            return span.children.lazy.compactMap(search).first
        }
        return search(block)
    }

    /// Whether the source line holding `offset` opens and closes `paragraph`.
    /// A paragraph that ends the document with a newline does not close on
    /// its last line: typing on the empty line below continues it, so that
    /// line keeps no gap above it and the caret there sits where the typed
    /// text will appear.
    private func paragraphEdges(at offset: Int, in paragraph: NSRange) -> (isFirst: Bool, isLast: Bool) {
        let end = NSMaxRange(paragraph)
        let lineStart = min(max(offset, paragraph.location), end)
        let lead = NSRange(location: paragraph.location, length: lineStart - paragraph.location)
        let isFirst = text.range(of: "\n", options: [], range: lead).location == NSNotFound
        let nextBreak = text.range(of: "\n", options: [], range: NSRange(location: lineStart, length: end - lineStart))
        var isLast = nextBreak.location == NSNotFound || NSMaxRange(nextBreak) >= end
        if isLast {
            let lineBreak = text.range(of: "\n", options: [], range: NSRange(location: lineStart, length: text.length - lineStart))
            if lineBreak.location != NSNotFound, NSMaxRange(lineBreak) == text.length {
                isLast = false
            }
        }
        return (isFirst, isLast)
    }

    private func findContext(
        in span: MarkdownSourceMap.Span,
        at offset: Int,
        current: ReaderSemanticContext
    ) -> ReaderSemanticContext? {
        let contains = span.range.length > 0
            && offset >= span.range.location
            && offset < NSMaxRange(span.range)
        let childContains = span.children.contains {
            $0.range.length > 0
                && offset >= $0.range.location
                && offset < NSMaxRange($0.range)
        }
        guard contains || childContains else { return nil }

        var next = current
        // Syntax spans carry their parent's kind (a list marker is a listItem span,
        // an image's "!" is an image span). Only content spans define the context.
        if span.role == .content {
            // The outermost block styles its text, except that a code block,
            // table, or HTML block inside a list or quote keeps its own panel.
            if isBlockKind(span.kind),
               next.blockKind == nil || isPanelKind(span.kind) && !(next.blockKind.map(isPanelKind) ?? false) {
                next.blockKind = span.kind
                next.blockRange = span.range
            }
            switch span.kind {
            case .listItem:
                next.listDepth += 1
                next.listItemRange = span.range
                next.listContinuation = false
            case .blockQuote:
                next.quoteDepth += 1
            case .paragraph:
                next.paragraphRange = span.range
                if let item = next.listItemRange, span.range.location > item.location {
                    let lead = NSRange(location: item.location, length: span.range.location - item.location)
                    next.listContinuation = text.range(of: "\n", options: [], range: lead).location != NSNotFound
                }
            case .emphasis, .strong, .strikethrough, .codeSpan:
                if !next.inlineKinds.contains(span.kind) {
                    next.inlineKinds.append(span.kind)
                }
            case .link, .autolink:
                next.inlineKinds.append(span.kind)
                next.linkRange = span.range
            case .image:
                next.inlineKinds.append(span.kind)
                next.imageRange = span.range
            default:
                break
            }
        }

        for child in span.children.reversed() {
            if let result = findContext(in: child, at: offset, current: next) {
                return result
            }
        }
        return next
    }

    private func isBlockKind(_ kind: MarkdownSourceMap.Kind) -> Bool {
        switch kind {
        case .heading, .paragraph, .blockQuote, .listItem, .codeBlock,
             .thematicBreak, .htmlBlock, .table, .frontMatter:
            return true
        default:
            return false
        }
    }

    private func attributes(
        for runKind: MarkdownSourceMap.Kind,
        context: ReaderSemanticContext,
        raw: Bool = false,
        thematicBreak: Bool = false,
        blockLine: (isFirst: Bool, isLast: Bool)? = nil,
        blankLine: Bool = false
    ) -> [NSAttributedString.Key: Any] {
        let blockKind = context.blockKind
        let codeSpan = context.inlineKinds.contains(.codeSpan)
        let codeBlock: Bool
        if case .codeBlock = blockKind {
            codeBlock = true
        } else {
            codeBlock = false
        }

        let isCode = codeSpan || codeBlock || raw
        var size = theme.bodyFontSize
        var weight = NSFont.Weight.regular
        var italic = false
        var color = theme.bodyColor

        if case let .heading(level) = blockKind {
            size *= headingRatio(for: level)
            weight = .semibold
            if level == 6 {
                color = theme.secondaryColor
            }
        }
        if context.inlineKinds.contains(.strong) {
            weight = .semibold
        }
        if context.inlineKinds.contains(.emphasis) || context.inlineKinds.contains(.image) {
            italic = true
        }
        if context.inlineKinds.contains(.strikethrough) {
            color = theme.secondaryColor
        }
        if case .blockQuote = blockKind {
            color = theme.secondaryColor
        }
        if raw {
            color = theme.secondaryColor
        }
        if context.inlineKinds.contains(.image) {
            color = theme.secondaryColor
        }
        if context.inlineKinds.contains(.link) || context.inlineKinds.contains(.autolink) {
            color = theme.linkColor
        }
        if isCode {
            size *= 0.875
        }

        let font = makeFont(
            size: size,
            weight: weight,
            italic: italic,
            monospaced: isCode
        )
        let blockStyle = paragraphStyle(
            for: blockKind,
            thematicBreak: thematicBreak,
            blockLine: blockLine ?? context.paragraphEdges,
            listDepth: context.listDepth,
            listContinuation: context.listContinuation || blankLine,
            quoteDepth: context.quoteDepth
        )
        let paragraphStyle = blankLine ? blankLineParagraphStyle(indentedLike: blockStyle) : blockStyle

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle,
            // TextKit must expose one glyph position per UTF-16 character while
            // the morph is pairing source and reader offsets.
            .ligature: 0,
        ]

        if codeSpan {
            attributes[.readerCodeSpan] = true
        }
        if codeBlock || raw {
            attributes[.readerCodeBlock] = NSValue(
                range: context.blockRange ?? NSRange(location: 0, length: 0)
            )
        }
        if case let .heading(level) = blockKind {
            attributes[.readerHeadingLevel] = level
        }
        // A panel inside a quote keeps the quote's bar running beside it.
        if context.quoteDepth > 0 {
            attributes[.readerBlockQuote] = true
        }
        if thematicBreak {
            attributes[.readerThematicBreak] = true
        }
        if context.inlineKinds.contains(.strikethrough) {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if context.inlineKinds.contains(.link) || context.inlineKinds.contains(.autolink),
           let destination = linkDestination(for: context.linkRange) {
            attributes[.link] = destination
        }
        if case .frontMatter = runKind {
            attributes[.readerFrontMatter] = true
        }
        return attributes
    }

    private func headingRatio(for level: Int) -> CGFloat {
        switch level {
        case 1: return 2.0
        case 2: return 1.5
        case 3: return 1.25
        case 4: return 1.0
        case 5: return 0.875
        default: return 0.85
        }
    }

    private func makeFont(
        size: CGFloat,
        weight: NSFont.Weight,
        italic: Bool,
        monospaced: Bool
    ) -> NSFont {
        let key = "\(size)|\(weight.rawValue)|\(italic)|\(monospaced)"
        if let cached = fontCache[key] { return cached }
        let font = buildFont(size: size, weight: weight, italic: italic, monospaced: monospaced)
        fontCache[key] = font
        return font
    }

    private func buildFont(
        size: CGFloat,
        weight: NSFont.Weight,
        italic: Bool,
        monospaced: Bool
    ) -> NSFont {
        let base = monospaced
            ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        guard italic else { return base }

        var traits = base.fontDescriptor.symbolicTraits
        traits.insert(.italic)
        let descriptor = base.fontDescriptor.withSymbolicTraits(traits)
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    private func paragraphStyle(
        for blockKind: MarkdownSourceMap.Kind?,
        thematicBreak: Bool,
        blockLine: (isFirst: Bool, isLast: Bool)? = nil,
        listDepth: Int = 0,
        listContinuation: Bool = false,
        quoteDepth: Int = 0
    ) -> NSParagraphStyle {
        let edges = blockLine.map { "\($0.isFirst),\($0.isLast)" } ?? "none"
        let key = "\(String(describing: blockKind))|\(thematicBreak)|\(edges)|\(listDepth)|\(listContinuation)|\(quoteDepth)"
        if let cached = paragraphStyleCache[key] { return cached }
        let style = buildParagraphStyle(
            for: blockKind,
            thematicBreak: thematicBreak,
            blockLine: blockLine,
            listDepth: listDepth,
            listContinuation: listContinuation,
            quoteDepth: quoteDepth
        )
        paragraphStyleCache[key] = style
        return style
    }

    private func buildParagraphStyle(
        for blockKind: MarkdownSourceMap.Kind?,
        thematicBreak: Bool,
        blockLine: (isFirst: Bool, isLast: Bool)? = nil,
        listDepth: Int = 0,
        listContinuation: Bool = false,
        quoteDepth: Int = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        // Where a panel inside a list or quote starts: the text column around it.
        let quoteInset = theme.bodyFontSize * CGFloat(quoteDepth)
        let listIndent = theme.bodyFontSize * 2 * CGFloat(listDepth) + quoteInset
        style.lineHeightMultiple = Self.bodyLineHeightMultiple
        style.paragraphSpacing = theme.bodyFontSize * 0.75
        style.paragraphSpacingBefore = theme.bodyFontSize * 0.75

        if thematicBreak {
            style.alignment = .center
            style.paragraphSpacing = theme.bodyFontSize
            style.paragraphSpacingBefore = theme.bodyFontSize
            return style
        }

        switch blockKind {
        case let .heading(level):
            style.lineHeightMultiple = 1.3
            style.paragraphSpacingBefore = theme.bodyFontSize * (level == 1 ? 1.5 : 1.1)
            style.paragraphSpacing = theme.bodyFontSize * 0.5
        case .listItem, .blockQuote where listDepth > 0:
            // A list inside quotes is laid out like any list, one inset in per quote.
            let depth = max(0, listDepth - 1)
            let markerIndent = theme.bodyFontSize * 2 * CGFloat(depth)
                + quoteInset
            style.paragraphSpacingBefore = theme.bodyFontSize * 0.25
            style.paragraphSpacing = theme.bodyFontSize * 0.25
            style.headIndent = markerIndent + theme.bodyFontSize * 2
            style.firstLineHeadIndent = listContinuation ? style.headIndent : markerIndent
            style.tabStops = [NSTextTab(
                textAlignment: .left,
                location: markerIndent + theme.bodyFontSize * 2
            )]
            style.defaultTabInterval = theme.bodyFontSize * 0.5
        case .blockQuote:
            style.paragraphSpacingBefore = theme.bodyFontSize * 0.25
            style.paragraphSpacing = theme.bodyFontSize * 0.25
            style.firstLineHeadIndent = quoteInset
            style.headIndent = quoteInset
        case .codeBlock:
            style.lineHeightMultiple = 1.6
            style.paragraphSpacingBefore = blockLine?.isFirst == true
                ? theme.bodyFontSize * 1.25
                : 0
            style.paragraphSpacing = blockLine?.isLast == true
                ? theme.bodyFontSize * 1.25
                : 0
            style.firstLineHeadIndent = listIndent + theme.bodyFontSize * 1.25
            style.headIndent = listIndent + theme.bodyFontSize * 1.25
            style.tailIndent = -theme.bodyFontSize * 1.25
        case .table, .htmlBlock:
            style.lineHeightMultiple = 1.6
            style.paragraphSpacingBefore = blockLine?.isFirst == true
                ? theme.bodyFontSize * 1.25
                : 0
            style.paragraphSpacing = blockLine?.isLast == true
                ? theme.bodyFontSize * 1.25
                : 0
            style.firstLineHeadIndent = listIndent + theme.bodyFontSize * 1.25
            style.headIndent = listIndent + theme.bodyFontSize * 1.25
            style.tailIndent = -theme.bodyFontSize * 1.25
        default:
            break
        }
        if let blockLine {
            if !blockLine.isFirst { style.paragraphSpacingBefore = 0 }
            if !blockLine.isLast { style.paragraphSpacing = 0 }
        }
        return style
    }

    /// An empty source line stays in the reader text so source and reader lines
    /// keep pairing. It has no spacing of its own; its height is decided once
    /// the neighbours are known, in `absorbSpacingIntoBlankLines`.
    /// Keeps the surrounding block's indents, so a caret on an empty line
    /// inside a list item sits at the item's text column.
    private func blankLineParagraphStyle(indentedLike block: NSParagraphStyle) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = block.firstLineHeadIndent
        style.headIndent = block.headIndent
        style.tabStops = block.tabStops
        style.lineHeightMultiple = 1
        style.paragraphSpacingBefore = 0
        style.paragraphSpacing = 0
        return style
    }

    /// Makes each empty source line one body line tall, the same height as a
    /// line of text, so empty lines read as lines and the cursor on them is
    /// as tall as anywhere else. The line takes its height out of the spacing
    /// after the previous paragraph and then before the next one, as far as
    /// that spacing reaches; what is left of it stays on the neighbour, so a
    /// wide gap (above a heading) keeps its size. Panel blocks (code, tables,
    /// raw HTML) keep their edge spacing: the panel is drawn over it, so an
    /// empty line next to a panel stays outside the panel. An empty line next
    /// to another empty line, or at either end of the document, takes nothing
    /// from that side.
    private func absorbSpacingIntoBlankLines() {
        guard !blankLineReaderOffsets.isEmpty else { return }
        let string = output.string as NSString
        let blanks = Set(blankLineReaderOffsets)
        let lineHeight = bodyLineHeight

        func neighbour(at location: Int) -> NSRange? {
            guard location >= 0, location < string.length else { return nil }
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            guard paragraph.length > 0,
                  !blanks.contains(paragraph.location),
                  output.attribute(.readerCodeBlock, at: paragraph.location, effectiveRange: nil) == nil else {
                return nil
            }
            return paragraph
        }
        func style(at location: Int) -> NSParagraphStyle? {
            output.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
        }

        for offset in blankLineReaderOffsets {
            var absorbed: CGFloat = 0
            if let previous = neighbour(at: offset - 1),
               let spacing = style(at: previous.location)?.paragraphSpacing {
                let taken = min(spacing, lineHeight - absorbed)
                if taken > 0 {
                    absorbed += taken
                    adjustParagraphStyles(in: previous) { $0.paragraphSpacing = spacing - taken }
                }
            }
            if let next = neighbour(at: offset + 1),
               let spacing = style(at: next.location)?.paragraphSpacingBefore {
                let taken = min(spacing, lineHeight - absorbed)
                if taken > 0 {
                    absorbed += taken
                    adjustParagraphStyles(in: next) { $0.paragraphSpacingBefore = spacing - taken }
                }
            }
            adjustParagraphStyles(in: NSRange(location: offset, length: 1)) {
                $0.minimumLineHeight = lineHeight
                $0.maximumLineHeight = lineHeight
            }
        }
    }

    /// The height TextKit gives one line of body text.
    private var bodyLineHeight: CGFloat {
        let font = makeFont(size: theme.bodyFontSize, weight: .regular, italic: false, monospaced: false)
        return NSLayoutManager().defaultLineHeight(for: font) * Self.bodyLineHeightMultiple
    }

    /// Rewrites the paragraph styles inside `range` through mutable copies so
    /// the shared cached styles stay untouched.
    private func adjustParagraphStyles(
        in range: NSRange,
        _ change: (NSMutableParagraphStyle) -> Void
    ) {
        var runs: [(NSRange, NSParagraphStyle)] = []
        output.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, subrange, _ in
            if let style = value as? NSParagraphStyle {
                runs.append((subrange, style))
            }
        }
        for (subrange, style) in runs {
            guard let mutable = style.mutableCopy() as? NSMutableParagraphStyle else { continue }
            change(mutable)
            output.addAttribute(.paragraphStyle, value: mutable, range: subrange)
        }
    }

    private func frontMatterParagraphStyle(tabLocation: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.3
        style.paragraphSpacingBefore = 0
        style.paragraphSpacing = theme.bodyFontSize * 0.2
        style.tabStops = [NSTextTab(textAlignment: .left, location: tabLocation)]
        return style
    }

    private func linkDestination(for range: NSRange?) -> Any? {
        guard let range else { return nil }
        let source = text.substring(with: range)
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">") {
            return resolvedURL(String(trimmed.dropFirst().dropLast()))
        }
        if !trimmed.hasPrefix("[") && !trimmed.hasPrefix("![") {
            return resolvedURL(trimmed)
        }

        guard let closingBracket = trimmed.firstIndex(of: "]") else { return nil }
        let afterBracket = trimmed[trimmed.index(after: closingBracket)...]
        guard let openParen = afterBracket.firstIndex(of: "(") else { return nil }
        let destinationStart = afterBracket.index(after: openParen)
        let destination = afterBracket[destinationStart...]
            .split(whereSeparator: { $0 == ")" || $0.isWhitespace })
            .first
        guard let destination else { return nil }
        return resolvedURL(String(destination))
    }

    private func resolvedURL(_ string: String) -> Any {
        if let url = URL(string: string), url.scheme != nil {
            return url
        }
        if let baseURL {
            if baseURL.isFileURL {
                let directoryURL = baseURL.hasDirectoryPath
                    ? baseURL
                    : URL(fileURLWithPath: baseURL.path, isDirectory: true)
                return directoryURL.appendingPathComponent(string)
            }
            if let url = URL(string: string, relativeTo: baseURL)?.absoluteURL {
                return url
            }
        }
        return string
    }
}

private final class ReaderImageAttachment: NSTextAttachment {
    init(image: NSImage) {
        super.init(data: nil, ofType: nil)
        self.image = image
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func attachmentBounds(
        for textContainer: NSTextContainer?,
        proposedLineFragment lineFrag: NSRect,
        glyphPosition: NSPoint,
        characterIndex charIndex: Int
    ) -> NSRect {
        guard let image,
              image.size.width > 0,
              image.size.height > 0 else {
            return super.attachmentBounds(
                for: textContainer,
                proposedLineFragment: lineFrag,
                glyphPosition: glyphPosition,
                characterIndex: charIndex
            )
        }

        let availableWidth = max(1, lineFrag.width)
        let scale = min(1, availableWidth / image.size.width)
        return NSRect(
            x: 0,
            y: 0,
            width: image.size.width * scale,
            height: image.size.height * scale
        )
    }
}

private typealias Builder = ReaderPresentationBuilder
