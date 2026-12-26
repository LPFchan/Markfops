import AppKit
import XCTest
@testable import Markfops

@MainActor
final class MarkdownListDepthTests: XCTestCase {
    /// `|` marks the caret, or both ends of a selection.
    private func parse(_ marked: String) -> (text: String, selection: NSRange) {
        let parts = marked.components(separatedBy: "|")
        let start = (parts[0] as NSString).length
        return (parts.joined(), NSRange(location: start, length: parts.count == 3 ? (parts[1] as NSString).length : 0))
    }

    private func edit(_ marked: String, _ direction: MarkdownListDepth.Direction) -> MarkdownSourceEdit? {
        let (text, selection) = parse(marked)
        return MarkdownListDepth.edit(
            in: text as NSString, sourceMap: MarkdownSourceMap.parse(text), selection: selection, direction: direction
        )
    }

    private func assert(
        _ marked: String, _ direction: MarkdownListDepth.Direction, gives expected: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let edit = edit(marked, direction) else {
            return XCTFail("not in a list", file: file, line: line)
        }
        let old = parse(marked).text as NSString
        let result = parse(expected)
        XCTAssertEqual(old.replacingCharacters(in: edit.range, with: edit.replacement), result.text, file: file, line: line)
        XCTAssertEqual(edit.selection, result.selection, file: file, line: line)
        for piece in edit.kept {
            XCTAssertEqual(
                old.substring(with: piece.old),
                (result.text as NSString).substring(with: NSRange(location: piece.newLocation, length: piece.old.length)),
                file: file, line: line
            )
        }
    }

    func testTabNestsUnderTheItemAboveAndShiftTabUndoesIt() {
        for (flat, nested) in [
            ("- a\n- b|", "- a\n  - b|"),
            ("1. a\n2. b|", "1. a\n   1. b|"),
            ("10) a\n11) b|", "10) a\n    1) b|"),
            ("- [ ] a\n- [x] b|", "- [ ] a\n  - [x] b|"),
            ("> - a\n> - b|", "> - a\n>   - b|"),
            ("- a\n\n- b|\n\npara", "- a\n\n  - b|\n\npara"),
            ("- 가나\n- 🦊|다", "- 가나\n  - 🦊|다"),
        ] {
            assert(flat, .deeper, gives: nested)
            assert(nested, .shallower, gives: flat)
        }
    }

    func testAnItemJoinsTheNestedListAboveIt() {
        assert("- a\n    - x\n- b|", .deeper, gives: "- a\n    - x\n    - b|")
        assert("1. a\n   1. x\n2. b|\n3. c", .deeper, gives: "1. a\n   1. x\n   2. b|\n2. c")
    }

    func testAnItemThatCannotMoveStaysAndOtherTextIsNotAList() {
        assert("- a|\n- b", .deeper, gives: "- a|\n- b")
        assert("- a|", .shallower, gives: "- a|")
        assert("- a\n  - b|", .deeper, gives: "- a\n  - b|")
        assert("- - a|", .shallower, gives: "- - a|")
        assert("|- a\n- b|", .deeper, gives: "|- a\n- b|")
        XCTAssertNil(edit("para|", .deeper))
        XCTAssertNil(edit("- a\n\npara|", .deeper))
        XCTAssertNil(edit("- a\n- b\n\n  ```\n  co|de\n  ```", .deeper))
    }

    func testTheItemsContentMovesWithIt() {
        assert(
            "- a\n- b|\n\n  more\n\n  ```\n  \tcode\n  ```\n  - c\n- d", .deeper,
            gives: "- a\n  - b|\n\n    more\n\n    ```\n    \tcode\n    ```\n    - c\n- d"
        )
        assert("1. a\n2. b|\n\t- c", .deeper, gives: "1. a\n   1. b|\n       - c")
        // A caret in the indentation belongs to the nested item.
        assert("- a\n|  - b", .shallower, gives: "- a\n|- b")
    }

    func testCountsStayInOrderAndFollowersBecomeChildren() {
        assert("1. a\n2. b|\n3. c\n4. d", .deeper, gives: "1. a\n   1. b|\n2. c\n3. d")
        assert("1. a\n   1. b|\n   2. c\n2. d", .shallower, gives: "1. a\n2. b|\n   1. c\n3. d")
        assert("- a\n  1. b|\n  2. c", .shallower, gives: "- a\n1. b|\n   1. c")
        assert("1. a\n1. b|\n1. c", .deeper, gives: "1. a\n   1. b|\n1. c")
        // A wider number moves the item's content along.
        assert("8. a\n   - x|\n9. b\n   - y", .shallower, gives: "8. a\n- x|\n9. b\n   - y")
        assert("8. a\n   1. x|\n9. b\n   - y", .shallower, gives: "8. a\n9. x|\n10. b\n    - y")
    }

    func testASelectionMovesEveryItemOnce() {
        assert("- a\n- |b\n  - c\n- d|", .deeper, gives: "- a\n  - |b\n    - c\n  - d|")
        assert("- a\n  - |b\n  - c|", .shallower, gives: "- a\n- |b\n- c|")
        assert("1. a\n2. |b\n3. c|\n4. d", .deeper, gives: "1. a\n   1. |b\n   2. c|\n2. d")
    }

    func testAnEmptyNestedItemIsAnItemAndNotAnUnderline() {
        assert("- a\n- |", .deeper, gives: "- a\n  - |")
        assert("- a\n  - |", .shallower, gives: "- a\n- |")
        assert("1. a\n2. |", .deeper, gives: "1. a\n   1. |")
        XCTAssertEqual(MarkdownSourceMap.parse("- a\n  - \n").headings.count, 0)
        XCTAssertEqual(MarkdownSourceMap.parse("Title\n--").headings.count, 1)
    }

    func testTabInTheEditorMovesItemsAndUndoesInOneStep() {
        let document = Document(rawText: "- a\n- b\n\npara")
        let textView = MarkdownNSTextView(textStorage: document.textStorage)
        let coordinator = TextViewCoordinator(document: document)
        textView.delegate = coordinator
        coordinator.textView = textView
        textView.allowsUndo = true
        document.undoManager.groupsByEvent = false
        textView.setSelectedRange(NSRange(location: 7, length: 0))
        document.undoManager.beginUndoGrouping()
        textView.insertTab(nil)
        document.undoManager.endUndoGrouping()
        XCTAssertEqual(document.rawText, "- a\n  - b\n\npara")
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 9, length: 0))
        document.undoManager.undo()
        XCTAssertEqual(document.rawText, "- a\n- b\n\npara")

        document.undoManager.beginUndoGrouping()
        textView.setSelectedRange(NSRange(location: 9, length: 0))
        textView.insertTab(nil)
        document.undoManager.endUndoGrouping()
        XCTAssertEqual(document.rawText, "- a\n- b\n\n\tpara")
    }
}
