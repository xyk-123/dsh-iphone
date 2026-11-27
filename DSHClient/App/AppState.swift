import SwiftUI
import Combine

/// 全局状态：服务端清单 + 当前激活连接。
@MainActor
final class AppState: ObservableObject {
    @Published var servers: [ServerConfig] = []
    @Published var activeServerId: String?
    @Published private(set) var connections: [String: ServerConnection] = [:]

    private let database = AppDatabase.shared
    /// 各服务端连接的状态变化，转发给订阅 AppState 的视图
    private var connectionObservers: [String: AnyCancellable] = [:]
    /// 多服务端值守：负责跨服务端的任务完成/待确认通知
    let monitor = FleetMonitor()

    init() {
        servers = database.loadServers()
        purgeLegacyTestData()
        activateDefaultServerIfNeeded()
        Task { await NotificationService.shared.requestAuthorizationIfNeeded() }
    }

    /// 让所有服务端保持连接。
    ///
    /// 通知功能必须全连：只有全都在线，才能在任何服务端跑完任务时都弹提醒。
    /// 界面仍然只显示「当前激活」的那一个。
    func connectAllServers() {
        for server in servers {
            let connection = connections[server.id] ?? ServerConnection(server: server)
            connections[server.id] = connection
            observe(connection, for: server)
            Task { await connection.ensureConnected() }
        }
    }

    /// 启动后自动连上默认服务端，这样进「消息」页就有内容
    private func activateDefaultServerIfNeeded() {
        guard activeServerId == nil, !servers.isEmpty else { return }

        if let marked = servers.first(where: \.isDefault) {
            activate(marked)
            return
        }
        // 一个默认都没标（老数据或刚加完）→ 把第一个设为默认，保证界面上有黄色标记
        if let first = servers.first {
            setDefaultServer(first)
        }
    }

    /// 设置默认服务端（同时立即切过去）
    func setDefaultServer(_ server: ServerConfig) {
        for index in servers.indices {
            servers[index].isDefault = (servers[index].id == server.id)
        }
        database.setDefaultServer(id: server.id)
        activate(server)
    }

    var defaultServer: ServerConfig? {
        servers.first(where: \.isDefault)
    }

    /// 清理旧测试版遗留在本机的预置服务端。
    ///
    /// 测试版曾把一条带测试凭据的服务端写进数据库；正式版启动时把它删掉，
    /// 避免设备上继续留着一个预设条目。只按固定 id 精确删除，
    /// 不会碰用户自己添加的服务端。
    private func purgeLegacyTestData() {
        let legacyId = "test-seed-egame"
        guard servers.contains(where: { $0.id == legacyId }) else { return }
        servers.removeAll { $0.id == legacyId }
        database.deleteServer(id: legacyId)
    }

    var activeServer: ServerConfig? {
        guard let id = activeServerId else { return nil }
        return servers.first { $0.id == id }
    }

    var activeConnection: ServerConnection? {
        guard let id = activeServerId else { return nil }
        return connections[id]
    }

    // MARK: - 服务端管理

    func addServer(_ server: ServerConfig) {
        var s = server
        s.sortOrder = (servers.map(\.sortOrder).max() ?? 0) + 1
        // 第一个服务端自动成为默认
        if servers.isEmpty {
            s.isDefault = true
        }
        servers.append(s)
        database.saveServer(s)
        if s.isDefault {
            database.setDefaultServer(id: s.id)
        }
    }

    func updateServer(_ server: ServerConfig) {
        if let idx = servers.firstIndex(where: { $0.id == server.id }) {
            servers[idx] = server
        } else {
            servers.append(server)
        }
        database.saveServer(server)
        // 配置变了就作废旧连接
        connections[server.id]?.stop()
        connections[server.id] = nil
        if activeServerId == server.id {
            // 保持选中，下次进入会重新连
        }
    }

    func deleteServer(_ server: ServerConfig) {
        connections[server.id]?.stop()
        connections[server.id] = nil
        connectionObservers[server.id] = nil
        monitor.stop(serverId: server.id)
        servers.removeAll { $0.id == server.id }
        database.deleteServer(id: server.id)

        if activeServerId == server.id {
            activeServerId = nil
        }
        // 删掉的是默认项时，把默认交给剩下的第一个
        if server.isDefault, let next = servers.first {
            setDefaultServer(next)
        }
    }

    // MARK: - 连接

    /// 激活某个服务端，并确保连接已建立
    func activate(_ server: ServerConfig) {
        activeServerId = server.id
        let connection = connections[server.id] ?? ServerConnection(server: server)
        connections[server.id] = connection

        // ServerConnection 是独立的 ObservableObject，AppState 不会自动转发它的变化。
        // 不转发的话，视图读到的 phase 永远是创建时那一刻的值 —— 表现为
        // 「连上了但界面还显示离线」「重连后不刷新」。
        observe(connection, for: server)

        if connection.phase.isReady {
            monitor.start(server: server, connection: connection)
        }

        if connection.phase.isReady { return }
        if case .connecting = connection.phase { return }
        if case .authenticating = connection.phase { return }

        Task { await connection.ensureConnected() }
    }

    /// 注册连接的观察：状态转发 + 就绪后启动值守
    private func observe(_ connection: ServerConnection, for server: ServerConfig) {
        guard connectionObservers[server.id] == nil else { return }
        let id = server.id

        // 转发给订阅 AppState 的视图（objectWillChange 在赋值前发出，
        // 只用来通知「界面该重算了」，不适合用来读状态）
        connectionObservers[id] = connection.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }

        // 就绪判断必须用投影值：projected value 携带的是新值
        _ = connection.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                guard phase.isReady, let self else { return }
                self.monitor.start(server: server, connection: connection)
            }
    }

    /// 通知点开后要打开的会话（SessionListView 监听后消费）
    @Published var pendingSessionId: String?

    /// 处理通知跳转：切到对应服务端并记住要打开的会话
    func handleNotificationRoute(serverId: String, sessionId: String) {
        if let server = servers.first(where: { $0.id == serverId }) {
            activate(server)
        }
        pendingSessionId = sessionId
    }

    func connection(for serverId: String) -> ServerConnection? {
        connections[serverId]
    }

    func deactivate() {
        activeServerId = nil
    }

    func shutdownAll() {
        for (_, c) in connections { c.stop() }
        connections.removeAll()
        connectionObservers.removeAll()
        monitor.stopAll()
    }
}