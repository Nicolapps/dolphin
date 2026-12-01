import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
struct DolphinApp: App {
    @State private var manager = DownloadManager()

    init() {
        #if os(iOS)
        // Before anything reads them: the composer and the share sheet share them.
        DownloadOptions.moveToAppGroup()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(manager)
        }
        #if os(macOS)
        .defaultSize(width: 980, height: 700)
        .commands {
            // There's one library, so one window: no New Window. Closing it leaves the app
            // running, and downloads going; clicking the app in the Dock brings it back.
            CommandGroup(replacing: .newItem) {
                // As in Safari: ⌘L puts the cursor in the link field.
                Button("Open Location…") {
                    focusComposer()
                }
                .keyboardShortcut("l", modifiers: .command)
                Button("Show Downloads in Finder") {
                    Platform.open(manager.outputDirectory)
                }
                .keyboardShortcut("l", modifiers: [.command, .option])
            }
        }
        #endif
    }

    #if os(macOS)
    /// Puts the cursor in the composer's link field, in the toolbar. `@FocusState` doesn't
    /// reach a field there, so this asks the window directly.
    private func focusComposer() {
        let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.toolbar != nil }
        guard let window,
              let field = window.toolbar?.items.lazy.compactMap({ $0.view.flatMap(Self.textField(in:)) }).first
        else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
    }

    private static func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable {
            return field
        }
        return view.subviews.lazy.compactMap(textField(in:)).first
    }
    #endif
}
