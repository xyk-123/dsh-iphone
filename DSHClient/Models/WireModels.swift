import Foundation

// MARK: - Mux 传输层帧
//
// DSH 把所有逻辑流复用到同一条 WebSocket 上（/api/remote.mux）。
// 每个逻辑流有独立 streamId，靠 open/item/end/cancel 管理生命周期。
// 一个普通 RPC 就是「开一条流，拿到一条 item，然后 end」。

/// 客户端 → 服务端
enum MuxClientMessage {
    case open(streamId: String, endpoint: String, payload: JSONValue)
    case item(streamId: String, value: JSONValue?)
    case end(streamId: String)
    case cancel(streamId: String)

    var json: JSONValue {
        switch self {
        case let .open(streamId, endpoint, payload):
            return .object([
                "type": .string("open"),
                "streamId": .string(streamId),
                "endpoint": .string(endpoint),
                "payload": payload,
            ])
        case let .item(streamId, value):
            var o: [String: JSONValue] = [
                "type": .string("item"),
                "streamId": .string(streamId),
            ]
            if let value { o["value"] = value }
            return .object(o)
        case let .end(streamId):
            return .object(["type": .string("end"), "streamId": .string(streamId)])
        case let .cancel(streamId):
            return .object(["type": .string("cancel"), "streamId": .string(streamId)])
        }
    }
}

/// 服务端 → 客户端
enum MuxServerMessage: Equatable {
    case item(streamId: String, value: JSONValue?)
    case error(streamId: String, code: String, message: String, details: JSONValue?)
    case end(streamId: String)

    static func parse(_ json: JSONValue) -> MuxServerMessage? {
        guard case .object(let o) = json,
              let type = o["type"]?.stringValue,
              let streamId = o["streamId"]?.stringValue else { return nil }

        switch type {
        case "item":
            return .item(streamId: streamId, value: o["value"])
        case "end":
            return .end(streamId: streamId)
        case "error":
            let err = o["error"]
            return .error(
                streamId: streamId,
                code: err?["code"]?.stringValue ?? "gateway/internal",
                message: err?["message"]?.stringValue ?? "未知错误",
                details: err?["details"]
            )
        default:
            return nil
        }
    }
}

// MARK: - 远程调用错误

struct DSHRemoteError: Error, LocalizedError, Equatable {
    let code: String
    let message: String

    var errorDescription: String? { message }

    /// 给用户看的中文提示
    var friendlyMessage: String {
        switch code {
        case "gateway/bad-request": return "请求参数不正确：\(message)"
        case "gateway/cancelled": return "操作已取消"
        case "gateway/internal": return "服务端内部错误：\(message)"
        case "session/not-found": return "会话不存在"
        case "session/agent-busy": return "会话正忙，请稍后再试"
        case "session/writer-held": return "会话正被其他客户端占用"
        default: return message
        }
    }
}

// MARK: - 会话地址

enum SessionAddress: Equatable {
    case session(String)
    case subagent(parentSessionId: String, childSessionId: String, mode: String)

    var json: JSONValue {
        switch self {
        case .session(let id):
            return .object(["kind": .string("session"), "sessionId": .string(id)])
        case let .subagent(parent, child, mode):
            return .object([
                "kind": .string("subagent"),
                "parentSessionId": .string(parent),
                "childSessionId": .string(child),
                "mode": .string(mode),
            ])
        }
    }
}

// MARK: - 会话摘要（session/list 返回）

struct SessionSummary: Identifiable, Equatable {
    let sessionId: String
    var updatedAt: Date
    var running: Bool
    var blank: Bool
    var agentAvailable: Bool
    var cwd: String?
    var parentSessionId: String?
    var isSubagent: Bool
    /// 服务端投影里带的标题/进度提示
    var projectionTitle: String?
    var projectionValues: [String: JSONValue]

    var id: String { sessionId }

    init?(json: JSONValue) {
        guard let sid = json["sessionId"]?.stringValue else { return nil }
        sessionId = sid
        // updatedAt 是毫秒时间戳
        let ms = json["updatedAt"]?.doubleValue ?? 0
        updatedAt = Date(timeIntervalSince1970: ms > 1e12 ? ms / 1000 : ms)
        running = json["running"]?.boolValue ?? false
        blank = json["blank"]?.boolValue ?? false
        agentAvailable = json["agentAvailable"]?.boolValue ?? true
        cwd = json["cwd"]?.stringValue
        parentSessionId = json["parentSessionId"]?.stringValue
        isSubagent = json["origin"]?.stringValue == "subagent"

        let proj = json["projections"]
        projectionValues = proj?["values"]?.objectValue ?? [:]

        // 标题字段在不同版本里可能叫 title / sessionTitle，全部兜住
        var title: String?
        for key in ["title", "sessionTitle", "name"] {
            if let t = projectionValues[key]?.stringValue, !t.isEmpty {
                title = t
                break
            }
        }
        projectionTitle = title
    }
}

