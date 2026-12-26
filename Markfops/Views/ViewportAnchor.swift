import AppKit

/// A character and how far below the top of the viewport its line sits.
struct ViewportAnchor {
    let character: Int
    let offset: CGFloat
}

/// Keeps the text at the middle of the viewport in place while a font size
/// change lays the same text out again.
extension NSTextView {
    func viewportAnchor() -> ViewportAnchor? {
        guard let scrollView = enclosingScrollView, !string.isEmpty else { return nil }
        let visible = scrollView.contentView.documentVisibleRect
        // At the top, stay at the top.
        guard visible.minY > 0 else { return nil }
        let index = characterIndexForInsertion(at: NSPoint(x: textContainerOrigin.x + 1, y: visible.midY))
        let character = min(index, (string as NSString).length - 1)
        guard let line = lineRect(at: character) else { return nil }
        return ViewportAnchor(character: character, offset: line.midY - visible.minY)
    }

    func restoreViewport(to anchor: ViewportAnchor) {
        guard let scrollView = enclosingScrollView,
              let layoutManager, let textContainer,
              let line = lineRect(at: anchor.character) else { return }
        let height = scrollView.contentView.bounds.height
        let target = max(0, line.midY - anchor.offset)
        // The view grows as layout proceeds; the clip view would hold the
        // scroll short of a target it has not grown to yet.
        layoutManager.ensureLayout(
            forBoundingRect: NSRect(x: 0, y: 0, width: textContainer.size.width, height: target + height),
            in: textContainer
        )
        let needed = layoutManager.usedRect(for: textContainer).maxY + textContainerOrigin.y * 2
        if frame.height < needed {
            setFrameSize(NSSize(width: frame.width, height: needed))
        }
        let y = min(target, max(0, bounds.height - height))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func lineRect(at character: Int) -> NSRect? {
        guard let layoutManager, character < (string as NSString).length else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: character)
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            .offsetBy(dx: 0, dy: textContainerOrigin.y)
    }
}
