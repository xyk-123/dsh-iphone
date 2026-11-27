import Foundation
import Combine

/// 多服务端值守：为每个已连接的服务端盯住会话状态，负责发通知。
///
/// 数据来源只有两条，都不需要为每个会话单独开订阅：
///   - `session/control`：所有会话的投影增量，能看出「谁在跑」和「谁在等输入」
///   - `$events` 的 waterfall：审批/提问的实时请求，能拿到具体问题文案
@MainActor
final class FleetMonitor: ObservableObject {

    /// 每个会话的投影值（原样保留，才能正确合并增量）
    private struct SessionState {
        var values: [String: JSONValue]
    }

    private var sessions: [String: [String: SessionState]] = [:]   // serverId -> sessionId -> state
    private var controlTasks: [String: Task<Void, Never>] = [:]
    private var askObservers: [String: AnyCancellable] = [:]
    private var notifiedAskIds: Set<String> = []

    private let database = AppDatabase.shared
    private let defaults = UserDefaults.standard
    private let storageKey = "monitor.knownState.v1"

    /// 落盘的已知状态：key = "serverId|sessionId"
    /// 有了它，App 被杀掉再起来也能对比出「上一次在跑、现在不跑了」→ 补发完成通知。
    private struct KnownState: Codable {
        var running: Bool
        var pending: Bool
        var title: String
    }

    // MARK: - 生命周期

    /// 已在值守的服务端，避免重复订阅
    private var activeServers: Set<String> = []

    func start(server: ServerConfig, connection: ServerConnection) {
        guard !activeServers.contains(server.id) else { return }
        guard let api = connection.api else { return }
        activeServers.insert(server.id)

        sessions[server.id] = [:]
        observeControl(server: server, api: api)
        observeAsks(server: server, connection: connection)
    }

    func stop(serverId: String) {
        activeServers.remove(serverId)
        controlTasks[serverId]?.cancel()
        controlTasks[serverId] = nil
        askObservers[serverId] = nil
        sessions[serverId] = nil
    }

    func stopAll() {
        for id in Array(controlTasks.keys) { stop(serverId: id) }
        activeServers.removeAll()
        notifiedAskIds.removeAll()
    }

    // MARK: - 状态跃迁判断（纯函数，便于单测）

    /// 一次状态观察后该发什么通知
    struct Transitions: OptionSet {
        let rawValue: Int
        static let finished = Transitions(rawValue: 1 << 0)
        static let needsInput = Transitions(rawValue: 1 << 1)
    }

    /// 对比「上次已知状态」和「现在」，决定要发哪些通知。
    ///
    /// 规则（和微信那种「跑完了告诉你」一致）：
    ///   - 上次在跑、现在不跑 → 任务完成
    ///   - 上次没等、现在在等 → 需要确认
    ///   - 第一次见到这个会话（无历史）→ 不发，避免启动时把历史状态当成新事件轰炸
    static func transitions(
        previousRunning: Bool?,
        previousPending: Bool?,
        running: Bool,
        pending: Bool
    ) -> Transitions {
        var result: Transitions = []
        guard previousRunning != nil || previousPending != nil else { return result }

        if let previousRunning, previousRunning, !running {
            result.insert(.finished)
        }
        if let previousPending, !previousPending, pending {
            result.insert(.needsInput)
        }
        return result
    }

    // MARK: - 已知状态持久化

    private func loadKnown() -> [String: KnownState] {
        guard let data = defaults.data(forKey: storageKey),
              let map = try? JSONDecoder().decode([String: KnownState].self, from: data) else {
            return [:]
        }
        return map
    }

