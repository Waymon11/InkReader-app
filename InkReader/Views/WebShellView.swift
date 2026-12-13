import SwiftUI
import WebKit

/// 套壳主界面：WKWebView 加载本地代理，网页内容原样呈现（UI 与手机 web 完全一致）。
/// 本地代理负责静态资源离线 + API 转发/缓存，WebView 本身不依赖 Service Worker。
struct WebShellView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var showSettings = false
    @State private var reloadToken = 0

    var body: some View {
        NavigationStack {
            WebViewContainer(reloadToken: $reloadToken)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("墨阅")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                reloadToken += 1
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                            }
                            Button {
                                showSettings = true
                            } label: {
                                Label("服务器地址", systemImage: "gearshape")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .sheet(isPresented: $showSettings) {
                    SetupView(onSaved: {
                        reloadToken += 1
                    })
                    .environmentObject(settings)
                }
        }
    }
}

/// UIViewRepresentable 包装 WKWebView
private struct WebViewContainer: UIViewRepresentable {
    @Binding var reloadToken: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        // 启动本地代理
        LocalProxyServer.shared.start()

        let config = WKWebViewConfiguration()
        // 允许本地文件访问 / 内联媒体，保证网页功能完整
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptEnabled = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.scrollView.bounces = true
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.webView = webView

        context.coordinator.load(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            context.coordinator.load(webView)
        }
    }

    final class Coordinator {
        weak var webView: WKWebView?
        var lastReloadToken: Int = 0
        private var pendingLoad = false

        func load(_ webView: WKWebView) {
            let server = LocalProxyServer.shared
            server.start()
            let port = server.port
            if port > 0 {
                let url = URL(string: "http://127.0.0.1:\(port)/")!
                webView.load(URLRequest(url: url))
            } else {
                // 监听端口尚未就绪，短暂等待后重试（最多约 2 秒）
                pendingLoad = true
                waitForPort(webView, attempts: 0)
            }
        }

        private func waitForPort(_ webView: WKWebView, attempts: Int) {
            guard pendingLoad, attempts < 20 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self = self, self.pendingLoad else { return }
                let port = LocalProxyServer.shared.port
                if port > 0 {
                    self.pendingLoad = false
                    let url = URL(string: "http://127.0.0.1:\(port)/")!
                    webView.load(URLRequest(url: url))
                } else {
                    self.waitForPort(webView, attempts: attempts + 1)
                }
            }
        }
    }
}
