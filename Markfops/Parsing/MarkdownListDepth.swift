import Foundation

/// Decides what Tab and Shift-Tab do to list items, in either mode.
///
/// Tab nests an item under the item before it; Shift-Tab moves it out to its
/// parent's level. An item takes its whole content along: later paragraphs,
/// code, and nested items. Ordered items are renumbered where the move breaks
/// a count, which Markdown needs as well as the reader: a nested list that
/// follows text only starts at 1.
enum MarkdownListDepth {
    enum Direction {
        case deeper
        case shallower
    }

    /// The edit for `selection`, or nil when it is not in a list (or sits in
    /// code, a table, or HTML inside one) and the key keeps its usual meaning.
    /// An item that cannot move that way yields an edit that changes nothing.
    static func edit(
        in text: NSString,
        sourceMap: MarkdownSourceMap,
        selection: NSRange,
        direction: Direction
    ) -> MarkdownSourceEdit? {
        let selection = snapped(selection, in: text)
        if MarkdownBlockPrefix.isInsideRawBlock(sourceMap, offset: selection.location),
           MarkdownBlockPrefix.isInsideRawBlock(sourceMap, offset: NSMaxRange(selection)) {
            return nil
        }

        // Moving an item changes neither how many items there are nor their
        // order, so an item keeps its index across the moves.
        var items = items(in: sourceMap)
        let moving = selectedItems(items, selection: selection)
        guard !moving.isEmpty else { return nil }

        var current = text
        for (step, index) in moving.enumerated() {
            if step > 0 {
                items = self.items(in: MarkdownSourceMap.parse(current as String))
            }
            guard items.indices.contains(index) else { break }
            var move = Move(text: current, items: items)
            move.move(index, direction)
            let moved = move.result()
            // The rest of the selection follows its first item: where that
            // one cannot move, the others stay beside it.
            if step == 0, moved.isEqual(to: current as String) { break }
            current = moved
        }
        return lineEdit(from: text, to: current, selection: selection)
    }

    // MARK: - Items

    fileprivate struct Item {
        let range: NSRange
        var parent: Int?
        /// The item right before this one, with no other block between them.
        var previous: Int?
        var next: Int?
        /// The nested item that ends this item's content.
        var lastChild: Int?
    }

    /// Every list item in document order.
    private static func items(in sourceMap: MarkdownSourceMap) -> [Item] {
        var items: [Item] = []
        func visit(_ span: MarkdownSourceMap.Span, parent: Int?) {
            var previous: Int?
            for child in span.children where child.role == .content {
                guard case .listItem = child.kind else {
                    previous = nil
                    visit(child, parent: parent)
                    continue
                }
                let index = items.count
                items.append(Item(range: child.range, parent: parent, previous: previous))
                if let previous { items[previous].next = index }
                visit(child, parent: index)
                previous = index
            }
            if case .listItem = span.kind, let parent { items[parent].lastChild = previous }
        }
        visit(sourceMap.span, parent: nil)
        return items
    }

    /// The innermost item at the selection's start and every item starting
    /// inside the selection, without the ones another selected item carries.
    private static func selectedItems(_ items: [Item], selection: NSRange) -> [Int] {
        var result: [Int] = []
        if let first = items.lastIndex(where: {
            $0.range.location <= selection.location && selection.location <= NSMaxRange($0.range)
        }) {
            result.append(first)
        }
        for (index, item) in items.enumerated()
        where item.range.location > selection.location && item.range.location < NSMaxRange(selection) {
            if let last = result.last, item.range.location < NSMaxRange(items[last].range) { continue }
            result.append(index)
        }
        return result
    }

    /// `selection` with each end moved off a line's indentation and quote
    /// markers onto its content, so a caret before a nested marker belongs to
    /// that item and not to the parent whose range holds the indentation.
    private static func snapped(_ selection: NSRange, in text: NSString) -> NSRange {
        func snap(_ offset: Int) -> Int {
            let line = lineContent(at: offset, in: text)
            var index = line.location
            while index < NSMaxRange(line), isBlank(text.character(at: index)) || text.character(at: index) == 0x3E {
                index += 1
            }
            return max(offset, index)
        }
        let start = max(0, min(selection.location, text.length))
        let end = max(start, min(NSMaxRange(selection), text.length))
        let snappedStart = snap(start)
        return NSRange(location: snappedStart, length: max(0, end - snappedStart))
    }

    // MARK: - Moving one item

    /// Collects the line-prefix changes of one item's move. Positions are
    /// columns, with tabs stopping every four, the way Markdown measures them.
    private struct Move {
        let text: NSString
        let items: [Item]
        private var changes: [(range: NSRange, replacement: String)] = []

        init(text: NSString, items: [Item]) {
            self.text = text
            self.items = items
        }

        func result() -> NSString {
            let result = NSMutableString(string: text)
            for change in changes.sorted(by: { $0.range.location > $1.range.location }) {
                result.replaceCharacters(in: change.range, with: change.replacement)
            }
            return result
        }

