import SwiftUI

@main
struct DSHClientApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearanceMode") private var appearanceRaw = AppearanceMode.system.rawValue
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .preferredColorScheme(
                    AppearanceMode(rawValue: appearanceRaw)?.colorScheme ?? nil
                )
                .onChange(of: scenePhase) { phase in
                    switch phase {
                    case .background:
                        // 退后台：预约一次后台刷新，用来补发后台期间的通知
                        BackgroundRefresher.schedule()
                    case .active:
                        // 回到前台：核对一下通知权限有没有被系统改过
                        Task { await NotificationService.shared.refreshAuthorizationStatus() }
                    default:
                        break
                    }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        MainTabView()
    }
}

// MARK: - AppDelegate

/// 只做一件系统级的事：登记后台刷新任务。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BackgroundRefresher.register()
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        BackgroundRefresher.schedule()
    }
}
