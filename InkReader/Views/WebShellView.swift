import SwiftUI
import UIKit
import WebKit

/// 套壳主界面：WKWebView 加载本地代理，网页内容原样呈现（UI 与手机 web 完全一致）。
/// 不加原生导航栏，网页自己占满屏幕，和主屏幕 PWA 的观感一致。
/// 顶部状态栏区域染成网页当前底色，避免浅色/夜间主题下出现突兀白条。
struct WebShellView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var showSettings = false
    @State private var showMenu = false
    @State private var reloadToken = 0
    // 默认日间底色，加载后由网页实际底色覆盖
    @State private var pageBg = Color(red: 245/255, green: 242/255, blue: 234/255)
    @State private var pageIsDark = false
    // 网页当前主题的配色（取自网页 CSS 变量），右侧抽屉与左侧侧栏同色同质感
    @State private var palette = ShellPalette()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // 状态栏区域底色：跟随网页，消除白条
            pageBg.ignoresSafeArea()
            WebViewContainer(reloadToken: $reloadToken, pageBg: $pageBg, pageIsDark: $pageIsDark,
                             showMenu: $showMenu, palette: $palette)
                .ignoresSafeArea(edges: .bottom)

            if showMenu {
                // 遮罩：与左侧侧栏遮罩完全一致（rgba(0,0,0,.35)，出现/消失无过渡）
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { showMenu = false }
                    .transition(.identity)
                    .zIndex(1)

                // 右侧抽屉：左侧侧栏的镜像（同宽、同全高、同字体间距、同滑入动画）
                moreDrawer
                    .transition(.move(edge: .trailing))
                    .zIndex(2)
            }
        }
        .animation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.22), value: showMenu)
        .preferredColorScheme(pageIsDark ? .dark : .light)
        .sheet(isPresented: $showSettings) {
            SetupView(onSaved: {
                reloadToken += 1
            })
            .environmentObject(settings)
        }
    }

    /// 右侧抽屉：规格照搬手机端 `.sidebar` —— 宽 268、全高贴右缘、左侧 1px 描边、左向阴影，
    /// 顶部「墨阅」标识、中间条目标题、底部诗句，仅条目内容换成刷新 / 服务器地址 / 取消。
    private var moreDrawer: some View {
        VStack(spacing: 0) {
            // brand：19px 粗体、字距 2、34×34 圆角 8 图标，上 18 左右 18 下 18
            HStack(spacing: 10) {
                if let logo = Self.logo {
                    Image(uiImage: logo)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                Text("墨阅")
                    .font(.system(size: 19, weight: .bold))
                    .kerning(2)
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 0)
            }
            .padding(.top, 18)
            .padding(.horizontal, 18)
            .padding(.bottom, 18)

            // nav：padding 0 12、项间距 2；每项 padding 11/14、圆角 6、字号 15、图标列宽 18、色 ink-2
            VStack(spacing: 2) {
                drawerRow(icon: "arrow.clockwise", title: "刷新") {
                    showMenu = false
                    // 刷新 = 清掉沙盒后立刻重拉热更新，等新资源落地再重载。
                    // 旧实现清完直接 load()，本地代理会回落内置旧前端，导致工具栏又显示；必须重载回来。
                    let token = $reloadToken
                    WebAssetUpdater.shared.refresh(base: LocalProxyServer.shared.baseURLString) {
                        token.wrappedValue += 1
                    }
                }
                drawerRow(icon: "server.rack", title: "服务器地址") {
                    showMenu = false
                    // 等抽屉收起后再弹设置页，避免两个模态切换打架
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showSettings = true }
                }
                drawerRow(icon: "xmark", title: "取消") {
                    showMenu = false
                }
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 0)

            // sidebar-foot：上边线、宋体 12、行高 1.9、字距 .08em、ink-2、居中、透明度 .8
            Text("书卷多情似故人\n晨昏忧乐每相亲")
                .font(.custom("Songti SC", size: 12))
                .kerning(0.96)
                .lineSpacing(8)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.ink2)
                .opacity(0.8)
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
                .overlay(alignment: .top) {
                    Rectangle().fill(palette.line).frame(height: 1)
                }
        }
        .frame(width: 268)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(palette.surface.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .leading) {
            Rectangle().fill(palette.line).frame(width: 1).ignoresSafeArea(edges: .bottom)
        }
        .shadow(color: Color.black.opacity(0.12), radius: 12, x: -6, y: 0)
    }

    private func drawerRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .regular))
                    .frame(width: 18)
                    .opacity(0.8)
                Text(title)
                    .font(.system(size: 15))
                Spacer(minLength: 0)
            }
            .foregroundStyle(palette.ink2)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SideRowStyle(pressed: palette.surface2))
    }

    /// 抽屉顶部图标：取 App 内置的网页同款 180 图标
    private static let logo: UIImage? = {
        if let url = Bundle.main.url(forResource: "icon-180", withExtension: "png", subdirectory: "WebAssets"),
           let img = UIImage(contentsOfFile: url.path) {
            return img
        }
        if let url = Bundle.main.url(forResource: "icon-180", withExtension: "png"),
           let img = UIImage(contentsOfFile: url.path) {
            return img
        }
        return nil
    }()
}

