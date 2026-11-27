import Foundation

/// 会话列表的离线缓存模型。
///
/// 存在的意义：没网时也要能进「消息」页，看到上次连上时的会话和内容。
/// 缓存里存的是列表行需要的全部字段，避免离线时还要回表查。
enum SessionCacheModel {

    struct Row: Codable, Equatable {
        var id: String
        var title: String
        var running: Bool
        var updatedAt: Double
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
    }

    struct Workspace: Codable, Equatable {
        var id: String
        var title: String
        var path: String
        var sessionIds: [String]
    }

    struct Snapshot: Codable, Equatable {
        var rows: [Row]
        var workspaces: [Workspace]
        var archived: [String]
        var pinned: [String]
        var savedAt: Double
    }
}