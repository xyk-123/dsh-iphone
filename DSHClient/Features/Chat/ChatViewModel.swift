import Foundation
import SwiftUI

/// 单个会话的聊天状态机。
///
/// 三个关键设计（对应旧客户端的三个毛病）：
///
/// 1. **进入即最新** —— 不等历史接口从头拉，直接打开 `session/follow`，
///    首帧 `snapshot` 带的就是最新一批记录 + 投影 + 正在生成的流。
/// 2. **历史连续向前翻** —— 翻页用当前最早 seq 作 `beforeSeq`，拿紧邻的前一页。
/// 3. **不轮询** —— 进入之后所有更新走同一条 WebSocket 推送。
@MainActor
final class ChatViewModel: ObservableObject {

    // MARK: - 对外状态

    @Published private(set) var items: [ChatItem] = []
    @Published private(set) var progress = SessionProgress.empty
    @Published private(set) var metrics = SessionMetrics()
    @Published private(set) var state = SessionState.idle
    @Published private(set) var hasMoreHistory = false
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var isSending = false
    @Published private(set) var isWaitingFirstFrame = true
    @Published private(set) var connectionIssue: String?
    @Published private(set) var liveMessage = LiveMessage()
    @Published var errorMessage: String?

    /// 待发送的图片
    @Published private(set) var pendingImages: [PendingImage] = []
    /// 模型目录与当前选择
    @Published private(set) var catalog: ModelCatalog?
    @Published private(set) var currentSelection: ModelSelection?
    @Published private(set) var isLoadingCatalog = false

    private(set) var title: String

    let attachments: AttachmentLoader

    // MARK: - 内部

    private let server: ServerConfig
    private let sessionId: String
    private let database = AppDatabase.shared

    private var api: DSHAPI?
    /// 绑定到连接对象：断线重连后 ServerConnection 会换新的 DSHAPI，
    /// 这里必须动态取，否则重连后聊天页会一直用着已经作废的旧连接。
    private weak var boundConnection: ServerConnection?
    private var followTask: Task<Void, Never>?
    private var projectionTask: Task<Void, Never>?

    private var oldestSeq: Int?
    private var newestSeq = 0
    private var pendingLocal: [String: String] = [:]

    init(server: ServerConfig, sessionId: String, title: String) {
        self.server = server
        self.sessionId = sessionId
        self.title = title
        self.attachments = AttachmentLoader(serverId: server.rawAddress, sessionId: sessionId)
    }

    /// 本地缓存的最后同步时间（离线提示用）
    @Published private(set) var lastCachedAt: Date?

    // MARK: - 跨服务端中转（@ 功能）

    /// 当前配置的所有服务端（解析 @ 名字用）
    var serversProvider: (() -> [ServerConfig])?
    /// 按服务端 id 解析可用的 API
    var crossServerResolver: ((String) async -> DSHAPI?)?
    /// @名字 -> 用户在选择器里指定的目标会话 id（nil = 新建）
    var mentionSessionProvider: ((String) -> String?)?

    /// 最近一次中转结果
    @Published private(set) var lastBridgeResult: CrossServerBridge.Result?

    var isGenerating: Bool { !liveMessage.isEmpty || progress.isTurnActive || state.running }

    /// 始终取当前有效的 API
    private var activeAPI: DSHAPI? { boundConnection?.api ?? api }

    func bind(connection: ServerConnection?) {
        boundConnection = connection
    }
    var canInterrupt: Bool { state.running || progress.isTurnActive }

    // MARK: - 启动

    func start(api: DSHAPI) {
        self.api = api
        attachments.attach(api: api)
        loadFromCache()
        subscribeFollow()
        subscribeProjections()
        Task {
            await refreshState()
            currentSelection = metrics.modelSelection
        }
    }

    func stop() {
        followTask?.cancel(); followTask = nil
        projectionTask?.cancel(); projectionTask = nil
    }

    /// 用户点「重连」时重新订阅
    func retryStream() {
        guard activeAPI != nil else { return }
        connectionIssue = nil
        subscribeFollow()
        subscribeProjections()
    }

    private func loadFromCache() {
        let cached = database.cachedEvents(serverId: server.id, sessionId: sessionId, limit: 100)
        guard !cached.isEmpty else { return }
        var restored: [ChatItem] = []
        var progressRestored = SessionProgress.empty
        for event in cached {
            progressRestored.apply(event)
            restored.append(contentsOf: ChatItemFactory.items(from: event))
        }
        if !restored.isEmpty {
            items = mergeItems(existing: [], incoming: restored)
            progress = progressRestored
            oldestSeq = cached.first?.seq
            newestSeq = cached.last?.seq ?? 0
            hasMoreHistory = true
            lastCachedAt = cached.last?.time
        }
    }

