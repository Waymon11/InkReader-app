import Foundation

// 对应 /api/books 返回的单本书（只取书架需要展示的字段）
struct Book: Identifiable, Decodable {
    let id: Int
    let name: String
    let author: String
    let kind: String
    let bookStatus: String
    let latestChapter: String
    let totalChapters: Int
    let coverLocal: String
    let coverUrl: String

    enum CodingKeys: String, CodingKey {
        case id, name, author, kind
        case bookStatus = "book_status"
        case latestChapter = "latest_chapter"
        case totalChapters = "total_chapters"
        case coverLocal = "cover_local"
        case coverUrl = "cover_url"
    }

    // 服务端字段可能是 null 或数字缺失，逐字段兜底，避免整本解析失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? -1
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名"
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        bookStatus = try c.decodeIfPresent(String.self, forKey: .bookStatus) ?? ""
        latestChapter = try c.decodeIfPresent(String.self, forKey: .latestChapter) ?? ""
        totalChapters = try c.decodeIfPresent(Int.self, forKey: .totalChapters) ?? 0
        coverLocal = try c.decodeIfPresent(String.self, forKey: .coverLocal) ?? ""
        coverUrl = try c.decodeIfPresent(String.self, forKey: .coverUrl) ?? ""
    }
}

// /api/books 顶层结构：{ ok, data: [Book] }
struct BooksResponse: Decodable {
    let ok: Bool
    let data: [Book]
}
