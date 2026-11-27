import SwiftUI

/// 主结构：三个标签页 —— 消息 / 连接 / 设置。
///
/// 旧版只有单服务端，所以「连接」和「设置」可以塞在页面里；
/// 现在一个客户端要对多个服务端，连接管理必须独立成一页。
struct MainTabView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var notifications = NotificationService.shared
    @State private var selection: Tab = .messages

    enum Tab: Hashable {
        case messages
        case connection
        case settings
    }

    var body: some View {
        TabView(selection: $selection) {
            messagesTab
                .tabItem {
                    Label("消息", systemImage: "bubble.left.and.bubble.right.fill")
                }
                .tag(Tab.messages)
                .badge(pendingAskCount)

            ServerListView()
                .tabItem {
                    Label("连接", systemImage: "antenna.radiowaves.left.and.right")
                }
                .tag(Tab.connection)

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
                .tag(Tab.settings)
        }
        .tint(Color.accentColor)
        .task {
            // 所有服务端同时保持连接：通知要覆盖全部服务端
            appState.connectAllServers()
            await NotificationService.shared.requestAuthorizationIfNeeded()
        }
        .onChange(of: notifications.pendingRoute) { route in
            guard let route else { return }
            selection = .messages
            appState.handleNotificationRoute(serverId: route.serverId, sessionId: route.sessionId)
            notifications.pendingRoute = nil
        }
    }

    // MARK: - 消息页

    @ViewBuilder
    private var messagesTab: some View {
        if let server = appState.activeServer {
            SessionListView(server: server, onChangeServer: { selection = .connection })
                .id(server.id)
        } else {
            NavigationStack {
                EmptyStateView(
                    title: "还没有连接的服务端",
                    systemImage: "antenna.radiowaves.left.and.right",
                    message: "先到「连接」页添加一个 DeepSeek Harness 服务端，登录后就能在这里收发任务。"
                ) {
                    Button("去连接") { selection = .connection }
                        .buttonStyle(.borderedProminent)
                }
                .navigationTitle("消息")
            }
        }
    }

    /// 所有服务端待处理的审批/提问总数，用作角标
    private var pendingAskCount: Int {
        appState.connections.values.reduce(0) { $0 + $1.remoteEvents.pendingAsks.count }
    }
}