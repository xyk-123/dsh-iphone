import Foundation
import SwiftUI

/// 一个服务端的运行时连接：登录 → 建 WebSocket → 断线重连。
///
/// HTTP 一元调用（`HTTPRPC`）和 WS 多路复用（`MuxClient`）共用同一个
/// `dsh_session` Cookie。Cookie 失效时 HTTP 层会回调，这里触发重新登录。
@MainActor
final class ServerConnection: ObservableObject {

    enum Phase: Equatable {
        case idle
        case authenticating
        case connecting
        case ready
        case failed(String)

        var isReady: Bool { self == .ready }
    }

    let server: ServerConfig
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastError: String?

    private let auth = AuthService()
    private var mux: MuxClient?
    private var rpc: HTTPRPC?
    private var _api: DSHAPI?

    /// 审批 / 交互式提问的远程事件客户端（每个服务端一条 $events 流）
    let remoteEvents = RemoteEventsClient()

    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    private var isStopped = false

    var api: DSHAPI? { _api }
    var cookie: String? { rpc?.cookie }

    init(server: ServerConfig) {
        self.server = server
    }

    // MARK: - 幂等连接

    func ensureConnected() async {
        if phase.isReady { return }
        if let existing = connectTask {
            await existing.value
            return
        }
        let task = Task { await self.performConnect() }
        connectTask = task
        await task.value
        connectTask = nil
    }

    func connect() async {
        connectTask?.cancel()
        connectTask = nil
        await ensureConnected()
    }

    private func performConnect() async {
        isStopped = false
        reconnectTask?.cancel()
        reconnectTask = nil
        await teardown()

        guard let base = server.baseURL, let muxURL = server.muxURL else {
            phase = .failed("服务器地址无效")
            lastError = "服务器地址无效"
            return
        }

        do {
            phase = .authenticating
            let cookie = try await auth.login(server: server)

            let http = HTTPRPC(baseURL: base, cookie: cookie)
            http.onUnauthorized = { [weak self] in
                Task { @MainActor in self?.handleUnauthorized() }
            }
            rpc = http

            phase = .connecting
            let client = MuxClient(url: muxURL, cookieHeader: cookie)
            mux = client
            attachTransportWatcher(client)
            try await client.connect()

            _api = DSHAPI(rpc: http, mux: client)

            phase = .ready
            lastError = nil
            reconnectAttempt = 0
            remoteEvents.start(mux: client, rpc: http)
            AppDatabase.shared.touchServer(id: server.id)
        } catch {
            phase = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            scheduleReconnect()
        }
    }

    func stop() {
        isStopped = true
        reconnectTask?.cancel()
        reconnectTask = nil
        Task { await teardown() }
        phase = .idle
    }

    private func teardown() async {
        remoteEvents.stop()
        mux?.disconnect()
        mux = nil
        rpc = nil
        _api = nil
    }

    // MARK: - 底层断线感知

    /// WebSocket 一掉线就把状态切到 failed。
    ///
    /// 不做的话 phase 会一直停在 .ready：界面以为在线、其实数据早停了，
    /// 表现为「显示在线但内容不动」。现在掉线立刻转 failed 并排队重连。
    private func attachTransportWatcher(_ client: MuxClient) {
        client.onStateChange = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed(let message):
                guard self.phase.isReady || self.phase == .connecting else { return }
                self.lastError = message
                self.phase = .failed(message)
                self.reconnectAttempt = 0
                self.scheduleReconnect(delay: 2)
            case .connected:
                if self.phase != .ready { self.phase = .ready }
            case .idle, .connecting:
                break
            }
        }
    }

    // MARK: - 失效与重连

    private func handleUnauthorized() {
        guard !isStopped else { return }
        lastError = "登录状态已失效，正在重新登录…"
        phase = .failed(lastError ?? "")
        reconnectAttempt = 0
        scheduleReconnect(delay: 1)
    }

    /// 指数退避：2s → 4s → … → 最多 30s
    private func scheduleReconnect(delay: Double? = nil) {
        guard !isStopped else { return }
        reconnectTask?.cancel()
        reconnectAttempt += 1
        let wait = delay ?? min(30, pow(2.0, Double(reconnectAttempt)))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.performConnect()
        }
    }

    func retry() {
        reconnectAttempt = 0
        phase = .idle
        Task { await connect() }
    }
}