        mutating func move(_ index: Int, _ direction: Direction) {
            guard let marker = marker(of: index), opensLine(marker) else { return }
            switch direction {
            case .deeper:
                guard let previous = items[index].previous, let above = self.marker(of: previous) else { return }
                let sibling = items[previous].lastChild.flatMap { self.marker(of: $0) }
                rewrite(index, marker, column: sibling?.column ?? above.contentColumn, number: (sibling?.number ?? 0) + 1)
                if let number = marker.number {
                    renumber(from: items[index].next, counting: number + 1, as: number)
                }
            case .shallower:
                guard let parent = items[index].parent, let outer = self.marker(of: parent) else { return }
                let number = (outer.number ?? 0) + 1
                let contentColumn = rewrite(index, marker, column: outer.column, number: number)
                if marker.number != nil, outer.number != nil {
                    renumber(from: items[parent].next, counting: number, as: number + 1)
                }
                // The items after it in the old list become its children.
                let lastChild = items[index].lastChild.flatMap { self.marker(of: $0) }
                var follower = items[index].next
                var next = (lastChild?.number ?? 0) + 1
                while let current = follower, let marker = self.marker(of: current) {
                    rewrite(current, marker, column: max(marker.column, contentColumn), number: next)
                    next += 1
                    follower = items[current].next
                }
            }
        }

        /// Renumbers the items from `first` on for as long as they continue
        /// the count `old`, so a list numbered `1. 1. 1.` is left alone.
        private mutating func renumber(from first: Int?, counting old: Int, as new: Int) {
            var index = first
            var offset = 0
            while let current = index, let marker = marker(of: current), marker.number == old + offset {
                rewrite(current, marker, column: marker.column, number: new + offset)
                offset += 1
                index = items[current].next
            }
        }

        // MARK: Rewriting

        struct Marker {
            /// The indentation before the marker, after any quote markers.
            let indent: NSRange
            let indentColumn: Int
            let column: Int
            /// The bullet, or the number with its delimiter.
            let head: NSRange
            let number: Int?
            /// The whitespace between the marker and the content.
            let gap: NSRange
            let contentColumn: Int
        }

        private func marker(of index: Int) -> Marker? {
            let start = items[index].range.location
            let line = lineContent(at: start, in: text)
            let end = NSMaxRange(line)
            guard start < end else { return nil }
            var headEnd = start
            while headEnd < end, isDigit(text.character(at: headEnd)) { headEnd += 1 }
            let number = Int(text.substring(with: NSRange(location: start, length: headEnd - start)))
            guard headEnd < end else { return nil }
            headEnd += 1

            var gapEnd = headEnd
            while gapEnd < end, isBlank(text.character(at: gapEnd)) { gapEnd += 1 }
            let column = advance(0, over: NSRange(location: line.location, length: start - line.location))
            let headColumn = column + headEnd - start
            let gap = NSRange(location: headEnd, length: gapEnd - headEnd)

            var indentStart = start
            while indentStart > line.location, isBlank(text.character(at: indentStart - 1)) { indentStart -= 1 }
            // One space after a quote marker belongs to the quote.
            if indentStart > line.location, indentStart < start, text.character(at: indentStart - 1) == 0x3E {
                indentStart += 1
            }
            return Marker(
                indent: NSRange(location: indentStart, length: start - indentStart),
                indentColumn: advance(0, over: NSRange(location: line.location, length: indentStart - line.location)),
                column: column,
                head: NSRange(location: start, length: headEnd - start),
                number: number,
                gap: gap,
                contentColumn: contentColumn(after: headColumn, gap: gap, isEmpty: gapEnd == end)
            )
        }

        /// False for an item that shares its line with its parent's marker
        /// (`- - a`), which has no indentation of its own to change.
        private func opensLine(_ marker: Marker) -> Bool {
            let start = lineContent(at: marker.head.location, in: text).location
            return (start..<marker.indent.location).allSatisfy {
                isBlank(text.character(at: $0)) || text.character(at: $0) == 0x3E
            }
        }

        /// Where content starts after a marker ending at `column`. An empty
        /// item, or one opening with indented code, counts a single space.
        private func contentColumn(after column: Int, gap: NSRange, isEmpty: Bool) -> Int {
            let end = advance(column, over: gap)
            return isEmpty || end - column > 4 ? column + 1 : end
        }

        /// Puts an item's marker at `column`, gives it `number` when it is
        /// ordered, and moves the rest of the item's lines with its content.
        /// Returns the column the content now starts at.
        @discardableResult
        private mutating func rewrite(_ index: Int, _ marker: Marker, column: Int, number: Int) -> Int {
            var head = text.substring(with: marker.head)
            if marker.number != nil, let delimiter = head.last {
                head = "\(number)\(delimiter)"
            }
            let itemRange = items[index].range
            let firstLine = lineContent(at: itemRange.location, in: text)
            let newContentColumn = contentColumn(
                after: column + (head as NSString).length,
                gap: marker.gap,
                isEmpty: NSMaxRange(marker.gap) == NSMaxRange(firstLine)
            )
            changes.append((
                NSUnionRange(marker.indent, marker.head),
                String(repeating: " ", count: max(0, column - marker.indentColumn)) + head
            ))

            let shift = newContentColumn - marker.contentColumn
            guard shift != 0 else { return newContentColumn }
            var lineStart = NSMaxRange(text.lineRange(for: NSRange(location: itemRange.location, length: 0)))
            while lineStart < NSMaxRange(itemRange) {
                shiftLine(at: lineStart, by: shift, contentColumn: marker.contentColumn, quotes: quotes(before: marker.indent.location))
                lineStart = NSMaxRange(text.lineRange(for: NSRange(location: lineStart, length: 0)))
            }
            return newContentColumn
        }