// MARK: - 会话运行状态（session/state）

struct SessionState: Equatable {
    var cursor: Int
    var active: Bool
    var running: Bool
    /// 待处理的人工输入：approval / question / other
    var pendingInput: [String]
    /// 排队中、尚未执行的消息
    var queue: [QueuedItem]

    static let idle = SessionState(cursor: 0, active: false, running: false, pendingInput: [], queue: [])

    var queuedCount: Int { queue.count }

    init(cursor: Int, active: Bool, running: Bool, pendingInput: [String], queue: [QueuedItem] = []) {
        self.cursor = cursor
        self.active = active
        self.running = running
        self.pendingInput = pendingInput
        self.queue = queue
    }

    init?(json: JSONValue) {
        guard case .object = json else { return nil }
        cursor = json["cursor"]?.intValue ?? 0
        active = json["active"]?.boolValue ?? false
        running = json["running"]?.boolValue ?? false
        pendingInput = json["pendingInput"]?.arrayValue?.compactMap { $0.stringValue } ?? []
        queue = (json["queue"]?.arrayValue ?? []).compactMap { QueuedItem(json: $0) }
    }

    var needsAttention: Bool { !pendingInput.isEmpty }
}

// MARK: - 会话历史分页（session/events 返回）

struct SessionEventsPage {
    /// 按时间正序排列的事件
    let events: [SessionWireEvent]
    let hasMore: Bool
    /// 本页最早（含）的 seq，下一次往前翻页时作为 beforeSeq
    let cursor: Int

    init?(json: JSONValue) {
        guard let records = json["records"]?.arrayValue else { return nil }
        hasMore = json["hasMore"]?.boolValue ?? false
        cursor = json["cursor"]?.intValue ?? 0
        var parsed: [SessionWireEvent] = []
        parsed.reserveCapacity(records.count)
        for record in records {
            // 记录形态是 {type:'event', event:{...}}
            if let eventJSON = record["event"] {
                if let e = SessionWireEvent(json: eventJSON) { parsed.append(e) }
            } else if let e = SessionWireEvent(json: record) {
                parsed.append(e)
            }
        }
        // 防御：服务端若返回乱序，这里按 seq 稳定排序
        events = parsed.sorted { $0.seq < $1.seq }
    }
}

// MARK: - 会话 wire 事件

/// 服务端会话日志的基本单元。`data` 结构随 `type` 变化，所以保持动态。
struct SessionWireEvent: Equatable, Identifiable {
    let type: String
    let seq: Int
    let time: Date
    let data: JSONValue
    var surfaceOp: String?

    var id: Int { seq }

    init(type: String, seq: Int, time: Date, data: JSONValue, surfaceOp: String? = nil) {
        self.type = type
        self.seq = seq
        self.time = time
        self.data = data
        self.surfaceOp = surfaceOp
    }

    init?(json: JSONValue) {
        guard let type = json["type"]?.stringValue,
              let seq = json["seq"]?.intValue else { return nil }
        self.type = type
        self.seq = seq
        let ms = json["time"]?.doubleValue ?? 0
        self.time = Date(timeIntervalSince1970: ms > 1e12 ? ms / 1000 : ms)
        self.data = json["data"] ?? .null
        self.surfaceOp = json["surfaceOp"]?.stringValue
    }
}

// MARK: - session/follow 的帧

enum SessionFollowFrame {
    /// 进入会话时服务端下发的完整快照：这是「进来就看到最新进度」的关键。
    case snapshot(SessionSnapshot)
    /// 之后增量推送的持久事件（带 cursor，gap-free）
    case event(SessionWireEvent)
    /// 正在生成中的内容（不落库，结束后会以 assistant/message 事件重新落地）
    case assistantStream(AssistantStreamFrame)
}

struct AssistantStreamFrame {
    let kind: String      // start / chunk / end
    let attemptId: String
    let revision: Int
    let index: Int
    let chunk: JSONValue?
}

struct SessionSnapshot {
    let cursor: Int
    let records: [SessionWireEvent]
    let hasMore: Bool
    let sessionId: String?
    let cwd: String?
    let agentPreset: String?
    /// 快照带的投影值（标题/统计/模型等）
    let projectionValues: [String: JSONValue]?
    /// 打开时正在生成的流（重连/进入会话时用来立即恢复现场）
    let activeAttempt: AssistantStreamBaseline?
}

