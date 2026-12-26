import Sparkle
import SwiftUI

struct MarkfopsCommands: Commands {
    let coordinator: DocumentCoordinator
    let updaterController: SPUStandardUpdaterController

    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.documentStore) private var store
    @FocusedValue(\.sidebarVisibility) private var sidebarVisibility
    @FocusedValue(\.findController) private var findController

    private var activeMode: EditMode? {
        store?.activeDocument?.mode
    }

    private var canFind: Bool {
        activeMode != nil
    }

    private var canReplace: Bool {
        activeMode == .edit
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                updaterController.checkForUpdates(nil)
            }
        }

        // MARK: File menu
        CommandGroup(replacing: .newItem) {
            Button("New") {
                store?.newDocument()
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("New Tab") {
                store?.newDocument()
            }
            .keyboardShortcut("t", modifiers: .command)

            Button("New Window") {
                openDocumentWindow()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button("Open…") {
                openFile()
            }
            .keyboardShortcut("o", modifiers: .command)
        }

        CommandGroup(after: .newItem) {
            Menu("Open Recent") {
                let recents = NSDocumentController.shared.recentDocumentURLs
                if recents.isEmpty {
                    Text("No Recent Documents").foregroundColor(.secondary)
                } else {
                    ForEach(recents.prefix(10), id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) {
                            store?.coordinator?.open(
                                url: url, preferredWindowID: store?.windowID
                            )
                        }
                    }
                    Divider()
                    Button("Clear Menu") {
                        NSDocumentController.shared.clearRecentDocuments(nil)
                    }
                }
            }
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save") {
                guard let doc = store?.activeDocument else { return }
                store?.savePresentingError(doc)
            }
            .keyboardShortcut("s", modifiers: .command)

            Button("Save As…") {
                guard let doc = store?.activeDocument else { return }
                store?.saveAsPresentingError(doc)
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])

            Button("Duplicate") {
                guard let doc = store?.activeDocument else { return }
                store?.duplicate(doc)
            }
            .keyboardShortcut("s", modifiers: [.command, .option])

            Button("Rename…") {
                guard let doc = store?.activeDocument else { return }
                store?.rename(doc)
            }

            Button("Move To…") {
                guard let doc = store?.activeDocument else { return }
                store?.moveTo(doc)
            }

            Divider()

            Button("Revert to Saved") {
                guard let doc = store?.activeDocument else { return }
                store?.revertToSaved(doc)
            }
            .disabled(store?.activeDocument?.fileURL == nil || store?.activeDocument?.isDirty == false)

            Divider()

            Button("Print…") {
                NSApp.sendAction(#selector(NSView.printView(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("p", modifiers: .command)

            Button("Export as PDF…") {
                guard let doc = store?.activeDocument else { return }
                store?.exportAsPDF(doc)
            }

            Divider()

            Button(store?.documents.isEmpty ?? true ? "Close Window" : "Close Tab") {
                if let s = store, !s.documents.isEmpty, let id = s.activeID {
                    s.close(id: id)
                } else {
                    store?.closeWindow()
                }
            }
            .keyboardShortcut("w", modifiers: .command)

            Button("Close Window") {
                store?.closeWindow()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
        }

        // MARK: Find (Edit menu, after pasteboard group)
        CommandGroup(after: .pasteboard) {
            Menu("Find") {
                Button("Find…") { triggerFinder(.showFindInterface) }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(!canFind)

                Button("Find and Replace…") { triggerFinder(.showReplaceInterface) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(!canReplace)

                Divider()

                Button("Find Next") { triggerFinder(.nextMatch) }
                    .keyboardShortcut("g", modifiers: .command)
                    .disabled(!canFind)

                Button("Find Previous") { triggerFinder(.previousMatch) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(!canFind)

                Button("Use Selection for Find") { triggerFinder(.setSearchString) }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!canReplace)
            }
        }

        // MARK: View menu — inject after the built-in toolbar group to avoid creating a duplicate "View" menu
        CommandGroup(after: .toolbar) {
            Button("Toggle Edit / Preview") {
                guard let doc = store?.activeDocument else { return }
                doc.mode = doc.mode == .edit ? .preview : .edit
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])

            Button(sidebarVisibility?.wrappedValue == .detailOnly ? "Show Sidebar" : "Hide Sidebar") {
                withAnimation(.spring(duration: 0.22)) {
                    if sidebarVisibility?.wrappedValue == .detailOnly {
                        sidebarVisibility?.wrappedValue = .all
                    } else {
                        sidebarVisibility?.wrappedValue = .detailOnly
                    }
                }
            }
            .keyboardShortcut("\\", modifiers: .command)

            Divider()

            Button("Next Tab") {
                store?.selectNext()
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])

            Button("Previous Tab") {
                store?.selectPrevious()
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])

            Divider()

            Button("Increase Font Size") {
                let size = UserDefaults.standard.double(forKey: "editorFontSize")
                UserDefaults.standard.set(min((size > 0 ? size : 15) + 1, 32), forKey: "editorFontSize")
            }
            .keyboardShortcut("+", modifiers: .command)

            Button("Decrease Font Size") {
                let size = UserDefaults.standard.double(forKey: "editorFontSize")
                UserDefaults.standard.set(max((size > 0 ? size : 15) - 1, 10), forKey: "editorFontSize")
            }
            .keyboardShortcut("-", modifiers: .command)
        }

        // MARK: Format menu
        CommandMenu("Format") {
            Button("Paragraph") {
                applyHeading(level: 0)
            }
            .keyboardShortcut("0", modifiers: [.command, .option])

            Button("Heading 1") {
                applyHeading(level: 1)
            }
            .keyboardShortcut("1", modifiers: [.command, .option])

            Button("Heading 2") {
                applyHeading(level: 2)
            }
            .keyboardShortcut("2", modifiers: [.command, .option])

            Button("Heading 3") {
                applyHeading(level: 3)
            }
            .keyboardShortcut("3", modifiers: [.command, .option])

            Divider()

            Button("Bold") {
                NSApp.sendAction(#selector(NSTextView.wrapBold), to: nil, from: nil)
            }
            .keyboardShortcut("b", modifiers: .command)

            Button("Italic") {
                NSApp.sendAction(#selector(NSTextView.wrapItalic), to: nil, from: nil)
            }
            .keyboardShortcut("i", modifiers: .command)

            Button("Inline Code") {
                NSApp.sendAction(#selector(NSTextView.wrapCode), to: nil, from: nil)
            }
            .keyboardShortcut("k", modifiers: [.command, .option])

            Divider()

            // Paste and Match Style — strips RTF/rich formatting, inserts plain text.
            // In Edit mode this is handled natively by NSTextView.
            Button("Paste and Match Style") {
                NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("v", modifiers: [.command, .option, .shift])
        }
    }

    private func openDocumentWindow() {
        let present: (UUID) -> Void = { id in
            openWindow(id: "document", value: id)
        }
        coordinator.install(openWindow: present)

        if !coordinator.presentInitialSceneIfNeeded() {
            coordinator.newWindow()
        }
    }

    /// Forwards a text finder action to the first responder regardless of current focus.
    private func triggerFinder(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface:
            findController?.showFind()
        case .showReplaceInterface:
            findController?.showReplace()
        case .nextMatch:
            findController?.findNext()
        case .previousMatch:
            findController?.findPrevious()
        case .setSearchString:
            findController?.useSelectionForFind()
        default:
            break
        }
    }

    private func applyHeading(level: Int) {
        let selector: Selector
        switch level {
        case 0:
            selector = #selector(NSTextView.applyParagraph)
        case 1:
            selector = #selector(NSTextView.applyHeading1)
        case 2:
            selector = #selector(NSTextView.applyHeading2)
        default:
            selector = #selector(NSTextView.applyHeading3)
        }
        NSApp.sendAction(selector, to: nil, from: nil)
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            .init(filenameExtension: "md")!,
            .init(filenameExtension: "markdown")!,
            .plainText
        ]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        store?.coordinator?.open(urls: panel.urls, preferredWindowID: store?.windowID)
    }
}

