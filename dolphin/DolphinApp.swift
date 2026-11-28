import SwiftUI

@main
struct DolphinApp: App {
    @State private var manager = DownloadManager()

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
                Button("Show Downloads in Finder") {
                    Platform.open(manager.outputDirectory)
                }
                .keyboardShortcut("l", modifiers: [.command, .option])
            }
        }
        #endif
    }
}