/// 正在生成中的 attempt 基线
struct AssistantStreamBaseline {
    let attemptId: String
    let turn: Int
    let step: Int
    /// 紧凑流记录，元素形态：{type:"chunk",chunk:{...}} 或 {type:"text-chunks",index,texts:[...]}
    let stream: [JSONValue]
}

extension SessionFollowFrame {
    static func parse(_ value: JSONValue) -> SessionFollowFrame? {
        guard let type = value["type"]?.stringValue else { return nil }
        switch type {
        case "snapshot":
            guard let records = value["records"]?.arrayValue else { return nil }
            var parsed: [SessionWireEvent] = []
            for record in records {
                if let e = record["event"].flatMap({ SessionWireEvent(json: $0) }) {
                    parsed.append(e)
                } else if let e = SessionWireEvent(json: record) {
                    parsed.append(e)
                }
            }
            let header = value["header"]
            let projectionValues = value["projections"]?["values"]?.objectValue

            var baseline: AssistantStreamBaseline?
            if let active = value["assistantStream"]?["activeAttempt"] {
                baseline = AssistantStreamBaseline(
                    attemptId: active["attemptId"]?.stringValue ?? "",
                    turn: active["turn"]?.intValue ?? 0,
                    step: active["step"]?.intValue ?? 0,
                    stream: active["stream"]?.arrayValue ?? []
                )
            }

            let snapshot = SessionSnapshot(
                cursor: value["cursor"]?.intValue ?? (parsed.last?.seq ?? 0),
                records: parsed.sorted { $0.seq < $1.seq },
                hasMore: value["hasMore"]?.boolValue ?? false,
                sessionId: header?["id"]?.stringValue,
                cwd: header?["cwd"]?.stringValue,
                agentPreset: header?["agentPreset"]?.stringValue,
                projectionValues: projectionValues,
                activeAttempt: baseline
            )
            return .snapshot(snapshot)

        case "event":
            guard let e = value["event"].flatMap({ SessionWireEvent(json: $0) }) else { return nil }
            return .event(e)

        case "assistant-stream":
            guard let frame = value["frame"] else { return nil }
            return .assistantStream(AssistantStreamFrame(
                kind: frame["type"]?.stringValue ?? "chunk",
                attemptId: frame["attemptId"]?.stringValue ?? "",
                revision: frame["revision"]?.intValue ?? 0,
                index: frame["index"]?.intValue ?? 0,
                chunk: frame["chunk"]
            ))

        default:
            return nil
        }
    }
}

// MARK: - workspace/follow 的帧

enum WorkspaceFollowFrame {
    case baseline(WorkspaceBaseline)
    case replace(WorkspaceBaseline)
    case upsert(WorkspaceView)
    case remove(workspaceId: String)
    case order(workspaceIds: [String])
    case archived([String])
    case pinned([String])
}

struct WorkspaceView: Equatable, Identifiable {
    let workspaceId: String
    let path: String
    var title: String
    let sessionIds: [String]

    var id: String { workspaceId }

    init(workspaceId: String, path: String, title: String, sessionIds: [String]) {
        self.workspaceId = workspaceId
        self.path = path
        self.title = title
        self.sessionIds = sessionIds
    }

