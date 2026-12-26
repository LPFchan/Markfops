import SwiftUI

struct EditorContainerView: View {
    @Bindable var document: Document
    var configuration: EditorConfiguration
    var scrollToHeading: HeadingNode?
    var isSelected = true

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragTargeted = false
    @State private var morphRequest: ModeMorphRequest?
    private var editorBridge: EditorBridge { document.sharedEditorBridge }
    private var readerBridge: ReaderBridge { document.sharedReaderBridge }
    @State private var findController = FindController()

    /// Names everything the reader's build depends on besides the text.
    private var readerThemeKey: String {
        "\(colorScheme == .dark ? "dark" : "light")-\(configuration.fontSize)"
    }

    private var findOverlayReservedTopInset: CGFloat {
        guard findController.isVisible else { return 0 }
        return findController.showsReplace ? 122 : 74
    }

    var body: some View {
        let isMorphing = morphRequest != nil
        ZStack(alignment: .top) {
            EditorView(
                text: $document.rawText,
                document: document,
                configuration: configuration,
                scrollToLine: scrollToHeading?.lineNumber,
                editorBridge: editorBridge,
                isActive: isSelected && document.mode == .edit,
                isVisible: isSelected && (isMorphing || document.mode == .edit)
            )
            .id(document.id)
            .padding(.top, findOverlayReservedTopInset)
            .opacity(isMorphing || document.mode == .edit ? 1 : 0)
            .allowsHitTesting(!isMorphing && document.mode == .edit)
            .accessibilityHidden(isMorphing || document.mode != .edit)
            .focusedValue(\.editorBridge, editorBridge)

            ReaderView(
                document: document,
                theme: ReaderTheme(editorFontSize: configuration.fontSize),
                themeKey: readerThemeKey,
                readerBridge: readerBridge,
                isActive: isSelected && document.mode == .preview,
                isVisible: isSelected && (isMorphing || document.mode == .preview)
            )
            .id(document.id)
            .padding(.top, findOverlayReservedTopInset)
            .opacity(isMorphing || document.mode == .preview ? 1 : 0)
            .allowsHitTesting(!isMorphing && document.mode == .preview)
            .accessibilityHidden(isMorphing || document.mode != .preview)
            .focusedValue(\.readerBridge, readerBridge)

            if let morphRequest {
                ModeMorphOverlayRepresentable(
                    request: morphRequest,
                    document: document,
                    themeKey: readerThemeKey,
                    editorBridge: editorBridge,
                    readerBridge: readerBridge,
                    onFinished: { finishedID in
                        guard self.morphRequest?.id == finishedID else { return }
                        self.morphRequest = nil
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
                .zIndex(1)
            }

            if findController.isVisible {
                FindReplaceBar(controller: findController)
                    .zIndex(2)
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.88), value: findController.isVisible)
        .overlay(
            isDragTargeted
                ? RoundedRectangle(cornerRadius: 0)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .allowsHitTesting(false)
                : nil
        )
        .modifier(SelectedDocumentFocusValues(
            isSelected: isSelected,
            editorBridge: editorBridge,
            readerBridge: readerBridge,
            findController: findController
        ))
        .onAppear {
            findController.attach(editorBridge: editorBridge, readerBridge: readerBridge, mode: document.mode)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDragTargeted) { providers in
            handleDrop(providers: providers)
        }
        .onChange(of: document.mode) { oldMode, newMode in
            findController.modeDidChange(to: newMode)

            let sourceSurface: ViewportAnchorSync.Surface = oldMode == .preview
                ? .reader
                : .editor
            let context = anchorContext()
            let anchor = ViewportAnchorSync.capture(
                context: context,
                surface: sourceSurface
            )
            deliverCursor(anchor.sourceCursor, to: newMode)
            let shouldMorph = ModeMorphPolicy.canMorph(
                sourceLength: document.textStorage.length
            )
            if shouldMorph {
                morphRequest = ModeMorphRequest(
                    documentID: document.id,
                    from: oldMode,
                    to: newMode,
                    anchor: anchor
                )
            } else {
                morphRequest = nil
                ModeMorphOverlay.resetSurfaceState(
                    editorBridge: editorBridge,
                    readerBridge: readerBridge,
                    mode: newMode
                )
            }
            ViewportAnchorSync.restore(
                anchor,
                context: context,
                editorDelay: shouldMorph ? 0 : 0.05
            )
        }
        .onChange(of: scrollToHeading) { _, heading in
            guard document.mode == .preview, let heading else { return }
            readerBridge.scrollToHeading(heading)
        }
    }

    /// Hands the captured source cursor to the incoming surface so its first
    /// frame and its focus already have the cursor. The editor takes it now
    /// (its text view is always mounted). The reader takes it now when SwiftUI
    /// has already rebuilt it for the new mode, otherwise at that build; the
    /// order of this handler and the child updates is not guaranteed.
    private func deliverCursor(_ sourceCursor: Int?, to mode: EditMode) {
        guard let sourceCursor else { return }
        switch mode {
        case .edit:
            editorBridge.setSourceCursor(sourceCursor)
        case .preview:
            readerBridge.setPendingSourceCursor(sourceCursor)
        }
    }

    private func anchorContext() -> ViewportAnchorSync.Context {
        ViewportAnchorSync.Context(
            document: document,
            editorBridge: editorBridge,
            readerBridge: readerBridge
        )
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
            DispatchQueue.main.async {
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                document.rawText = text
                document.updateTextMetrics()
                document.fileURL = url
                document.isDirty = false
                document.clearUndoHistory()
                document.headings = MarkdownSourceMap.parse(text).headings
                document.reconcileActiveHeadingWithCurrentContent()
            }
        }
        return true
    }
}

private struct SelectedDocumentFocusValues: ViewModifier {
    let isSelected: Bool
    let editorBridge: EditorBridge
    let readerBridge: ReaderBridge
    let findController: FindController

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.editorBridge, isSelected ? editorBridge : nil)
            .focusedSceneValue(\.readerBridge, isSelected ? readerBridge : nil)
            .focusedSceneValue(\.findController, isSelected ? findController : nil)
    }
}
