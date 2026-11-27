import Foundation
import SwiftUI

struct SessionRowModel: Identifiable, Equatable {
    let id: String
    var title: String
    var running: Bool
    var updatedAt: Date
    var todoDone: Int?
    var todoTotal: Int?
    var turns: Int?
    var steps: Int?
    var activity: String?
    var cwd: String?
    var workspaceId: String?
    var workspaceTitle: String?
    var preset: String?
    var isSubagent: Bool
    var pendingInput: Bool
    var isPinned: Bool
    var isArchived: Bool

    var displayTitle: String {
        if !title.isEmpty { return title }
        return "会话 " + String(id.prefix(8))
    }

    var subtitle: String? {
        if let activity, !activity.isEmpty { return activity }
        if let cwd, !cwd.isEmpty { return (cwd as NSString).lastPathComponent }
        return nil
    }

    /// 本地搜索匹配（标题 / 目录 / 预设 / 会话 id）
    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let q = query.lowercased()
        if displayTitle.lowercased().contains(q) { return true }
        if let cwd, cwd.lowercased().contains(q) { return true }
        if let workspaceTitle, workspaceTitle.lowercased().contains(q) { return true }
        if let preset, PresetCatalog.displayName(for: preset).lowercased().contains(q) { return true }
        if id.lowercased().contains(q) { return true }
        return false
    }
}

/// 按工作区聚合的一组会话（对应 DSH 网页端侧栏的结构）
struct WorkspaceSection: Identifiable {
    let id: String
    let title: String
    let path: String?
    let isUngrouped: Bool
    var sessions: [SessionRowModel]

    /// 组内是否有会话正在执行
    var isRunning: Bool { sessions.contains(where: \.running) }
    /// 组内是否有会话在等用户输入
    var needsAttention: Bool { sessions.contains(where: \.pendingInput) }
}

/// 会话列表：实时展示每个会话的任务进度。
///
/// 数据来源三路：
///   1. `session/list` —— 会话清单（谁存在、什么时候活跃、投影）
///   2. `session/control` —— 全量投影增量（谁在跑、跑到哪、统计）
///   3. `workspace/follow` —— 工作区归属、归档集合、置顶集合
/// 三路合并后无需轮询即可实时刷新。
@MainActor
final class SessionListViewModel: ObservableObject {
    @Published private(set) var allSessions: [SessionRowModel] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var workspaces: [WorkspaceView] = []
    @Published private(set) var presets: [PresetEntry] = PresetCatalog.fallback
    @Published var query: String = ""
    @Published var showArchived: Bool = false
    /// 缓存快照的保存时间
    @Published private(set) var lastSyncedAt: Date?

    private let server: ServerConfig
    private let database = AppDatabase.shared
    private var api: DSHAPI?

    private var roster: [String: SessionSummary] = [:]
    private var projections: [String: [String: JSONValue]] = [:]
    private var workspaceSessionMap: [String: WorkspaceView] = [:]
    private var archivedIds: Set<String> = []
    private var pinnedIds: [String] = []

    private var controlTask: Task<Void, Never>?
    private var workspaceTask: Task<Void, Never>?

    init(server: ServerConfig) {
        self.server = server
    }

