import Foundation

/// DSH 的 WebSocket 多路复用客户端。
///
/// 服务端只有一条 WebSocket（`/api/remote.mux`），所有 RPC 和长连接订阅都是
/// 这条连接上的逻辑流。这个类的职责：
///   1. 维护唯一一条连接
///   2. 给每个逻辑流分配 streamId，按 streamId 分发回包
///   3. 把「一次性调用」和「流式订阅」都表达成同一个底层原语
///
/// 之所以要严格走 mux 而不是每个会话开一条连接：服务端按连接做会话投影与事件
/// 转发，连接数一多反而更慢、更容易丢事件。
@MainActor
final class MuxClient {

    enum ConnectionState: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    private(set) var state: ConnectionState = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    var onStateChange: ((ConnectionState) -> Void)?

    private let url: URL
    private let cookieHeader: String

    private var session: URLSession
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?

    /// 一次性调用：等第一条 item
    private var rpcContinuations: [String: CheckedContinuation<JSONValue, Error>] = [:]
    /// 流式订阅
    private var streamContinuations: [String: AsyncThrowingStream<JSONValue, Error>.Continuation] = [:]

    private var generation = 0
    private var isClosed = false

    init(url: URL, cookieHeader: String) {
        self.url = url
        self.cookieHeader = cookieHeader

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = false
        config.httpCookieStorage = .shared
        config.httpShouldSetCookies = true
        // WebSocket 不走 URL 缓存
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    // MARK: - 连接管理

    func connect() async throws {
        guard state != .connected else { return }
        isClosed = false
        state = .connecting

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        if !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        // 某些反向代理会检查 Origin
        if let scheme = url.scheme, let host = url.host {
            request.setValue("\(scheme == "wss" ? "https" : "http")://\(host)", forHTTPHeaderField: "Origin")
        }

        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 64 * 1024 * 1024
        task = socket
        socket.resume()

        // 用一个哨兵确认连接真的可用：等服务端第一条消息或超时
        // URLSessionWebSocketTask 没有 open 回调，靠首帧/超时判断
        generation += 1
        let myGeneration = generation

        // 启动接收循环
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(generation: myGeneration)
        }

        // 握手是否成功不能只靠 socket.resume() 判断（URLSession 没有 open 回调），
        // 用一条轻量订阅探活：能收到首帧就说明握手 + Cookie + 协议全通。
        do {
            try await probeConnectivity(generation: myGeneration)
            state = .connected
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }

        startPing()
    }

    func disconnect() {
        isClosed = true
        generation += 1
        pingTask?.cancel(); pingTask = nil
        receiveTask?.cancel(); receiveTask = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        failAllStreams(MuxError.disconnected)
        state = .idle
    }

