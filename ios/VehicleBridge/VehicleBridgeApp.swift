import SwiftUI

@main
struct VehicleBridgeApp: App {
    @AppStorage("dm.themeMode") private var themeModeRaw = DmThemeMode.system.rawValue

    private var resolvedDark: Bool {
        switch DmThemeMode(rawValue: themeModeRaw) ?? .system {
        case .dark: return true
        case .light: return false
        case .system: return false // 由 ContentView 根据 colorScheme 覆盖
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.dm, DmTheme(isDark: resolvedDark))
        }
    }
}