        /// Shifts one of an item's later lines. Only the indentation up to the
        /// item's content is rewritten; what follows is the content's own.
        private mutating func shiftLine(at lineStart: Int, by shift: Int, contentColumn: Int, quotes: Int) {
            let end = NSMaxRange(lineContent(at: lineStart, in: text))
            var start = lineStart
            for _ in 0..<quotes {
                var index = start
                while index < end, isBlank(text.character(at: index)) { index += 1 }
                guard index < end, text.character(at: index) == 0x3E else { break }
                start = index + 1
                if start < end, text.character(at: start) == 0x20 { start += 1 }
            }
            let startColumn = advance(0, over: NSRange(location: lineStart, length: start - lineStart))
            var index = start
            var column = startColumn
            while index < end, column < contentColumn, isBlank(text.character(at: index)) {
                column = advance(column, over: NSRange(location: index, length: 1))
                index += 1
            }
            var rest = index
            while rest < end, isBlank(text.character(at: rest)) { rest += 1 }
            guard rest < end else { return }
            changes.append((
                NSRange(location: start, length: index - start),
                String(repeating: " ", count: max(0, column + shift - startColumn))
            ))
        }

        /// How many quote markers precede `offset` on its line.
        private func quotes(before offset: Int) -> Int {
            let line = lineContent(at: offset, in: text)
            return (line.location..<offset).filter { text.character(at: $0) == 0x3E }.count
        }

        private func advance(_ column: Int, over range: NSRange) -> Int {
            var column = column
            for index in range.location..<NSMaxRange(range) {
                column += text.character(at: index) == 0x09 ? 4 - column % 4 : 1
            }
            return column
        }
    }

    // MARK: - The edit

    /// One edit from `old` to `new`, which differ only in how some lines
    /// start. Each line keeps its unchanged end, so the reader can slide it.
    private static func lineEdit(from old: NSString, to new: NSString, selection: NSRange) -> MarkdownSourceEdit {
        var kept: [MarkdownSourceEdit.Kept] = []
        var oldStart = 0
        var newStart = 0
        var first: (old: Int, new: Int)?
        var last = (old: 0, new: 0)
        while oldStart < old.length, newStart < new.length {
            let oldLine = old.lineRange(for: NSRange(location: oldStart, length: 0))
            let newLine = new.lineRange(for: NSRange(location: newStart, length: 0))
            var suffix = 0
            while suffix < min(oldLine.length, newLine.length),
                  old.character(at: NSMaxRange(oldLine) - 1 - suffix) == new.character(at: NSMaxRange(newLine) - 1 - suffix) {
                suffix += 1
            }
            let changed = suffix < oldLine.length || suffix < newLine.length
            if changed, first == nil { first = (oldStart, newStart) }
            if first != nil {
                kept.append(.init(
                    old: NSRange(location: NSMaxRange(oldLine) - suffix, length: suffix),
                    newLocation: NSMaxRange(newLine) - suffix
                ))
            }
            oldStart = NSMaxRange(oldLine)
            newStart = NSMaxRange(newLine)
            if changed { last = (oldStart, newStart) }
        }
        guard let first else {
            return MarkdownSourceEdit(
                range: NSRange(location: selection.location, length: 0), replacement: "", selection: selection, kept: []
            )
        }

        let range = NSRange(location: first.old, length: last.old - first.old)
        kept.removeAll { $0.old.location >= last.old || $0.old.length == 0 }
        /// An offset in a rewritten line start lands where the kept text begins.
        func moved(_ offset: Int) -> Int {
            if offset < range.location { return offset }
            if offset >= last.old { return offset + last.new - last.old }
            for piece in kept where offset <= NSMaxRange(piece.old) {
                return piece.newLocation + max(0, offset - piece.old.location)
            }
            return last.new
        }
        let start = moved(selection.location)
        return MarkdownSourceEdit(
            range: range,
            replacement: new.substring(with: NSRange(location: first.new, length: last.new - first.new)),
            selection: NSRange(location: start, length: max(0, moved(NSMaxRange(selection)) - start)),
            kept: kept
        )
    }

    // MARK: - Characters

    fileprivate static func lineContent(at offset: Int, in text: NSString) -> NSRange {
        var start = 0
        var contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
        return NSRange(location: start, length: contentsEnd - start)
    }

    fileprivate static func isBlank(_ character: unichar) -> Bool {
        character == 0x20 || character == 0x09
    }

    fileprivate static func isDigit(_ character: unichar) -> Bool {
        character >= 0x30 && character <= 0x39
    }
}
