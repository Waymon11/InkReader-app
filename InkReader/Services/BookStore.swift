import Foundation

final class BookStore: ObservableObject {
    @Published var books: [Book] = []
    @Published var loading = false
    @Published var errorMessage: String?

    @MainActor
    func loadBooks() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        let base = Config.shared.normalizedBase
        guard !base.isEmpty, let url = URL(string: "\(base)/api/books") else {
            errorMessage = "尚未配置服务器地址"
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                errorMessage = "服务器返回异常（\((response as? HTTPURLResponse)?.statusCode ?? 0)）"
                return
            }
            let decoded = try JSONDecoder().decode(BooksResponse.self, from: data)
            books = decoded.data
        } catch {
            errorMessage = "连接失败：\(error.localizedDescription)"
        }
    }
}