    init?(json: JSONValue) {
        guard let id = json["workspaceId"]?.stringValue else { return nil }
        workspaceId = id
        path = json["path"]?.stringValue ?? ""
        title = json["title"]?.stringValue ?? (path as NSString).lastPathComponent
        sessionIds = json["sessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    }
}

struct WorkspaceBaseline: Equatable {
    var items: [WorkspaceView]
    var archivedSessionIds: [String]
    var pinnedSessionIds: [String]

    static let empty = WorkspaceBaseline(items: [], archivedSessionIds: [], pinnedSessionIds: [])

    init(items: [WorkspaceView], archivedSessionIds: [String], pinnedSessionIds: [String]) {
        self.items = items
        self.archivedSessionIds = archivedSessionIds
        self.pinnedSessionIds = pinnedSessionIds
    }

    init?(json: JSONValue) {
        guard let items = json["items"]?.arrayValue else { return nil }
        self.items = items.compactMap { WorkspaceView(json: $0) }
        self.archivedSessionIds = json["archivedSessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
        self.pinnedSessionIds = json["pinnedSessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    }
}

extension WorkspaceFollowFrame {
    static func parse(_ value: JSONValue) -> WorkspaceFollowFrame? {
        guard let type = value["type"]?.stringValue else { return nil }
        switch type {
        case "baseline", "replace":
            guard let b = value["value"].flatMap({ WorkspaceBaseline(json: $0) }) else { return nil }
            return type == "baseline" ? .baseline(b) : .replace(b)
        case "upsert":
            guard let w = value["workspace"].flatMap({ WorkspaceView(json: $0) }) else { return nil }
            return .upsert(w)
        case "remove":
            guard let id = value["workspaceId"]?.stringValue else { return nil }
            return .remove(workspaceId: id)
        case "order":
            return .order(workspaceIds: value["workspaceIds"]?.arrayValue?.compactMap { $0.stringValue } ?? [])
        case "archived":
            return .archived(value["archivedSessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? [])
        case "pinned":
            return .pinned(value["pinnedSessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? [])
        default:
            return nil
        }
    }
}

// MARK: - 提示词内容块

enum PromptContentPart {
    case text(String)
    case image(attachmentId: String, mediaType: String)

    var json: JSONValue {
        switch self {
        case .text(let t):
            return .object(["type": .string("text"), "text": .string(t)])
        case let .image(id, mediaType):
            return .object([
                "type": .string("image"),
                "attachment": .object([
                    "attachmentId": .string(id),
                    "mediaType": .string(mediaType),
                ]),
            ])
        }
    }
}
// MARK: - session/control 帧（全量会话投影，用于会话列表实时状态）

struct SessionProjectionUpdate: Equatable {
    let sessionId: String
    let seq: Int
    let changes: [String: JSONValue]
}

typealias SessionControlUpdate = SessionProjectionUpdate

enum SessionControlFrame: Equatable {
    /// 首帧：所有会话的投影基线
    case baseline([String: [String: JSONValue]])
    /// 之后：某个会话的投影增量
    case projection(SessionControlUpdate)
}

extension SessionControlFrame {
    static func parse(_ value: JSONValue) -> SessionControlFrame? {
        guard let type = value["type"]?.stringValue else { return nil }
        switch type {
        case "baseline":
            guard let projections = value["value"]?["projections"]?.objectValue else {
                return .baseline([:])
            }
            var out: [String: [String: JSONValue]] = [:]
            for (sessionId, baseline) in projections {
                out[sessionId] = baseline["values"]?.objectValue ?? [:]
            }
            return .baseline(out)

        case "projection":
            guard let sid = value["sessionId"]?.stringValue else { return nil }
            var changes: [String: JSONValue] = [:]
            if let arr = value["changes"]?.arrayValue {
                for change in arr {
                    if let key = change["key"]?.stringValue {
                        changes[key] = change["val"] ?? .null
                    }
                }
            }
            return .projection(SessionControlUpdate(
                sessionId: sid,
                seq: value["seq"]?.intValue ?? 0,
                changes: changes
            ))

        default:
            return nil
        }
    }
}

// MARK: - 从投影里提炼列表展示信息

extension Dictionary where Key == String, Value == JSONValue {
    /// 会话标题
    var dshTitle: String? {
        for key in ["title", "sessionTitle", "name"] {
            if let t = self[key]?.stringValue, !t.isEmpty { return t }
        }
        return nil
    }

    /// 是否正在运行
    var dshRunning: Bool {
        self["running"]?.boolValue ?? self["activity"]?["running"]?.boolValue ?? false
    }

    /// 待办进度（会话列表里显示 3/8 这种）
    var dshTodoCounts: (done: Int, total: Int)? {
        guard let todos = self["todo"]?.arrayValue ?? self["todos"]?.arrayValue, !todos.isEmpty else {
            return nil
        }
        let done = todos.filter { todo in
            let status = todo["status"]?.stringValue ?? ""
            return status == "completed"
        }.count
        return (done, todos.count)
    }

    /// 当前步骤摘要
    var dshActivityText: String? {
        if let t = self["activity"]?["label"]?.stringValue, !t.isEmpty { return t }
        if let t = self["activityLabel"]?.stringValue, !t.isEmpty { return t }
        return nil
    }
}

// MARK: - 单会话投影更新（session/observeProjections）

extension SessionProjectionUpdate {
    static func parse(_ value: JSONValue) -> SessionProjectionUpdate? {
        guard let sid = value["sessionId"]?.stringValue else { return nil }
        var changes: [String: JSONValue] = [:]
        if let arr = value["changes"]?.arrayValue {
            for change in arr {
                if let key = change["key"]?.stringValue {
                    changes[key] = change["val"] ?? .null
                }
            }
        }
        return SessionProjectionUpdate(
            sessionId: sid,
            seq: value["seq"]?.intValue ?? 0,
            changes: changes
        )
    }
}

// MARK: - 投影里的统计信息

struct SessionStats: Equatable {
    var turns: Int = 0
    var steps: Int = 0
    var llmMs: Double = 0
    var toolMs: Double = 0
    var ttftMs: Double = 0
    var ttftSteps: Int = 0
    var decodeMs: Double = 0
    var decodeTokens: Int = 0

    init() {}

    init?(json: JSONValue) {
        guard case .object = json else { return nil }
        turns = json["turns"]?.intValue ?? 0
        steps = json["steps"]?.intValue ?? 0
        llmMs = json["llmMs"]?.doubleValue ?? 0
        toolMs = json["toolMs"]?.doubleValue ?? 0
        ttftMs = json["ttftMs"]?.doubleValue ?? 0
        ttftSteps = json["ttftSteps"]?.intValue ?? 0
        decodeMs = json["decodeMs"]?.doubleValue ?? 0
        decodeTokens = json["decodeTokens"]?.intValue ?? 0
    }

    /// 首 token 平均耗时
    var averageTTFT: Double? {
        guard ttftSteps > 0 else { return nil }
        return ttftMs / Double(ttftSteps)
    }

    /// 解码速度 tokens/s
    var tokensPerSecond: Double? {
        guard decodeMs > 0 else { return nil }
        return Double(decodeTokens) / decodeMs * 1000
    }
}

struct TokenUsage: Equatable {
    var uncachedInput: Int = 0
    var output: Int = 0
    var cacheRead: Int = 0
    var cacheWrite: Int = 0

    init() {}

    init?(json: JSONValue) {
        guard case .object = json else { return nil }
        uncachedInput = json["uncachedInputTokens"]?.intValue ?? 0
        output = json["outputTokens"]?.intValue ?? 0
        cacheRead = json["cacheReadTokens"]?.intValue ?? 0
        cacheWrite = json["cacheWriteTokens"]?.intValue ?? 0
    }

    var totalInput: Int { uncachedInput + cacheRead + cacheWrite }

    /// 缓存命中率
    var cacheHitRate: Int? {
        let total = totalInput
        guard total > 0 else { return nil }
        return Int((Double(cacheRead) / Double(total) * 100).rounded())
    }
}

struct ContextPressure: Equatable {
    var pressureTokens: Int = 0
    var contextWindow: Int = 0

    init?(json: JSONValue) {
        guard case .object = json else { return nil }
        pressureTokens = json["pressureTokens"]?.intValue ?? 0
        contextWindow = json["contextWindow"]?.intValue ?? 0
    }

    var ratio: Double? {
        guard contextWindow > 0 else { return nil }
        return Double(pressureTokens) / Double(contextWindow)
    }
}

/// 一个会话的投影值容器：标题、统计、模型等都在这里。
/// 保留原始 JSON，属性按需解析，避免服务端加字段就崩。
struct SessionMetrics: Equatable {
    private(set) var values: [String: JSONValue] = [:]

    init() {}

    init(values: [String: JSONValue]) {
        self.values = values
    }

    mutating func merge(_ changes: [String: JSONValue]) {
        for (key, value) in changes {
            if case .null = value {
                values.removeValue(forKey: key)
            } else {
                values[key] = value
            }
        }
    }

    var title: String? { values.dshTitle }
    var agentPreset: String? { values["agentPreset"]?.stringValue }
    var workingDirectory: String? { values["workingDirectory"]?.stringValue }
    var stats: SessionStats? { values["sessionStats"].flatMap { SessionStats(json: $0) } }
    var usage: TokenUsage? { values["tokenUsage"].flatMap { TokenUsage(json: $0) } }
    var pressure: ContextPressure? { values["contextPressure"].flatMap { ContextPressure(json: $0) } }
    var isBlank: Bool { values["sessionListMetadata"]?["blank"]?.boolValue ?? true }

    /// 当前/下次生效的模型选择
    var modelSelection: ModelSelection? {
        let next = values["modelSelection"]?["next"] ?? values["modelSelection"]?["lastUsed"]
        guard let next,
              let provider = next["provider"]?.stringValue,
              let model = next["model"]?.stringValue,
              !model.isEmpty else { return nil }
        return ModelSelection(provider: provider, model: model)
    }

    var modelLabel: String? {
        guard let selection = modelSelection else { return nil }
        return selection.provider.isEmpty
            ? selection.model
            : "\(selection.provider)/\(selection.model)"
    }
}
