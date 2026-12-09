import XCTest
@testable import Markfops

final class MarkdownRendererTests: XCTestCase {

    func testTable() {
        let text = """
        | Col A | Col B |
        |-------|-------|
        | 1     | 2     |
        """
        let html = MarkdownRenderer.renderHTML(from: text)
        XCTAssertTrue(containsOpeningTag("table", in: html))
        XCTAssertTrue(containsOpeningTag("th", in: html))
        XCTAssertTrue(containsOpeningTag("td", in: html))
    }

    func testStrikethrough() {
        let html = MarkdownRenderer.renderHTML(from: "~~deleted~~")
        XCTAssertTrue(html.contains("<del>"))
    }

    func testLeadingYAMLFrontMatterRendersAsPropertyTable() {
        let markdown = """
        ---
        name: fleet
        description: "Fleet topology"
        tags: [fleet, ssh]
        audience: fleet
        ---
        # Fleet

        Body
        """
        let html = MarkdownRenderer.renderHTML(from: markdown)

        XCTAssertTrue(html.contains("<table class=\"markfops-frontmatter\""))
        XCTAssertTrue(html.contains("<th>Property</th><th>Value</th>"))
        XCTAssertTrue(html.contains("<th scope=\"row\">name</th><td>fleet</td>"))
        XCTAssertTrue(html.contains("<th scope=\"row\">description</th><td>\"Fleet topology\"</td>"))
        XCTAssertTrue(html.contains("<th scope=\"row\">tags</th><td>[fleet, ssh]</td>"))
        XCTAssertTrue(html.contains("<th scope=\"row\">audience</th><td>fleet</td>"))
        XCTAssertTrue(html.contains("Fleet"))
        XCTAssertTrue(html.contains("Body"))
    }

    func testFrontMatterContentIsHTMLEscaped() {
        let markdown = "---\ntitle: <script>alert('nope')</script>\n---\nVisible"
        let html = MarkdownRenderer.renderHTML(from: markdown)

        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("&lt;script&gt;alert('nope')&lt;/script&gt;"))
    }

    func testFrontMatterKeepsIndentedYAMLWithItsTopLevelProperty() {
        let markdown = "---\nauthor:\n  name: Fox\n  links:\n    - https://example.com\n---\nVisible"
        let html = MarkdownRenderer.renderHTML(from: markdown)

        XCTAssertTrue(html.contains("<th scope=\"row\">author</th>"))
        XCTAssertTrue(html.contains("  name: Fox\n  links:\n    - https://example.com"))
        XCTAssertEqual(html.components(separatedBy: "scope=\"row\"").count - 1, 1)
    }

    func testHorizontalRuleOutsideLeadingFrontMatterStillRenders() {
        let html = MarkdownRenderer.renderHTML(from: "Before\n\n---\n\nAfter")

        XCTAssertTrue(containsOpeningTag("hr", in: html))
        XCTAssertTrue(html.contains("Before"))
        XCTAssertTrue(html.contains("After"))
    }

    func testUnclosedFrontMatterDelimiterRendersAsMarkdown() {
        let html = MarkdownRenderer.renderHTML(from: "---\nname: visible")

        XCTAssertTrue(containsOpeningTag("hr", in: html))
        XCTAssertTrue(html.contains("name: visible"))
    }

    private func containsOpeningTag(_ tag: String, in html: String) -> Bool {
        html.range(of: "<\(tag)(?:\\s[^>]*)?>", options: .regularExpression) != nil
    }
}