    // MARK: - 实时订阅

    private func subscribeFollow() {
        guard let api = activeAPI else { return }
        followTask?.cancel()
        isWaitingFirstFrame = true

        followTask = Task { [weak self] in
            guard let self else { return }
            var attempt = 0
            while !Task.isCancelled {
                let stream = api.follow(sessionId: self.sessionId, assistantStream: true, maxMessages: 50)
                do {
                    for try await frame in stream {
                        if Task.isCancelled { return }
                        self.handle(frame: frame)
                        attempt = 0
                        self.connectionIssue = nil
                    }
                } catch {
                    if Task.isCancelled { return }
                    self.connectionIssue = error.localizedDescription
                }
                if Task.isCancelled { return }
                attempt += 1
                let delay = min(15, pow(1.6, Double(attempt)))
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    private func subscribeProjections() {
        guard let api = activeAPI else { return }
        projectionTask?.cancel()
        projectionTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await update in api.observeProjections(sessionId: self.sessionId) {
                    if Task.isCancelled { return }
                    self.metrics.merge(update.changes)
                    if let selection = self.metrics.modelSelection {
                        self.currentSelection = selection
                    }
                }
            } catch {
                // 投影流失败不影响主流程
            }
        }
    }

    // MARK: - 帧处理

    private func handle(frame: SessionFollowFrame) {
        switch frame {
        case .snapshot(let snapshot): applySnapshot(snapshot)
        case .event(let event): applyEvent(event)
        case .assistantStream(let frame): applyAssistantStream(frame)
        }
    }

    private func applySnapshot(_ snapshot: SessionSnapshot) {
        isWaitingFirstFrame = false

        var restored: [ChatItem] = []
        var progressRestored = SessionProgress.empty
        for event in snapshot.records {
            progressRestored.apply(event)
            restored.append(contentsOf: ChatItemFactory.items(from: event))
        }

        let localPending = items.filter { pendingLocal[$0.id] != nil }
        items = mergeItems(existing: localPending, incoming: restored)
        progress = progressRestored
        hasMoreHistory = snapshot.hasMore
        oldestSeq = snapshot.records.first?.seq ?? oldestSeq
        newestSeq = max(newestSeq, snapshot.records.last?.seq ?? 0)

        if let values = snapshot.projectionValues {
            metrics = SessionMetrics(values: values)
            if let t = metrics.title, !t.isEmpty {
                title = t
                database.saveSessionTitle(serverId: server.id, sessionId: sessionId, title: t)
            }
            if let selection = metrics.modelSelection {
                currentSelection = selection
            }
        }

        if let active = snapshot.activeAttempt {
            var live = LiveMessage()
            live.attemptId = active.attemptId
            for record in active.stream {
                if let chunk = record["chunk"] {
                    live.apply(chunk)
                } else if record["type"]?.stringValue == "text-chunks" {
                    let index = record["index"]?.intValue ?? 0
                    let text = record["texts"]?.arrayValue?.compactMap { $0.stringValue }.joined() ?? ""
                    live.apply(.object([
                        "type": .string("text-delta"),
                        "index": .num(index),
                        "text": .string(text),
                    ]))
                }
            }
            liveMessage = live
        }

        if !snapshot.records.isEmpty {
            database.cacheEvents(serverId: server.id, sessionId: sessionId, events: snapshot.records)
            learnTitle(from: snapshot.records)
        }
    }

    private func applyEvent(_ event: SessionWireEvent) {
        if event.seq <= newestSeq, items.contains(where: { $0.seq == event.seq }) { return }

        progress.apply(event)

        switch event.type {
        case "assistant/message":
            liveMessage = LiveMessage()
        case "turn/start":
            state.running = true
        case "turn/end":
            state.running = false
        case "session/title":
            if let t = event.data["title"]?.stringValue, !t.isEmpty {
                title = t
                database.saveSessionTitle(serverId: server.id, sessionId: sessionId, title: t)
            }
        default:
            break
        }

        let newItems = ChatItemFactory.items(from: event)
        if !newItems.isEmpty {
            if event.type == "user/message" { dropEchoedPending(newItems: newItems) }
            items = mergeItems(existing: items, incoming: newItems)
        }

        newestSeq = max(newestSeq, event.seq)
        if oldestSeq == nil { oldestSeq = event.seq }

        database.cacheEvents(serverId: server.id, sessionId: sessionId, events: [event])
    }

    private func applyAssistantStream(_ frame: AssistantStreamFrame) {
        switch frame.kind {
        case "start":
            liveMessage = LiveMessage()
            liveMessage.attemptId = frame.attemptId
        case "chunk":
            if let chunk = frame.chunk { liveMessage.apply(chunk) }
        default:
            break
        }
    }

    private func learnTitle(from events: [SessionWireEvent]) {
        for event in events where event.type == "session/title" {
            if let t = event.data["title"]?.stringValue, !t.isEmpty {
                title = t
                database.saveSessionTitle(serverId: server.id, sessionId: sessionId, title: t)
            }
        }
    }

    // MARK: - 合并与去重

    private func mergeItems(existing: [ChatItem], incoming: [ChatItem]) -> [ChatItem] {
        var byId: [String: ChatItem] = [:]
        var order: [String] = []

        func insert(_ item: ChatItem) {
            if let old = byId[item.id] {
                var merged = old
                merged.seq = max(old.seq, item.seq)
                merged.blocks = mergeBlocks(old: old.blocks, new: item.blocks)
                byId[item.id] = merged
            } else {
                byId[item.id] = item
                order.append(item.id)
            }
        }

        for item in existing { insert(item) }
        for item in incoming { insert(item) }

        var result = order.compactMap { byId[$0] }
        result = fuseToolRows(result)
        result.sort { lhs, rhs in
            if lhs.seq == rhs.seq { return lhs.id < rhs.id }
            return lhs.seq < rhs.seq
        }
        return result
    }

    private func mergeBlocks(old: [ChatBlock], new: [ChatBlock]) -> [ChatBlock] {
        guard !old.isEmpty else { return new }
        guard !new.isEmpty else { return old }
        let oldHasCall = old.contains { if case .toolCall = $0 { return true } else { return false } }
        let newHasResult = new.contains { if case .toolResult = $0 { return true } else { return false } }
        if oldHasCall, newHasResult { return old + new }
        return new
    }

    private func fuseToolRows(_ rows: [ChatItem]) -> [ChatItem] {
        var callIndex: [String: Int] = [:]
        var toRemove = Set<String>()
        var result = rows

        for (index, row) in result.enumerated() {
            guard let callId = row.toolCallId else { continue }
            if row.blocks.contains(where: { if case .toolCall = $0 { return true } else { return false } }) {
                callIndex[callId] = index
            }
        }
        for (index, row) in result.enumerated() {
            guard let callId = row.toolCallId else { continue }
            guard row.blocks.contains(where: { if case .toolResult = $0 { return true } else { return false } }) else { continue }
            if let target = callIndex[callId], target != index {
                result[target].blocks.append(contentsOf: row.blocks)
                toRemove.insert(row.id)
            }
        }
        return result.filter { !toRemove.contains($0.id) }
    }

    private func dropEchoedPending(newItems: [ChatItem]) {
        let echoed = newItems.compactMap { $0.visibleText }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var removed: [String] = []
        for (localId, text) in pendingLocal {
            if text.trimmingCharacters(in: .whitespacesAndNewlines) == echoed {
                removed.append(localId)
            }
        }
        if removed.isEmpty, let first = pendingLocal.keys.first { removed = [first] }
        for id in removed {
            pendingLocal.removeValue(forKey: id)
            items.removeAll { $0.id == id }
        }
    }

    // MARK: - 历史

    func loadOlder() async {
        guard let api = activeAPI, hasMoreHistory, !isLoadingOlder, let before = oldestSeq else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }

        do {
            let page = try await api.history(sessionId: sessionId, beforeSeq: before, maxMessages: 50)
            guard !page.events.isEmpty else { hasMoreHistory = false; return }
            var restored: [ChatItem] = []
            for event in page.events {
                restored.append(contentsOf: ChatItemFactory.items(from: event))
            }
            items = mergeItems(existing: items, incoming: restored)
            hasMoreHistory = page.hasMore
            if let first = page.events.first?.seq {
                oldestSeq = min(oldestSeq ?? first, first)
            }
            database.cacheEvents(serverId: server.id, sessionId: sessionId, events: page.events)
        } catch {
            errorMessage = "加载更早消息失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 图片

    func addImage(_ data: Data) {
        guard pendingImages.count < 4 else {
            errorMessage = "一次最多发送 4 张图片"
            return
        }
        pendingImages.append(PendingImage(data: data))
    }

    func removeImage(id: UUID) {
        pendingImages.removeAll { $0.id == id }
    }

    // MARK: - 发送

    func send(text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !pendingImages.isEmpty else { return false }

        // 先看是不是「把文件发到 @某服务端」这类跨服务端中转指令
        if let command = CrossServerBridge.parse(
            trimmed,
            servers: serversProvider?() ?? [],
            currentServerId: server.id,
            mentionSessionId: mentionSessionProvider?(matchedServerName(in: trimmed) ?? "")
        ) {
            return await performBridge(command)
        }

        guard let api = activeAPI else { return false }

        isSending = true
        defer { isSending = false }

        let images = pendingImages
        let localId = "local-\(UUID().uuidString)"
        pendingLocal[localId] = trimmed

        var blocks: [ChatBlock] = []
        if !trimmed.isEmpty { blocks.append(.text(trimmed)) }
        for image in images {
            blocks.append(.image(attachmentId: localId + "-\(image.id)"))
        }
        let optimistic = ChatItem(
            id: localId, seq: Int.max, role: .user,
            blocks: blocks, time: Date(),
            localImageData: images.map(\.data)
        )
        items = mergeItems(existing: items, incoming: [optimistic])
        pendingImages = []

        do {
            try await api.prompt(
                sessionId: sessionId,
                text: trimmed,
                images: images.map {
                    DSHAPI.OutgoingImage(data: $0.data, mediaType: "image/jpeg", name: "photo.jpg")
                },
                mode: .queue
            )
            database.saveDraft(serverId: server.id, sessionId: sessionId, text: "")
            return true
        } catch {
            items.removeAll { $0.id == localId }
            pendingLocal.removeValue(forKey: localId)
            pendingImages = images
            errorMessage = "发送失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 文本里出现的 @服务端名
    private func matchedServerName(in text: String) -> String? {
        let servers = (serversProvider?() ?? []).sorted { $0.name.count > $1.name.count }
        for server in servers where !server.name.isEmpty {
            if text.contains("@" + server.name) { return server.name }
        }
        return nil
    }

    /// 执行跨服务端中转。
    ///
    /// 这里**不会**把这条命令发给当前服务端的 Agent —— 对面根本不知道另一个服务端的存在，
    /// 真正搬文件的是客户端自己。完成后在本会话留一条本地回执。
    private func performBridge(_ command: CrossServerBridge.Command) async -> Bool {
        guard let resolver = crossServerResolver,
              let sourceAPI = activeAPI else {
            errorMessage = "当前服务端未连接，无法中转"
            return false
        }
        guard let targetAPI = await resolver(command.targetServerId) else {
            errorMessage = "无法连接 \(command.targetServerName)，请先在「连接」页确认它在"
            return false
        }

        isSending = true
        defer { isSending = false }

        do {
            let result = try await CrossServerBridge.transfer(
                command: command, sourceAPI: sourceAPI, targetAPI: targetAPI
            )
            lastBridgeResult = result

            let note = ChatItem(
                id: "bridge-\(UUID().uuidString)",
                seq: Int.max,
                role: .system,
                blocks: [
                    .text("🌉 客户端中转完成"),
                    .text("\(result.fileName)（\(CrossServerBridge.sizeText(result.bytes))）"),
                    .text("→ @\(result.targetServerName)：\(result.destinationPath)"),
                ],
                time: Date()
            )
            items = mergeItems(existing: items, incoming: [note])
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func cancelTurn() async {
        guard let api = activeAPI else { return }
        do {
            try await api.cancel(sessionId: sessionId)
            await refreshState()
        } catch {
            errorMessage = "中断失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 状态与模型

    func refreshState() async {
        guard let api = activeAPI else { return }
        if let fresh = try? await api.state(sessionId: sessionId) {
            state = fresh
            if fresh.running { progress.isTurnActive = true }
        }
    }

    func loadCatalogIfNeeded() async {
        guard activeAPI != nil, catalog == nil, !isLoadingCatalog else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        if let loaded = try? await activeAPI?.modelCatalog() {
            catalog = loaded
            if currentSelection == nil {
                currentSelection = metrics.modelSelection ?? loaded.defaultSelection
            }
        }
    }

    func selectModel(provider: String, model: String, effort: String?) async -> Bool {
        guard let api else { return false }
        do {
            try await api.selectModel(
                sessionId: sessionId, provider: provider, model: model, reasoningEffort: effort
            )
            currentSelection = ModelSelection(provider: provider, model: model)
            return true
        } catch {
            errorMessage = "切换模型失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: - 草稿

    func saveDraft(_ text: String) {
        database.saveDraft(serverId: server.id, sessionId: sessionId, text: text)
    }

    func loadDraft() -> String {
        database.draft(serverId: server.id, sessionId: sessionId)
    }
}