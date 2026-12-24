import SwiftUI

@main
struct ImmichCullMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var settings = SettingsStore()
    @State private var stats = StatsStore()

    var body: some Scene {
        WindowGroup {
            RootMacView()
                .environment(settings)
                .environment(stats)
                .frame(minWidth: 900, minHeight: 600)
        }
        .commands {
            CullCommands()
        }

        Settings {
            SettingsWindow()
                .environment(settings)
                .environment(stats)
                .preferredColorScheme(settings.appearance.colorScheme)
                .frame(width: 640, height: 500)
        }
    }
}
