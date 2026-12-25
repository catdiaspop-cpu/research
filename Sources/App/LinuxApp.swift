import SwiftUI

@main
struct LinuxApp: App {
    @StateObject private var downloadManager = AlpineDownloadManager()
    @StateObject private var windowManager = WindowManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(downloadManager)
                .environmentObject(windowManager)
        }
    }
}
