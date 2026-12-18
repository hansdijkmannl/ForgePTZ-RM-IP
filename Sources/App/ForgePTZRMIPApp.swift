import AppKit
import SwiftUI

enum AppInfo {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? ProcessInfo.processInfo.processName
}

@main
struct ForgePTZRMIPApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            ContentView()
                .environment(model)
                .onAppear { delegate.model = model }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 940, height: 820)
        .commands {
            CommandGroup(replacing: .help) {
                Button("\(AppInfo.name) Help") { Support.open(Support.readme) }
                Divider()
                SupportLinks()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    /// Always dark, whatever the system setting: it's used next to video gear.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    /// tcpdump is a child process that would outlive the app.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.stopAll() }
    }
}
