import SwiftUI
import WebKit

/// 套壳主界面：WKWebView 加载本地代理，网页内容原样呈现（UI 与手机 web 完全一致）。
/// 不加原生导航栏，网页自己占满屏幕，和主屏幕 PWA 的观感一致。
/// 顶部状态栏区域染成网页当前底色，避免浅色/夜间主题下出现突兀白条。
struct WebShellView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var showSettings = false
    @State private var reloadToken = 0
    // 默认日间底色，加载后由网页实际底色覆盖
    @State private var pageBg = Color(red: 245/255, green: 242/255, blue: 234/255)
    @State private var pageIsDark = false

    var body: some View {
        ZStack {
            // 状态栏区域底色：跟随网页，消除白条
            pageBg.ignoresSafeArea()
            WebViewContainer(reloadToken: $reloadToken, pageBg: $pageBg, pageIsDark: $pageIsDark,
                             showSettings: $showSettings)
                .ignoresSafeArea(edges: .bottom)
        }
        .preferredColorScheme(pageIsDark ? .dark : .light)
        .sheet(isPresented: $showSettings) {
            SetupView(onSaved: {
                reloadToken += 1
            })
            .environmentObject(settings)
        }
    }
}

/// 监听网页主题变化，读取 body 实际背景色回传给 SwiftUI
private final class ThemeBridge: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    var onTheme: ((Color, Bool) -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let webView = webView else { return }
        webView.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") { result, _ in
            guard let s = result as? String else { return }
            let nums = s.split(separator: "(").last?.split(separator: ")").first?
                .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard let n = nums, n.count >= 3 else { return }
            // 相对亮度，判断是否深色主题（状态栏文字要跟着反转）
            let lum = 0.299 * n[0] + 0.587 * n[1] + 0.114 * n[2]
            let dark = lum < 128
            let color = Color(red: CGFloat(n[0] / 255),
                              green: CGFloat(n[1] / 255),
                              blue: CGFloat(n[2] / 255))
            DispatchQueue.main.async { self.onTheme?(color, dark) }
        }
    }
}

/// 接收设置页「刷新」「服务器地址」的指令，交给原生执行
private final class ActionBridge: NSObject, WKScriptMessageHandler {
    var onAction: ((String) -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        let cmd = (message.body as? String) ?? ""
        DispatchQueue.main.async { self.onAction?(cmd) }
    }
}

/// UIViewRepresentable 包装 WKWebView
private struct WebViewContainer: UIViewRepresentable {
    @Binding var reloadToken: Int
    @Binding var pageBg: Color
    @Binding var pageIsDark: Bool
    @Binding var showSettings: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        // 启动本地代理
        LocalProxyServer.shared.start()

        let config = WKWebViewConfiguration()
        // 允许本地文件访问 / 内联媒体，保证网页功能完整
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptEnabled = true

        // 注入主题监听：页面就绪与 data-theme 变化时通知壳，不改动网页源码
        let bridge = ThemeBridge()
        bridge.onTheme = { color, dark in
            self.pageBg = color
            self.pageIsDark = dark
        }
        context.coordinator.bridge = bridge
        config.userContentController.add(bridge, name: "moyueTheme")

        // 设置页客户端操作通道：refresh = 重拉热更新后重载；server = 弹出服务器设置
        let actionBridge = ActionBridge()
        actionBridge.onAction = { cmd in
            switch cmd {
            case "refresh":
                // 刷新 = 清掉沙盒后立刻重拉热更新，等新资源落地再重载。
                // 清完直接 load() 会回落内置旧前端，必须等 refresh 完成再重载。
                WebAssetUpdater.shared.refresh(base: LocalProxyServer.shared.baseURLString) {
                    self.reloadToken += 1
                }
            case "server":
                self.showSettings = true
            default:
                break
            }
        }
        context.coordinator.actionBridge = actionBridge
        config.userContentController.add(actionBridge, name: "moyueAction")
        let hook = """
        (function(){
          function notify(){ try{ window.webkit.messageHandlers.moyueTheme.postMessage('x'); }catch(e){} }
          if (document.body) notify(); else document.addEventListener('DOMContentLoaded', notify);
          if (window.MutationObserver) {
            new MutationObserver(notify).observe(document.documentElement,
              {attributes:true, attributeFilter:['data-theme']});
          }
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: hook, injectionTime: .atDocumentEnd, forMainFrameOnly: true))

        let webView = WKWebView(frame: .zero, configuration: config)
        // 关掉 WKWebView 原生橡皮筋回弹：翻页阅读时上下拉会拽出空白、顶栏跟着漂移，
        // 这是原生层行为，网页 CSS 的 overflow/overscroll 管不住，必须从壳里关。
        webView.scrollView.bounces = false
        webView.allowsBackForwardNavigationGestures = true
        bridge.webView = webView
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
        var bridge: ThemeBridge?
        var actionBridge: ActionBridge?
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
