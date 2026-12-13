import Foundation

// 服务器地址存本地，首次启动让用户填（局域网 IP 或 Tailscale 地址），源码里不写死任何地址
final class Config {
    static let shared = Config()
    private let key = "inkreader.server_base_url"

    var baseURL: String {
        get { UserDefaults.standard.string(forKey: key) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    var isConfigured: Bool { !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // 去掉尾部斜杠，拼接接口用
    var normalizedBase: String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
    }

    func coverURL(bookId: Int) -> URL? {
        guard !normalizedBase.isEmpty else { return nil }
        return URL(string: "\(normalizedBase)/api/cover/\(bookId)")
    }
}
