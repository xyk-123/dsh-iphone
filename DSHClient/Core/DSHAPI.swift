import Foundation

/// 服务端 Remote 接口封装。
///
/// 两条通道各司其职：
///   - **一元调用走 HTTP**（`HTTPRPC`）：`POST /api/<ns>/<method>`
///   - **长连接订阅走 WebSocket 多路复用**（`MuxClient`）：`/api/remote.mux`
///
/// 参数一律包在 `args` 里，且 `args` 的键必须与 Host 方法形参名一致：
///   `{request: {...}}` / `{_request: {}}` / `{}`。
@MainActor
final class DSHAPI {

    private let rpc: HTTPRPC
    private let mux: MuxClient

    /// 历史分页端点：不同部署可能是 `session/page` 或 `session/events`，
    /// 首次调用时探测一次后记住。
    private var historyEndpoint: String?
    private var historyProbed = false

    init(rpc: HTTPRPC, mux: MuxClient) {
        self.rpc = rpc
        self.mux = mux
    }

    // MARK: - 会话列表

    /// `session/list` —— 形参是 `_request`
    func listSessions() async throws -> [SessionSummary] {
        let value = try await rpc.call("session/list", args: ["_request": .object([:])])
        guard let items = value["items"]?.arrayValue else { return [] }
        return items.compactMap { SessionSummary(json: $0) }
    }

    // MARK: - 历史分页

    /// 读取一页历史。
    ///
    /// 向前翻页：把当前最早 seq 作为 `beforeSeq` 传进去，服务端返回**紧邻的前一页**。
    /// 首次调用不传 `beforeSeq`，拿到的是最新一页。
    func history(
        sessionId: String,
        beforeSeq: Int? = nil,
        throughSeq: Int? = nil,
        maxMessages: Int = 60
    ) async throws -> SessionEventsPage {
        var request: [String: JSONValue] = [
            "address": SessionAddress.session(sessionId).json,
            "maxMessages": .num(maxMessages),
        ]
        if let beforeSeq { request["beforeSeq"] = .num(beforeSeq) }
        if let throughSeq { request["throughSeq"] = .num(throughSeq) }

        let endpoint = try await resolveHistoryEndpoint()
        let value = try await rpc.call(endpoint, args: ["request": .object(request)])
        guard let page = SessionEventsPage(json: value) else {
            throw DSHRemoteError(code: "gateway/internal", message: "历史数据解析失败")
        }
        return page
    }

    /// 探测服务端到底用哪个端点名
    private func resolveHistoryEndpoint() async throws -> String {
        if let historyEndpoint { return historyEndpoint }
        if historyProbed { return "session/page" }

        // 优先 session/page（当前 rc.5 部署用这个），再退 session/events
        for candidate in ["session/page", "session/events"] {
            if await rpc.probe(candidate, args: ["request": .object([
                "address": SessionAddress.session("__probe__").json,
                "maxMessages": .num(1),
            ])]) {
                historyEndpoint = candidate
                historyProbed = true
                return candidate
            }
        }
        historyProbed = true
        historyEndpoint = "session/page"
        return "session/page"
    }

    // MARK: - 实时跟随（WS）

    /// `session/follow` —— 打开会话的主路径。
    /// 首帧是 `snapshot`（最新一批 records + 投影 + 正在生成的流），之后同一条流继续推增量。
    /// - Parameter activate: 是否唤醒 Agent。只做只读观察时传 false。
    func follow(
        sessionId: String,
        assistantStream: Bool = true,
        maxMessages: Int = 50,
        activate: Bool = true
    ) -> AsyncThrowingStream<SessionFollowFrame, Error> {
        var request: [String: JSONValue] = [
            "address": SessionAddress.session(sessionId).json,
            "activate": .bool(activate),
            "maxMessages": .num(maxMessages),
        ]
        if assistantStream { request["assistantStream"] = .bool(true) }

        return mapStream(
            mux.stream(endpoint: "session/follow", args: ["request": .object(request)]),
            SessionFollowFrame.parse
        )
    }

