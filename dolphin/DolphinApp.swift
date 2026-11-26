import SwiftUI

@main
struct DolphinApp: App {
    @State private var manager = DownloadManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(manager)
        }
    }
}