/// 网页当前主题的关键颜色：直接读网页 CSS 变量，保证抽屉与左侧侧栏逐色一致
private struct ShellPalette {
    var surface = Color(red: 255.0/255, green: 253.0/255, blue: 247.0/255)   // #fffdf7
    var surface2 = Color(red: 238.0/255, green: 233.0/255, blue: 221.0/255)  // #eee9dd
    var ink = Color(red: 32.0/255, green: 29.0/255, blue: 23.0/255)          // #201d17
    var ink2 = Color(red: 93.0/255, green: 87.0/255, blue: 74.0/255)         // #5d574a
    var line = Color(red: 222.0/255, green: 215.0/255, blue: 199.0/255)      // #ded7c7
}

/// 侧栏条目按压样式：圆角 6 的 surface-2 高亮（对齐网页 .nav-item 按下效果）
private struct SideRowStyle: ButtonStyle {
    var pressed: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressed : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
    }
}

/// 监听网页主题变化，读取 body 实际背景与主题 CSS 变量回传给 SwiftUI
private final class ThemeBridge: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    var onTheme: ((Color, Bool, ShellPalette) -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let webView = webView else { return }
        let js = """
        (function(){
          var cs = getComputedStyle(document.documentElement);
          function v(n){ return (cs.getPropertyValue(n) || '').trim(); }
          return [getComputedStyle(document.body).backgroundColor,
                  v('--surface'), v('--surface-2'), v('--ink'), v('--ink-2'), v('--line')].join('||');
        })()
        """
        webView.evaluateJavaScript(js) { result, _ in
            guard let s = result as? String else { return }
            let parts = s.components(separatedBy: "||")
            guard let bg = parts.first else { return }
            let nums = bg.split(separator: "(").last?.split(separator: ")").first?
                .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard let n = nums, n.count >= 3 else { return }
            // 相对亮度，判断是否深色主题（状态栏文字要跟着反转）
            let lum = 0.299 * n[0] + 0.587 * n[1] + 0.114 * n[2]
            let dark = lum < 128
            let color = Color(red: CGFloat(n[0] / 255), green: CGFloat(n[1] / 255), blue: CGFloat(n[2] / 255))
            var p = ShellPalette()
            if parts.count >= 6 {
                if let c = Self.hex(parts[1]) { p.surface = c }
                if let c = Self.hex(parts[2]) { p.surface2 = c }
                if let c = Self.hex(parts[3]) { p.ink = c }
                if let c = Self.hex(parts[4]) { p.ink2 = c }
                if let c = Self.hex(parts[5]) { p.line = c }
            }
            DispatchQueue.main.async { self.onTheme?(color, dark, p) }
        }
    }

    /// 解析网页 CSS 变量里的 hex 颜色（#rrggbb / #rgb）
    private static func hex(_ raw: String) -> Color? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("#") else { return nil }
        s.removeFirst()
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xFF) / 255,
                     green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }
}

/// 接收网页顶栏「更多」按钮的点击，交给 SwiftUI 弹出右侧抽屉
private final class MenuBridge: NSObject, WKScriptMessageHandler {
    var onOpen: (() -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        DispatchQueue.main.async { self.onOpen?() }
    }
}

/// UIViewRepresentable 包装 WKWebView
private struct WebViewContainer: UIViewRepresentable {
    @Binding var reloadToken: Int
    @Binding var pageBg: Color
    @Binding var pageIsDark: Bool
    @Binding var showMenu: Bool
    @Binding var palette: ShellPalette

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
        bridge.onTheme = { color, dark, p in
            self.pageBg = color
            self.pageIsDark = dark
            self.palette = p
        }
        context.coordinator.bridge = bridge
        config.userContentController.add(bridge, name: "moyueTheme")

        // 顶栏「更多」按钮通道：网页发消息，原生弹出右侧抽屉（刷新 / 服务器地址）
        let menuBridge = MenuBridge()
        menuBridge.onOpen = { self.showMenu = true }
        context.coordinator.menuBridge = menuBridge
        config.userContentController.add(menuBridge, name: "moyueMenu")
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
        var menuBridge: MenuBridge?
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
