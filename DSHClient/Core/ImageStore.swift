import Foundation
import CryptoKit

/// 图片字节的磁盘缓存。
///
/// 两层：内存 `NSCache` 扛热点，磁盘扛冷数据。
/// 有了磁盘层之后，断网也能看到之前加载过的聊天图片和服务器图片。
///
/// 缓存键形如：
///   - `attachment:<serverId>:<sessionId>:<attachmentId>` —— 聊天里的图片
///   - `file:<serverId>:<absPath>`                        —— 服务器上的文件
final class ImageStore {

    static let shared = ImageStore()

    private let directory: URL
    private let memory = NSCache<NSString, NSData>()
    private let queue = DispatchQueue(label: "com.dsh.client.imagestore", qos: .utility)

    private init() {
        let caches = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("DSHImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        memory.countLimit = 60
    }

    // MARK: - 读写

    func data(for key: String) -> Data? {
        if let cached = memory.object(forKey: key as NSString) {
            return cached as Data
        }
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        memory.setObject(data as NSData, forKey: key as NSString)
        return data
    }

    func store(_ data: Data, for key: String) {
        guard !data.isEmpty else { return }
        memory.setObject(data as NSData, forKey: key as NSString)
        let url = fileURL(for: key)
        queue.async {
            try? data.write(to: url, options: .atomic)
        }
    }

    func has(key: String) -> Bool {
        if memory.object(forKey: key as NSString) != nil { return true }
        return FileManager.default.fileExists(atPath: fileURL(for: key).path)
    }

    /// 清空全部图片缓存（设置页用）
    func clearAll() {
        memory.removeAllObjects()
        queue.async { [directory] in
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// 当前占用（字节）
    func diskSize() -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: UInt64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += UInt64(size)
            }
        }
        return total
    }

    // MARK: - 键

    /// 键太长时用哈希做文件名，避免路径长度问题
    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(String(hex.prefix(2)))
            .appendingPathComponent(String(hex.dropFirst(2)) + ".bin")
            .ensureParentDirectory()
    }
}

private extension URL {
    /// 确保父目录存在（写文件前调用）
    func ensureParentDirectory() -> URL {
        let parent = deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return self
    }
}