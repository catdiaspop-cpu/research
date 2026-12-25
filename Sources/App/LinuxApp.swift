import SwiftUI

@main
struct LinuxApp: App {
    @StateObject private var downloadManager = AlpineDownloadManager()
    @StateObject private var windowManager = WindowManager()

    init() {
        // Crash-recorder: если приложение упадёт вне гостевого запуска, строка
        // о сигнале и pc останется в Documents/crash.log — терминал покажет её при старте.
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            guest_install_crash_recorder(docs.appendingPathComponent("crash.log").path)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(downloadManager)
                .environmentObject(windowManager)
        }
    }
}