    // MARK: - 全局会话投影（会话列表实时状态）

    /// `session/control` —— 一条流拿到所有会话的投影基线 + 增量
    func control() -> AsyncThrowingStream<SessionControlFrame, Error> {
        mapStream(
            mux.stream(endpoint: "session/control", args: [:]),
            SessionControlFrame.parse
        )
    }

    /// `session/observeProjections` —— 单个会话的投影增量（统计栏用）
    func observeProjections(sessionId: String) -> AsyncThrowingStream<SessionProjectionUpdate, Error> {
        let raw = mux.stream(
            endpoint: "session/observeProjections",
            args: ["request": .object(["sessionId": .string(sessionId)])]
        )
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in raw {
                        let type = value["type"]?.stringValue
                        if type == "ready" { continue }
                        if type == "projection",
                           let update = SessionProjectionUpdate.parse(value) {
                            continuation.yield(update)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - 工作区

    func followWorkspaces() -> AsyncThrowingStream<WorkspaceFollowFrame, Error> {
        mapStream(
            mux.stream(endpoint: "workspace/follow", args: [:]),
            WorkspaceFollowFrame.parse
        )
    }

    // MARK: - 状态

    func state(sessionId: String) async throws -> SessionState {
        let value = try await rpc.call(
            "session/state",
            args: ["request": .object(["sessionId": .string(sessionId)])]
        )
        guard let state = SessionState(json: value) else {
            throw DSHRemoteError(code: "gateway/internal", message: "会话状态解析失败")
        }
        return state
    }

    // MARK: - 发消息 / 中断

    enum PromptMode: String {
        case queue
        case steer
    }

    /// 待发送的图片（走 prompt 内容块内联 base64，不需要单独上传接口）
    struct OutgoingImage {
        let data: Data
        let mediaType: String
        let name: String
    }

    /// `session/prompt` —— 投递一条用户消息
    ///
    /// 图片直接以 base64 塞进 content 数组：
    /// `{"type":"image","mediaType":"image/jpeg","data":"<base64>","name":"photo.jpg"}`
    @discardableResult
    func prompt(
        sessionId: String,
        text: String,
        images: [OutgoingImage] = [],
        fileReceipts: [String] = [],
        mode: PromptMode = .queue
    ) async throws -> String {
        let requestId = UUID().uuidString
        var content: [JSONValue] = []
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            content.append(.object(["type": .string("text"), "text": .string(trimmed)]))
        }
        for image in images {
            content.append(.object([
                "type": .string("image"),
                "mediaType": .string(image.mediaType),
                "data": .string(image.data.base64EncodedString()),
                "name": .string(image.name),
            ]))
        }
        // 已上传文件的回执：服务端据此把附件绑定到这条消息
        for receiptId in fileReceipts {
            content.append(.object([
                "type": .string("file"),
                "receiptId": .string(receiptId),
            ]))
        }
        guard !content.isEmpty else {
            throw DSHRemoteError(code: "gateway/bad-request", message: "消息内容为空")
        }

        let args: [String: JSONValue] = [
            "request": .object([
                "requestId": .string(requestId),
                "sessionId": .string(sessionId),
                "mode": .string(mode.rawValue),
                "content": .array(content),
                "clientTimeZone": .string(TimeZone.current.identifier),
            ])
        ]
        let value = try await rpc.call("session/prompt", args: args, timeout: 120)
        guard value["accepted"]?.boolValue == true else {
            throw DSHRemoteError(code: "gateway/internal", message: "服务端未接受这条消息")
        }
        return requestId
    }

    // MARK: - 模型

    func modelCatalog() async throws -> ModelCatalog {
        let value = try await rpc.call("session/modelCatalog")
        return ModelCatalog(json: value)
    }

    func selectModel(
        sessionId: String,
        provider: String,
        model: String,
        reasoningEffort: String? = nil
    ) async throws {
        var request: [String: JSONValue] = [
            "sessionId": .string(sessionId),
            "provider": .string(provider),
            "model": .string(model),
        ]
        if let reasoningEffort, !reasoningEffort.isEmpty {
            request["reasoningEffort"] = .string(reasoningEffort)
        }
        _ = try await rpc.call("session/selectModel", args: ["request": .object(request)])
    }

    // MARK: - 图片附件

    /// `session/attachment` —— 拉取历史消息里的图片
    func attachment(
        sessionId: String,
        attachmentId: String,
        mediaType: String? = nil
    ) async throws -> Data {
        var attachment: [String: JSONValue] = ["attachmentId": .string(attachmentId)]
        if let mediaType { attachment["mediaType"] = .string(mediaType) }
        let value = try await rpc.call(
            "session/attachment",
            args: ["request": .object([
                "sessionId": .string(sessionId),
                "attachment": .object(attachment),
            ])],
            timeout: 60
        )
        guard let base64 = value["data"]?.stringValue,
              let data = Data(base64Encoded: base64) else {
            throw DSHRemoteError(code: "gateway/internal", message: "图片数据无效")
        }
        return data
    }

    func cancel(sessionId: String) async throws {
        _ = try await rpc.call(
            "session/cancel",
            args: ["request": .object(["sessionId": .string(sessionId)])]
        )
    }

    // MARK: - 会话管理

    func createSession(workspaceId: String? = nil, agentPreset: String? = nil) async throws -> String {
        var request: [String: JSONValue] = [:]
        if let workspaceId { request["workspaceId"] = .string(workspaceId) }
        if let agentPreset { request["agentPreset"] = .string(agentPreset) }
        let value = try await rpc.call("session/create", args: ["request": .object(request)])
        guard let sid = value["sessionId"]?.stringValue else {
            throw DSHRemoteError(code: "gateway/internal", message: "新建会话失败")
        }
        return sid
    }

    func rename(sessionId: String, title: String) async throws {
        _ = try await rpc.call(
            "session/rename",
            args: ["request": .object([
                "sessionId": .string(sessionId),
                "title": .string(title),
            ])]
        )
    }

    @discardableResult
    func archiveSession(sessionId: String, stopActivity: Bool = true) async throws -> [String] {
        let value = try await rpc.call(
            "workspace/archiveSession",
            args: ["request": .object([
                "sessionId": .string(sessionId),
                "stopActivity": .bool(stopActivity),
            ])]
        )
        return value["archivedSessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    }

    @discardableResult
    func pinSession(sessionId: String) async throws -> [String] {
        let value = try await rpc.call(
            "workspace/pinSession",
            args: ["request": .object(["sessionId": .string(sessionId)])]
        )
        return value["pinnedSessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    }

    @discardableResult
    func unarchiveSession(sessionId: String) async throws -> [String] {
        let value = try await rpc.call(
            "workspace/unarchiveSession",
            args: ["request": .object(["sessionId": .string(sessionId)])]
        )
        return value["archivedSessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    }

    @discardableResult
    func unpinSession(sessionId: String) async throws -> [String] {
        let value = try await rpc.call(
            "workspace/unpinSession",
            args: ["request": .object(["sessionId": .string(sessionId)])]
        )
        return value["pinnedSessionIds"]?.arrayValue?.compactMap { $0.stringValue } ?? []
    }

    func listAgentPresets() async throws -> [PresetEntry] {
        let value = try await rpc.call("agentPresets/list")
        let items = value["presets"]?.arrayValue ?? value["items"]?.arrayValue ?? []
        let entries = items.compactMap { PresetEntry(json: $0) }
        return entries.isEmpty ? PresetCatalog.fallback : entries.sorted { $0.order < $1.order }
    }

    /// `agentPresets/read` —— 读取预设的 YAML 定义（只读查看）
    func readAgentPreset(_ id: String) async throws -> String {
        let value = try await rpc.call("agentPresets/read", args: ["agentPreset": .string(id)])
        return value["content"]?.stringValue ?? ""
    }

    // MARK: - 文件上传（跨服务端中转用）

    struct UploadedFile {
        let receiptId: String
        let attachmentId: String
        let name: String
        let bytes: Int
    }

    /// `fileUploads/upload` —— 把一段字节作为附件上传到目标会话。
    ///
    /// 参数形如 `{agentId, request:{name, mediaType, data(base64)}}`；
    /// 返回的 `receiptId` 要再塞进 `session/prompt` 的 content 里，
    /// 目标会话的 Agent 才看得到这个文件。
    func uploadFile(
        agentId: String,
        name: String,
        mediaType: String,
        data: Data
    ) async throws -> UploadedFile {
        let value = try await rpc.call(
            "fileUploads/upload",
            args: [
                "agentId": .string(agentId),
                "request": .object([
                    "name": .string(name),
                    "mediaType": .string(mediaType),
                    "data": .string(data.base64EncodedString()),
                ]),
            ],
            timeout: 180
        )
        guard let receiptId = value["receiptId"]?.stringValue else {
            throw DSHRemoteError(code: "gateway/internal", message: "上传没有返回回执")
        }
        let file = value["file"]
        return UploadedFile(
            receiptId: receiptId,
            attachmentId: file?["attachmentId"]?.stringValue ?? "",
            name: file?["name"]?.stringValue ?? name,
            bytes: file?["bytes"]?.intValue ?? data.count
        )
    }

    // MARK: - 服务器文件与图片链接

    /// 取服务器文件字节（图片、文本等）
    func serverFile(path: String) async throws -> Data {
        try await rpc.fetchServerFile(path: path)
    }

    /// 给服务器上的文件生成一个独立的 HTTPS 链接。
    ///
    /// 形如 `https://<你的服务器>/api/file?path=/path/to/photo.png`，
    /// 用「域名 + 端口 + 目录层级 + 文件名」唯一确定一个文件。
    /// 浏览器里带上登录 Cookie 就能直接打开。
    func serverFileLink(path: String) -> URL? {
        guard let base = rpc.baseURL as URL? else { return nil }
        var components = URLComponents(string: base.absoluteString + "/api/file")
        components?.queryItems = [URLQueryItem(name: "path", value: path)]
        return components?.url
    }

    // MARK: - 工作区文件浏览

    struct WorkspaceEntry: Identifiable, Equatable {
        let name: String
        let isDirectory: Bool
        let size: Int?
        var id: String { name }

        /// 判断是不是可以直接预览的图片
        var isImage: Bool {
            let ext = (name as NSString).pathExtension.lowercased()
            return ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "svg"].contains(ext)
        }
    }

    /// `workspaceFiles/list` —— 列工作区目录。
    ///
    /// 注意参数名是 `workspaceFileScopeId`（Typert 的 scope 投影），不是 `sessionId`，
    /// 而且路径必须落在该会话的工作区内。
    func listWorkspace(scope sessionId: String, path: String) async throws -> [WorkspaceEntry] {
        let value = try await rpc.call("workspaceFiles/list", args: [
            "workspaceFileScopeId": .string(sessionId),
            "path": .string(path),
        ])
        let entries = value["entries"]?.arrayValue ?? []
        return entries.compactMap { entry in
            guard let name = entry["name"]?.stringValue else { return nil }
            return WorkspaceEntry(
                name: name,
                isDirectory: entry["type"]?.stringValue == "directory",
                size: entry["size"]?.intValue
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - 工具

    /// 把 mux 的原始 JSON 流映射成类型化流
    private func mapStream<T>(
        _ raw: AsyncThrowingStream<JSONValue, Error>,
        _ parse: @escaping (JSONValue) -> T?
    ) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in raw {
                        if let parsed = parse(value) {
                            continuation.yield(parsed)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}