import Foundation
import SwiftUI

/// 聊天消息里图片的加载器。
///
/// 字节走 `session/attachment`，但**先查磁盘缓存**：
/// 加载过的图片断网也能看，重进会话不用重新下载。
@MainActor
final class AttachmentLoader: ObservableObject {
    @Published private(set) var cache: [String: Data] = [:]
    @Published private(set) var failures: [String: String] = [:]

    private var inFlight: Set<String> = []
    private let sessionId: String
    private let serverId: String
    private var api: DSHAPI?

    init(serverId: String, sessionId: String) {
        self.serverId = serverId
        self.sessionId = sessionId
    }

    func attach(api: DSHAPI) {
        self.api = api
    }

    private func key(_ attachmentId: String) -> String {
        "attachment:\(serverId):\(sessionId):\(attachmentId)"
    }

    /// 内存 → 磁盘 → 网络
    func data(for attachmentId: String) -> Data? {
        if let memory = cache[attachmentId] { return memory }
        if let disk = ImageStore.shared.data(for: key(attachmentId)) {
            cache[attachmentId] = disk
            return disk
        }
        return nil
    }

    func failure(for attachmentId: String) -> String? {
        failures[attachmentId]
    }

    func load(_ attachmentId: String, mediaType: String? = nil) async {
        guard !attachmentId.isEmpty else { return }
        if data(for: attachmentId) != nil { return }
        if inFlight.contains(attachmentId) { return }
        guard let api else { return }

        inFlight.insert(attachmentId)
        defer { inFlight.remove(attachmentId) }

        do {
            let bytes = try await api.attachment(
                sessionId: sessionId,
                attachmentId: attachmentId,
                mediaType: mediaType
            )
            cache[attachmentId] = bytes
            ImageStore.shared.store(bytes, for: key(attachmentId))
            failures.removeValue(forKey: attachmentId)
        } catch {
            failures[attachmentId] = error.localizedDescription
        }
    }
}

/// 服务器上文件的加载器（走 `/api/file?path=`）。
///
/// 用来显示工作区里的图片；同样带内存 + 磁盘缓存。
@MainActor
final class ServerFileLoader: ObservableObject {
    @Published private(set) var data: [String: Data] = [:]
    @Published private(set) var failures: [String: String] = [:]

    private var inFlight: Set<String> = []
    private let serverId: String
    private var api: DSHAPI?

    init(serverId: String) {
        self.serverId = serverId
    }

    func attach(api: DSHAPI) {
        self.api = api
    }

    private func key(_ path: String) -> String {
        "file:\(serverId):\(path)"
    }

    func cached(_ path: String) -> Data? {
        if let memory = data[path] { return memory }
        if let disk = ImageStore.shared.data(for: key(path)) {
            data[path] = disk
            return disk
        }
        return nil
    }

    func failure(for path: String) -> String? { failures[path] }

    func load(_ path: String) async {
        guard !path.isEmpty else { return }
        if cached(path) != nil { return }
        if inFlight.contains(path) { return }
        guard let api else { return }

        inFlight.insert(path)
        defer { inFlight.remove(path) }

        do {
            let bytes = try await api.serverFile(path: path)
            data[path] = bytes
            ImageStore.shared.store(bytes, for: key(path))
            failures.removeValue(forKey: path)
        } catch {
            failures[path] = error.localizedDescription
        }
    }
}