    /// 按搜索词与归档开关过滤后的可见列表
    var visibleSessions: [SessionRowModel] {
        let filtered = allSessions.filter { row in
            row.isArchived == showArchived && row.matches(query)
        }
        // 置顶优先，其次「运行中」优先，最后按最近活跃
        return filtered.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.running != rhs.running { return lhs.running }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    var archivedCount: Int { allSessions.filter(\.isArchived).count }
    var totalCount: Int { allSessions.count }

    /// 按工作区分组后的可见列表（结构对齐 DSH 网页端侧栏）
    var visibleSections: [WorkspaceSection] {
        let visible = visibleSessions
        guard !visible.isEmpty else { return [] }

        var result: [WorkspaceSection] = []
        var grouped: [String: [SessionRowModel]] = [:]
        var ungrouped: [SessionRowModel] = []

        for row in visible {
            if let workspaceId = row.workspaceId {
                grouped[workspaceId, default: []].append(row)
            } else {
                ungrouped.append(row)
            }
        }

        // 按服务端给的工作区顺序输出
        for workspace in workspaces {
            guard let rows = grouped[workspace.workspaceId], !rows.isEmpty else { continue }
            result.append(WorkspaceSection(
                id: workspace.workspaceId,
                title: workspace.title,
                path: workspace.path,
                isUngrouped: false,
                sessions: rows
            ))
        }

        // 兜底：投影里出现但 workspace/follow 还没同步到的工作区
        for (workspaceId, rows) in grouped where !workspaces.contains(where: { $0.workspaceId == workspaceId }) {
            result.append(WorkspaceSection(
                id: workspaceId,
                title: rows.first?.workspaceTitle ?? workspaceId,
                path: rows.first?.cwd,
                isUngrouped: false,
                sessions: rows
            ))
        }

        if !ungrouped.isEmpty {
            result.append(WorkspaceSection(
                id: "__ungrouped__",
                title: "未归入工作区",
                path: nil,
                isUngrouped: true,
                sessions: ungrouped
            ))
        }

        return result
    }

    func attach(api: DSHAPI) {
        self.api = api
    }

    // MARK: - 加载

    func reload() async {
        guard let api else { return }
        isLoading = allSessions.isEmpty
        defer { isLoading = false }
        do {
            async let listTask = api.listSessions()
            async let presetTask = api.listAgentPresets()
            let list = try await listTask
            roster = Dictionary(uniqueKeysWithValues: list.map { ($0.sessionId, $0) })
            if let loaded = try? await presetTask, !loaded.isEmpty {
                presets = loaded
            }
            errorMessage = nil
            rebuild()
            persistSnapshot()
        } catch {
            errorMessage = error.localizedDescription
            loadCachedSnapshot()
        }
    }

    func startLiveUpdates() {
        guard let api else { return }
        controlTask?.cancel()
        workspaceTask?.cancel()

        controlTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await frame in api.control() {
                    if Task.isCancelled { return }
                    switch frame {
                    case .baseline(let all):
                        self.projections = all
                    case .projection(let update):
                        var current = self.projections[update.sessionId] ?? [:]
                        for (k, v) in update.changes {
                            if case .null = v { current.removeValue(forKey: k) } else { current[k] = v }
                        }
                        self.projections[update.sessionId] = current
                    }
                    self.rebuild()
                }
            } catch {
                // 断流交给连接层重连
            }
        }

        workspaceTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await frame in api.followWorkspaces() {
                    if Task.isCancelled { return }
                    self.apply(workspaceFrame: frame)
                }
            } catch {
                // 同上
            }
        }
    }

    func stopLiveUpdates() {
        controlTask?.cancel(); controlTask = nil
        workspaceTask?.cancel(); workspaceTask = nil
    }

    // MARK: - 离线缓存

    /// 把当前列表状态存一份，供离线时展示
    private func persistSnapshot() {
        guard !allSessions.isEmpty || !workspaces.isEmpty else { return }
        let rows = allSessions.map { row in
            SessionCacheModel.Row(
                id: row.id,
                title: row.title,
                running: row.running,
                updatedAt: row.updatedAt.timeIntervalSince1970,
                todoDone: row.todoDone,
                todoTotal: row.todoTotal,
                turns: row.turns,
                steps: row.steps,
                activity: row.activity,
                cwd: row.cwd,
                workspaceId: row.workspaceId,
                workspaceTitle: row.workspaceTitle,
                preset: row.preset,
                isSubagent: row.isSubagent,
                pendingInput: row.pendingInput,
                isPinned: pinnedIds.contains(row.id),
                isArchived: archivedIds.contains(row.id)
            )
        }
        let cachedWorkspaces = workspaces.map {
            SessionCacheModel.Workspace(
                id: $0.workspaceId,
                title: $0.title,
                path: $0.path,
                sessionIds: $0.sessionIds
            )
        }
        let snapshot = SessionCacheModel.Snapshot(
            rows: rows,
            workspaces: cachedWorkspaces,
            archived: Array(archivedIds),
            pinned: pinnedIds,
            savedAt: Date().timeIntervalSince1970
        )
        database.saveSessionSnapshot(serverId: server.id, snapshot: snapshot)
        lastSyncedAt = Date()
    }

    /// 是否已经初始化过（避免每次切回标签页都重读缓存）
    private(set) var didPrepare = false

    /// 首次进入时把缓存准备好；已经有数据就不重复做
    func prepareIfNeeded() {
        guard !didPrepare else { return }
        didPrepare = true
        guard allSessions.isEmpty, roster.isEmpty else { return }
        loadCachedSnapshot()
    }

    /// 用本地快照填满界面（纯读取，不改变「离线」判断）
    func loadCachedSnapshot() {
        guard let snapshot = database.loadSessionSnapshot(serverId: server.id) else {
            // 没有列表快照：至少把「有消息缓存」的会话列出来，能点进去看历史
            let ids = database.cachedSessionIds(serverId: server.id)
            allSessions = ids.map { id in
                SessionRowModel(
                    id: id,
                    title: database.sessionTitle(serverId: server.id, sessionId: id) ?? "",
                    running: false,
                    updatedAt: Date(timeIntervalSince1970: 0),
                    todoDone: nil, todoTotal: nil, turns: nil, steps: nil,
                    activity: nil, cwd: nil,
                    workspaceId: nil, workspaceTitle: nil, preset: nil,
                    isSubagent: false, pendingInput: false,
                    isPinned: false, isArchived: false
                )
            }
            return
        }

        lastSyncedAt = Date(timeIntervalSince1970: snapshot.savedAt)
        archivedIds = Set(snapshot.archived)
        pinnedIds = snapshot.pinned
        workspaces = snapshot.workspaces.map {
            WorkspaceView(
                workspaceId: $0.id,
                path: $0.path,
                title: $0.title,
                sessionIds: $0.sessionIds
            )
        }
        rebuildWorkspaceMap()

        allSessions = snapshot.rows.map { row in
            SessionRowModel(
                id: row.id,
                title: row.title,
                running: false,          // 离线时不显示「执行中」，避免误导
                updatedAt: Date(timeIntervalSince1970: row.updatedAt),
                todoDone: row.todoDone,
                todoTotal: row.todoTotal,
                turns: row.turns,
                steps: row.steps,
                activity: row.activity,
                cwd: row.cwd,
                workspaceId: row.workspaceId,
                workspaceTitle: row.workspaceTitle,
                preset: row.preset,
                isSubagent: row.isSubagent,
                pendingInput: row.pendingInput,
                isPinned: row.isPinned,
                isArchived: row.isArchived
            )
        }
    }

    // MARK: - 合并

    private func apply(workspaceFrame: WorkspaceFollowFrame) {
        switch workspaceFrame {
        case .baseline(let b), .replace(let b):
            workspaces = b.items
            archivedIds = Set(b.archivedSessionIds)
            pinnedIds = b.pinnedSessionIds
            rebuildWorkspaceMap()
        case .upsert(let w):
            if let idx = workspaces.firstIndex(where: { $0.workspaceId == w.workspaceId }) {
                workspaces[idx] = w
            } else {
                workspaces.append(w)
            }
            rebuildWorkspaceMap()
        case .remove(let id):
            workspaces.removeAll { $0.workspaceId == id }
            rebuildWorkspaceMap()
        case .order(let ids):
            var ordered: [WorkspaceView] = []
            for id in ids {
                if let w = workspaces.first(where: { $0.workspaceId == id }) { ordered.append(w) }
            }
            for w in workspaces where !ids.contains(w.workspaceId) { ordered.append(w) }
            workspaces = ordered
            rebuildWorkspaceMap()
        case .archived(let ids):
            archivedIds = Set(ids)
        case .pinned(let ids):
            pinnedIds = ids
        }
        rebuild()
        persistSnapshot()
    }

    private func rebuildWorkspaceMap() {
        var map: [String: WorkspaceView] = [:]
        for w in workspaces {
            for sid in w.sessionIds { map[sid] = w }
        }
        workspaceSessionMap = map
    }

    private func rebuild() {
        var rows: [SessionRowModel] = []
        for (sessionId, summary) in roster {
            let proj = projections[sessionId] ?? summary.projectionValues
            let metrics = SessionMetrics(values: proj)
            let workspace = workspaceSessionMap[sessionId]
            let todo = proj.dshTodoCounts

            rows.append(SessionRowModel(
                id: sessionId,
                title: metrics.title ?? summary.projectionTitle ?? "",
                running: summary.running || proj.dshRunning,
                updatedAt: summary.updatedAt,
                todoDone: todo?.done,
                todoTotal: todo?.total,
                turns: metrics.stats?.turns,
                steps: metrics.stats?.steps,
                activity: proj.dshActivityText,
                cwd: summary.cwd ?? workspace?.path,
                workspaceId: workspace?.workspaceId,
                workspaceTitle: workspace?.title,
                preset: metrics.agentPreset,
                isSubagent: summary.isSubagent,
                pendingInput: proj["pendingInput"]?.arrayValue?.isEmpty == false
                    || (proj["userQuestions"]?.arrayValue?.isEmpty == false),
                isPinned: pinnedIds.contains(sessionId),
                isArchived: archivedIds.contains(sessionId)
            ))
        }
        allSessions = rows
    }

    // MARK: - 操作

    func rename(_ sessionId: String, title: String) async {
        guard let api else { return }
        do {
            try await api.rename(sessionId: sessionId, title: title)
            if var summary = roster[sessionId] {
                summary.projectionTitle = title
                roster[sessionId] = summary
            }
            rebuild()
        } catch {
            errorMessage = "重命名失败：\(error.localizedDescription)"
        }
    }

    func archive(_ sessionId: String) async {
        guard let api else { return }
        // 本地先动，界面即时反馈；失败再回滚
        let previous = archivedIds
        archivedIds.insert(sessionId)
        rebuild()
        do {
            let ids = try await api.archiveSession(sessionId: sessionId, stopActivity: true)
            archivedIds = Set(ids)
        } catch {
            archivedIds = previous
            errorMessage = "归档失败：\(error.localizedDescription)"
        }
        rebuild()
    }

    func unarchive(_ sessionId: String) async {
        guard let api else { return }
        let previous = archivedIds
        archivedIds.remove(sessionId)
        rebuild()
        do {
            let ids = try await api.unarchiveSession(sessionId: sessionId)
            archivedIds = Set(ids)
        } catch {
            archivedIds = previous
            errorMessage = "恢复失败：\(error.localizedDescription)"
        }
        rebuild()
    }

    func togglePin(_ sessionId: String) async {
        guard let api else { return }
        let wasPinned = pinnedIds.contains(sessionId)
        let previous = pinnedIds
        if wasPinned {
            pinnedIds.removeAll { $0 == sessionId }
        } else {
            pinnedIds.insert(sessionId, at: 0)
        }
        rebuild()
        do {
            if wasPinned {
                pinnedIds = try await api.unpinSession(sessionId: sessionId)
            } else {
                pinnedIds = try await api.pinSession(sessionId: sessionId)
            }
        } catch {
            pinnedIds = previous
            errorMessage = (wasPinned ? "取消置顶失败：" : "置顶失败：") + error.localizedDescription
        }
        rebuild()
    }

    func createSession(workspaceId: String?, preset: String?) async throws -> String {
        guard let api else {
            throw DSHRemoteError(code: "gateway/internal", message: "尚未连接")
        }
        return try await api.createSession(workspaceId: workspaceId, agentPreset: preset)
    }

    var defaultWorkspaceId: String? { workspaces.first?.workspaceId }

    func clearError() { errorMessage = nil }
}