    private func saveKnown(_ map: [String: KnownState]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private func key(serverId: String, sessionId: String) -> String {
        "\(serverId)|\(sessionId)"
    }

    // MARK: - 会话状态跃迁

    private func observeControl(server: ServerConfig, api: DSHAPI) {
        controlTasks[server.id] = Task { [weak self] in
            guard let self else { return }
            do {
                for try await frame in api.control() {
                    if Task.isCancelled { return }
                    self.apply(frame: frame, server: server)
                }
            } catch {
                // 断流由连接层负责重连
            }
        }
    }

    private func apply(frame: SessionControlFrame, server: ServerConfig) {
        switch frame {
        case .baseline(let all):
            // 首帧只是建基线，不因为「本来就在跑」而弹通知
            var fresh: [String: SessionState] = [:]
            var known = loadKnown()

            for (sessionId, values) in all {
                fresh[sessionId] = SessionState(values: values)
                let running = values.dshRunning
                let pending = hasPendingInput(values)
                let title = values.dshTitle
                    ?? fallbackTitle(server: server, sessionId: sessionId)
                let k = key(serverId: server.id, sessionId: sessionId)

                let previous = known[k]
                let changes = Self.transitions(
                    previousRunning: previous?.running,
                    previousPending: previous?.pending,
                    running: running,
                    pending: pending
                )
                if changes.contains(.finished) {
                    NotificationService.shared.notifyTaskFinished(
                        serverName: server.name,
                        serverId: server.id,
                        sessionId: sessionId,
                        sessionTitle: title,
                        preview: nil
                    )
                }
                if changes.contains(.needsInput) {
                    NotificationService.shared.notifyNeedsInput(
                        serverName: server.name,
                        serverId: server.id,
                        sessionId: sessionId,
                        sessionTitle: title,
                        question: nil
                    )
                }
                known[k] = KnownState(running: running, pending: pending, title: title)
            }
            saveKnown(known)
            sessions[server.id] = fresh

        case .projection(let update):
            var current = sessions[server.id] ?? [:]
            let previous = current[update.sessionId]

            // 增量合并到上一份投影值上
            var merged = previous?.values ?? [:]
            for (key, value) in update.changes {
                if case .null = value { merged.removeValue(forKey: key) } else { merged[key] = value }
            }

            let wasRunning = previous?.values.dshRunning ?? false
            let wasPending = previous.map { hasPendingInput($0.values) } ?? false
            let running = merged.dshRunning
            let pending = hasPendingInput(merged)
            let title = merged.dshTitle
                ?? fallbackTitle(server: server, sessionId: update.sessionId)

            let changes = Self.transitions(
                previousRunning: previous == nil ? nil : wasRunning,
                previousPending: previous == nil ? nil : wasPending,
                running: running,
                pending: pending
            )
            if changes.contains(.finished) {
                NotificationService.shared.notifyTaskFinished(
                    serverName: server.name,
                    serverId: server.id,
                    sessionId: update.sessionId,
                    sessionTitle: title,
                    preview: nil
                )
            }
            if changes.contains(.needsInput) {
                NotificationService.shared.notifyNeedsInput(
                    serverName: server.name,
                    serverId: server.id,
                    sessionId: update.sessionId,
                    sessionTitle: title,
                    question: nil
                )
            }

            current[update.sessionId] = SessionState(values: merged)
            sessions[server.id] = current

            // 记录最新状态，供下次启动/后台唤醒对比
            var known = loadKnown()
            known[key(serverId: server.id, sessionId: update.sessionId)] = KnownState(
                running: running, pending: pending, title: title
            )
            saveKnown(known)
        }
    }

    /// 投影里判断「是否在等用户输入」
    private func hasPendingInput(_ values: [String: JSONValue]) -> Bool {
        if let list = values["pendingInput"]?.arrayValue, !list.isEmpty { return true }
        if let questions = values["userQuestions"]?.arrayValue, !questions.isEmpty { return true }
        return false
    }

    private func fallbackTitle(server: ServerConfig, sessionId: String) -> String {
        database.sessionTitle(serverId: server.rawAddress, sessionId: sessionId)
            ?? String(sessionId.prefix(12))
    }

    // MARK: - 审批 / 提问通知

    private func observeAsks(server: ServerConfig, connection: ServerConnection) {
        askObservers[server.id] = connection.remoteEvents.$pendingAsks
            .receive(on: RunLoop.main)
            .sink { [weak self] asks in
                guard let self else { return }
                for ask in asks {
                    let key = "\(server.id)|\(ask.eventId)"
                    guard !self.notifiedAskIds.contains(key) else { continue }
                    self.notifiedAskIds.insert(key)

                    let title = self.sessions[server.id]?[ask.agentId]?.values.dshTitle
                        ?? self.fallbackTitle(server: server, sessionId: ask.agentId)
                    let question = ask.primaryQuestion?.titleText

                    NotificationService.shared.notifyNeedsInput(
                        serverName: server.name,
                        serverId: server.id,
                        sessionId: ask.agentId,
                        sessionTitle: title,
                        question: question
                    )
                }
                // 已消失的请求从去重表里清掉，避免无限增长
                if asks.isEmpty {
                    self.notifiedAskIds = self.notifiedAskIds.filter { !$0.hasPrefix(server.id + "|") }
                }
            }
    }
}