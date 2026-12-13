import SwiftUI

struct BookListView: View {
    @StateObject private var store = BookStore()
    @EnvironmentObject private var settings: AppSettings
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            Group {
                if store.loading && store.books.isEmpty {
                    ProgressView("加载书库…")
                } else if let err = store.errorMessage, store.books.isEmpty {
                    ContentUnavailableView {
                        Label("连接失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(err)
                    } actions: {
                        Button("重试") { Task { await store.loadBooks() } }
                        Button("修改地址") { showSettings = true }
                    }
                } else {
                    List(store.books) { book in
                        BookRow(book: book)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("书架 · \(store.books.count)")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SetupView()
                    .environmentObject(settings)
            }
            .refreshable { await store.loadBooks() }
            .task { await store.loadBooks() }
        }
    }
}

private struct BookRow: View {
    let book: Book

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: Config.shared.coverURL(bookId: book.id)) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().scaledToFit()
                default:
                    Color.gray.opacity(0.15)
                }
            }
            .frame(width: 56, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 4) {
                Text(book.name).font(.headline).lineLimit(2)
                if !book.author.isEmpty {
                    Text(book.author).font(.subheadline).foregroundStyle(.secondary)
                }
                if !book.latestChapter.isEmpty {
                    Text(book.latestChapter).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 8) {
                    if !book.kind.isEmpty { Text(book.kind) }
                    if !book.bookStatus.isEmpty { Text(book.bookStatus) }
                    if book.totalChapters > 0 { Text("\(book.totalChapters)章") }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}