    /// 用 `workspace/follow` 的首帧确认连接真的可用
    private func probeConnectivity(generation myGeneration: Int) async throws {
        let streamId = "probe-" + UUID().uuidString
        let payload = JSONValue.object(["args": .object([:])])

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var settled = false
            let settle: (Error?) -> Void = { error in
                guard !settled else { return }
                settled = true
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }

            let timeout = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15 * 1_000_000_000)
                settle(MuxError.timeout)
            }

            let probeStream = AsyncThrowingStream<JSONValue, Error> { continuation in
                streamContinuations[streamId] = continuation
                continuation.onTermination = { _ in
                    Task { @MainActor in self.streamContinuations.removeValue(forKey: streamId) }
                }
                send(.open(streamId: streamId, endpoint: "workspace/follow", payload: payload))
            }

            Task { @MainActor in
                do {
                    for try await _ in probeStream {
                        timeout.cancel()
                        settle(nil)
                        send(.cancel(streamId: streamId))
                        streamContinuations.removeValue(forKey: streamId)
                        return
                    }
                    timeout.cancel()
                    settle(MuxError.disconnected)
                } catch {
                    timeout.cancel()
                    settle(error)
                }
            }
        }
    }

    private func startPing() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25 * 1_000_000_000)
                guard let self, let task = self.task else { return }
                task.sendPing { _ in }
            }
        }
    }

    // MARK: - 接收循环

    private func receiveLoop(generation myGeneration: Int) async {
        guard let socket = task else { return }
        while !Task.isCancelled {
            do {
                let message = try await socket.receive()
                if Task.isCancelled { return }
                switch message {
                case .string(let text):
                    handle(text: text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handle(text: text)
                    }
                @unknown default:
                    break
                }
            } catch {
                if Task.isCancelled || isClosed { return }
                // 连接断了：把错误广播给所有在等的流，让上层去重连
                state = .failed(error.localizedDescription)
                failAllStreams(MuxError.disconnected)
                return
            }
        }
    }

    private func handle(text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let message = MuxServerMessage.parse(json) else {
            return
        }

        switch message {
        case let .item(streamId, value):
            if let cont = rpcContinuations.removeValue(forKey: streamId) {
                cont.resume(returning: value ?? .null)
                send(.cancel(streamId: streamId))
                return
            }
            if let cont = streamContinuations[streamId] {
                cont.yield(value ?? .null)
            }

        case let .error(streamId, code, message, _):
            let error = DSHRemoteError(code: code, message: message)
            if let cont = rpcContinuations.removeValue(forKey: streamId) {
                cont.resume(throwing: error)
                return
            }
            if let cont = streamContinuations.removeValue(forKey: streamId) {
                cont.finish(throwing: error)
            }

        case let .end(streamId):
            if let cont = rpcContinuations.removeValue(forKey: streamId) {
                // 服务端没给 item 就结束了
                cont.resume(throwing: DSHRemoteError(code: "gateway/internal", message: "服务端未返回数据"))
                return
            }
            if let cont = streamContinuations.removeValue(forKey: streamId) {
                cont.finish()
            }
        }
    }

    // MARK: - 发送

    private func send(_ message: MuxClientMessage) {
        guard let task else { return }
        guard let data = try? JSONEncoder().encode(message.json),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    // MARK: - 一次性调用

    /// 调一个 unary 接口。`args` 直接作为 `{args: ...}` 里的内容。
    func rpc(endpoint: String, args: [String: JSONValue], timeout: TimeInterval = 30) async throws -> JSONValue {
        let streamId = UUID().uuidString
        let payload = JSONValue.object(["args": .object(args)])

        return try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask { @MainActor in
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<JSONValue, Error>) in
                    self.rpcContinuations[streamId] = cont
                    self.send(.open(streamId: streamId, endpoint: endpoint, payload: payload))
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw MuxError.timeout
            }
            do {
                guard let value = try await group.next() else { throw MuxError.timeout }
                group.cancelAll()
                return value
            } catch {
                group.cancelAll()
                if let cont = rpcContinuations.removeValue(forKey: streamId) {
                    cont.resume(throwing: error)
                } else {
                    send(.cancel(streamId: streamId))
                }
                throw error
            }
        }
    }

    // MARK: - 流式订阅

    /// 打开一条长连接逻辑流。调用方取消迭代时会自动给服务端发 cancel。
    func stream(endpoint: String, args: [String: JSONValue]) -> AsyncThrowingStream<JSONValue, Error> {
        let streamId = UUID().uuidString
        let payload = JSONValue.object(["args": .object(args)])

        return AsyncThrowingStream { continuation in
            self.streamContinuations[streamId] = continuation

            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.streamContinuations.removeValue(forKey: streamId) != nil {
                        self.send(.cancel(streamId: streamId))
                    }
                }
            }

            self.send(.open(streamId: streamId, endpoint: endpoint, payload: payload))
        }
    }

    // MARK: - 清理

    private func failAllStreams(_ error: Error) {
        let rpcs = rpcContinuations
        rpcContinuations.removeAll()
        for (_, cont) in rpcs { cont.resume(throwing: error) }

        let streams = streamContinuations
        streamContinuations.removeAll()
        for (_, cont) in streams { cont.finish(throwing: error) }
    }
}

enum MuxError: LocalizedError {
    case disconnected
    case timeout
    case notConnected
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .disconnected: return "连接已断开"
        case .timeout: return "请求超时"
        case .notConnected: return "尚未连接"
        case .unauthorized: return "登录状态已失效"
        }
    }
}