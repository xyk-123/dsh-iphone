import Foundation

/// 一元 RPC 的 HTTP 传输层。
///
/// 服务端约定（实测）：
/// ```
/// POST /api/<namespace>/<method>
/// Content-Type: application/json
/// Cookie: dsh_session=...
///
/// {"type":"client-request","rpcId":"<uuid>","method":"<ns>/<method>",
///  "payload":{"args":{ ... }}}
/// ```
/// 响应：
/// ```
/// {"type":"server-response","rpcId":"...","result":{"ok":true,"value":{...}}}
/// {"type":"server-response","rpcId":"...","result":{"ok":false,"error":{...}}}
/// ```
///
/// 注意 `payload` 里**只能有一个** `args` 对象，且 `args` 的字段名必须和
/// Host 方法的形参名一致：
///   - 多数方法：`args: {"request": {...}}`
///   - `session/list`：`args: {"_request": {}}`
///   - 无参方法：`args: {}`
@MainActor
final class HTTPRPC {

    private(set) var baseURL: URL
    private(set) var cookie: String?

    /// Cookie 失效时回调一次，让上层去重新登录
    var onUnauthorized: (() -> Void)?
    private var notifiedUnauthorized = false

    private let session: URLSession
    /// 下载文件用：手动处理重定向，保证 Cookie 不丢
    private lazy var rawSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 45
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: RedirectStopper(), delegateQueue: nil)
    }()

    init(baseURL: URL, cookie: String) {
        self.baseURL = baseURL
        self.cookie = cookie

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    func updateCookie(_ cookie: String) {
        self.cookie = cookie
        notifiedUnauthorized = false
    }

    // MARK: - 调用

    func call(
        _ endpoint: String,
        args: [String: JSONValue] = [:],
        timeout: TimeInterval? = nil
    ) async throws -> JSONValue {
        guard let cookie, !cookie.isEmpty else {
            notifyUnauthorized()
            throw DSHRemoteError(code: "gateway/unauthorized", message: "登录状态已失效")
        }
        guard let url = URL(string: baseURL.absoluteString + "/api/" + endpoint) else {
            throw DSHRemoteError(code: "gateway/internal", message: "接口地址无效")
        }

        let rpcId = UUID().uuidString
        let envelope: [String: Any] = [
            "type": "client-request",
            "rpcId": rpcId,
            "method": endpoint,
            "payload": ["args": jsonObject(from: args)],
        ]

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout ?? 30
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(AuthService.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: envelope)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DSHRemoteError(code: "gateway/transport", message: error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw DSHRemoteError(code: "gateway/internal", message: "响应不是 HTTP 响应")
        }

        // 网关对过期 Cookie 回 302 跳到登录页，URLSession 跟随后会拿到登录页 HTML（HTTP 200）
        if http.statusCode == 200, http.url?.path.hasPrefix("/dsh_login") == true {
            notifyUnauthorized()
            throw DSHRemoteError(code: "gateway/unauthorized", message: "登录状态已失效，请重新登录")
        }

        switch http.statusCode {
        case 200:
            break
        case 302, 401, 403:
            notifyUnauthorized()
            throw DSHRemoteError(code: "gateway/unauthorized", message: "登录状态已失效，请重新登录")
        case 404:
            throw DSHRemoteError(
                code: "gateway/not-found",
                message: "服务器没有这个接口：\(endpoint)。可能服务端版本与客户端不匹配。"
            )
        default:
            let snippet = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw DSHRemoteError(code: "gateway/http-\(http.statusCode)", message: snippet)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any] else {
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? "<empty>"
            throw DSHRemoteError(code: "gateway/internal", message: "无法解析响应：\(snippet)")
        }

        if (result["ok"] as? Bool) == true {
            guard let value = result["value"] else {
                return .null
            }
            return JSONValue.fromAny(value) ?? .null
        }

        let error = result["error"] as? [String: Any]
        let code = error?["code"] as? String ?? "gateway/internal"
        let message = error?["message"] as? String ?? "未知错误"
        throw DSHRemoteError(code: code, message: message)
    }

    /// 试探某端点是否存在（用于 `session/page` / `session/events` 兼容）
    func probe(_ endpoint: String, args: [String: JSONValue] = [:]) async -> Bool {
        do {
            _ = try await call(endpoint, args: args)
            return true
        } catch let error as DSHRemoteError {
            return error.code != "gateway/not-found"
        } catch {
            return false
        }
    }

    // MARK: - 服务器文件（图片）

    /// 取服务器上的文件字节：`GET /api/file?path=<绝对路径>`
    ///
    /// 服务端第一次会回 302 补一个版本号参数（缓存校验），所以这里手写一次
    /// 重定向跟随 —— 顺带保证 302 之后仍然带上 Cookie（系统自动跟随不保证保留自定义头）。
    func fetchServerFile(path: String) async throws -> Data {
        guard let cookie, !cookie.isEmpty else {
            notifyUnauthorized()
            throw DSHRemoteError(code: "gateway/unauthorized", message: "登录状态已失效")
        }

        var components = URLComponents(string: baseURL.absoluteString + "/api/file")
        components?.queryItems = [URLQueryItem(name: "path", value: path)]
        guard let url = components?.url else {
            throw DSHRemoteError(code: "gateway/bad-request", message: "文件路径无效")
        }

        var current = url
        for _ in 0..<3 {
            var request = URLRequest(url: current)
            request.httpMethod = "GET"
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            request.setValue(AuthService.userAgent, forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 45

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await rawSession.data(for: request)
            } catch {
                throw DSHRemoteError(code: "gateway/transport", message: error.localizedDescription)
            }

            guard let http = response as? HTTPURLResponse else {
                throw DSHRemoteError(code: "gateway/internal", message: "响应不是 HTTP 响应")
            }

            if http.statusCode == 302 || http.statusCode == 307 || http.statusCode == 308,
               let location = http.value(forHTTPHeaderField: "Location"),
               let next = URL(string: location, relativeTo: current) {
                current = next.absoluteURL
                continue
            }

            switch http.statusCode {
            case 200:
                return data
            case 401, 403:
                notifyUnauthorized()
                throw DSHRemoteError(code: "gateway/unauthorized", message: "登录状态已失效")
            case 404:
                throw DSHRemoteError(code: "workspace-file/not-found", message: "文件不存在")
            default:
                let snippet = String(data: data.prefix(160), encoding: .utf8) ?? ""
                throw DSHRemoteError(code: "gateway/http-\(http.statusCode)", message: snippet)
            }
        }
        throw DSHRemoteError(code: "gateway/internal", message: "文件重定向次数过多")
    }

    // MARK: - 工具

    private func notifyUnauthorized() {
        guard !notifiedUnauthorized else { return }
        notifiedUnauthorized = true
        onUnauthorized?()
    }

    private func jsonObject(from args: [String: JSONValue]) -> Any {
        var out: [String: Any] = [:]
        for (key, value) in args {
            out[key] = Self.any(from: value)
        }
        return out
    }

    private static func any(from value: JSONValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map { any(from: $0) }
        case .object(let o):
            var out: [String: Any] = [:]
            for (k, v) in o { out[k] = any(from: v) }
            return out
        }
    }
}

extension JSONValue {
    /// 从 `JSONSerialization.jsonObject` 的产物还原
    static func fromAny(_ value: Any) -> JSONValue? {
        switch value {
        case is NSNull:
            return .null
        case let b as Bool:
            return .bool(b)
        case let n as NSNumber:
            // Foundation 会把 Bool 也当 NSNumber，靠类型判断区分
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        case let s as String:
            return .string(s)
        case let a as [Any]:
            return .array(a.compactMap { JSONValue.fromAny($0) })
        case let o as [String: Any]:
            var out: [String: JSONValue] = [:]
            for (k, v) in o {
                out[k] = JSONValue.fromAny(v) ?? .null
            }
            return .object(out)
        default:
            return nil
        }
    }
}

/// 阻止 URLSession 自动跟随重定向，改由调用方手动处理
final class RedirectStopper: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
