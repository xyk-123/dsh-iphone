import Foundation

/// 远程事件流客户端（`$events`）。
///
/// DSH 把「需要人参与」的请求（审批、交互式提问）以 **waterfall 帧**推给客户端：
/// ```
/// {"type":"waterfall","event":"<事件名>","eventId":"...","agentId":"...","request":{...}}
/// ```
/// 客户端必须通过 `$events/result` 明确回复，Agent 才会继续。
///
/// 这里**不硬编码事件名**，而是按 `request.questions` 的形状识别提问/审批 ——
/// 这样服务端改事件名也不会漏掉卡片。识别不了的请求统一回 `next`，
/// 让其它已连接的客户端（比如网页端）去处理，避免把 Agent 卡死。
@MainActor
final class RemoteEventsClient: ObservableObject {

    /// 等待用户处理的请求（按到达顺序）
    @Published private(set) var pendingAsks: [PendingAsk] = []
    @Published private(set) var isReady = false
    @Published private(set) var lastError: String?

    private weak var rpc: HTTPRPC?
    private var mux: MuxClient?
    private var clientId: String?
    private var loopTask: Task<Void, Never>?
    private var isStopped = false

    func start(mux: MuxClient, rpc: HTTPRPC) {
        self.mux = mux
        self.rpc = rpc
        isStopped = false
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    func stop() {
        isStopped = true
        loopTask?.cancel()
        loopTask = nil
        mux = nil
        rpc = nil
        clientId = nil
        isReady = false
        pendingAsks = []
    }

    // MARK: - 主循环（断线自动重开）

    private func runLoop() async {
        var attempt = 0
        while !Task.isCancelled && !isStopped {
            guard let mux else { return }
            let stream = mux.stream(endpoint: "$events", args: [:])
            do {
                for try await frame in stream {
                    if Task.isCancelled || isStopped { return }
                    await handle(frame)
                    attempt = 0
                }
            } catch {
                if Task.isCancelled || isStopped { return }
                lastError = error.localizedDescription
                isReady = false
            }
            if Task.isCancelled || isStopped { return }
            attempt += 1
            let delay = min(15, pow(1.6, Double(attempt)))
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }

    // MARK: - 帧处理

    private func handle(_ value: JSONValue) async {
        guard let type = value["type"]?.stringValue else { return }

        switch type {
        case "ready":
            clientId = value["clientId"]?.stringValue
            isReady = clientId != nil
            lastError = nil

        case "emit":
            // 普通通知；durable 事件流已经覆盖了业务数据，这里忽略
            break

        case "waterfall":
            await handleWaterfall(value)

        case "cancel":
            if let eventId = value["eventId"]?.stringValue {
                pendingAsks.removeAll { $0.eventId == eventId }
            }

        default:
            break
        }
    }

    private func handleWaterfall(_ value: JSONValue) async {
        guard let eventId = value["eventId"]?.stringValue else { return }
        let event = value["event"]?.stringValue ?? ""
        let agentId = value["agentId"]?.stringValue ?? ""
        let request = value["request"]

        // 先清掉同 id 的旧项，避免重连后重复
        pendingAsks.removeAll { $0.eventId == eventId }

        if let ask = AskRequest.parse(request) {
            pendingAsks.append(PendingAsk(
                eventId: eventId,
                event: event,
                agentId: agentId,
                request: ask,
                receivedAt: Date()
            ))
        } else {
            // 不是提问类请求，交回 Host 继续往下走
            await respond(eventId: eventId, outcome: .object(["kind": .string("next")]))
        }
    }

    // MARK: - 作答

    /// 提交答案
    @discardableResult
    func answer(_ ask: PendingAsk, answer: AskAnswer) async -> Bool {
        let outcome: JSONValue = .object([
            "kind": .string("result"),
            "value": answer.json,
        ])
        let ok = await respond(eventId: ask.eventId, outcome: outcome)
        if ok {
            pendingAsks.removeAll { $0.eventId == ask.eventId }
        }
        return ok
    }

    /// 放弃处理（交给其它客户端 / Host 默认逻辑）
    func decline(_ ask: PendingAsk) async {
        _ = await respond(eventId: ask.eventId, outcome: .object(["kind": .string("next")]))
        pendingAsks.removeAll { $0.eventId == ask.eventId }
    }

    /// 明确拒绝（审批场景下等价于「拒绝」）
    func reject(_ ask: PendingAsk, reason: String = "用户拒绝") async {
        let outcome: JSONValue = .object([
            "kind": .string("rejected"),
            "error": .object([
                "name": .string("Error"),
                "message": .string(reason),
            ]),
        ])
        _ = await respond(eventId: ask.eventId, outcome: outcome)
        pendingAsks.removeAll { $0.eventId == ask.eventId }
    }

    private func respond(eventId: String, outcome: JSONValue) async -> Bool {
        guard let rpc, let clientId else {
            lastError = "事件流尚未就绪，无法回复"
            return false
        }
        let args: [String: JSONValue] = [
            "clientId": .string(clientId),
            "eventId": .string(eventId),
            "outcome": outcome,
        ]
        do {
            _ = try await rpc.call("$events/result", args: args, timeout: 30)
            return true
        } catch {
            lastError = "回复失败：\(error.localizedDescription)"
            return false
        }
    }
}