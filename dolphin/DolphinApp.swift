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
                    NotificationCenter.default.post(name: .editComposerLink, object: nil)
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
}