// MARK: - NSTextView formatting selectors

extension NSTextView {
    @objc func wrapBold() {
        (self as? MarkdownNSTextView)?.wrapSelection(prefix: "**", suffix: "**")
        (self as? ReaderNSTextView)?.wrapSelection(prefix: "**", suffix: "**")
    }
    @objc func wrapItalic() {
        (self as? MarkdownNSTextView)?.wrapSelection(prefix: "*", suffix: "*")
        (self as? ReaderNSTextView)?.wrapSelection(prefix: "*", suffix: "*")
    }
    @objc func wrapCode() {
        (self as? MarkdownNSTextView)?.wrapSelection(prefix: "`", suffix: "`")
        (self as? ReaderNSTextView)?.wrapSelection(prefix: "`", suffix: "`")
    }
    @objc func applyParagraph() {
        dispatchHeading(level: 0)
    }
    @objc func applyHeading1() {
        dispatchHeading(level: 1)
    }
    @objc func applyHeading2() {
        dispatchHeading(level: 2)
    }
    @objc func applyHeading3() {
        dispatchHeading(level: 3)
    }
    private func dispatchHeading(level: Int) {
        (self as? MarkdownNSTextView)?.applyHeading(level: level)
        (self as? ReaderNSTextView)?.applyHeading(level: level)
    }
}
