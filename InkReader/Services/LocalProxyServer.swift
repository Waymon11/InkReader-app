import Foundation
import Network

/// 本地 HTTP 代理（监听 127.0.0.1 随机端口）
/// - 静态资源从 App bundle 提供：不依赖 Service Worker，永不白屏
/// - /api/ 请求转发到用户配置的远程服务器
/// - 只读 GET（书架/详情/目录/正文/封面）成功时写入沙盒缓存，离线时回读
///
/// WKWebView 访问 http://127.0.0.1:<port>/，网页内所有同域相对路径原样可用。
/// localhost 属安全上下文，localStorage 正常工作。
final class LocalProxyServer: @unchecked Sendable {
    static let shared = LocalProxyServer()

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.moyue.inkreader.proxy", qos: .userInitiated)
    private var handlers = Set<ConnectionHandler>()
    private let cacheDir: URL

    private(set) var port: UInt16 = 0

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        cacheDir = support.appendingPathComponent("OfflineCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    func start() {
        guard listener == nil else { return }
        // 触发 WebAssets 热更新检查（异步、失败静默）；ported 端口就绪后 WebView 才加载
        WebAssetUpdater.shared.check(base: baseURLString)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        guard let l = try? NWListener(using: params) else { return }
        l.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                if let p = l.port { self.port = p.rawValue }
            case .failed, .cancelled:
                self.listener = nil
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            guard let self = self else { return }
            let h = ConnectionHandler(conn: conn, server: self)
            self.handlers.insert(h)
            h.onFinish = { [weak self] in self?.handlers.remove(h) }
            h.start()
        }
        l.start(queue: queue)
        listener = l
    }

    var baseURLString: String { Config.shared.normalizedBase }

    func cachedResponse(for key: String) -> Data? {
        try? Data(contentsOf: cacheFile(for: key))
    }

    func storeCache(_ data: Data, for key: String) {
        try? data.write(to: cacheFile(for: key), options: .atomic)
    }

    private func cacheFile(for key: String) -> URL {
        let name = key.utf8.map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent(name)
    }

    // MARK: - 连接

    final class ConnectionHandler: Hashable {
        static func == (lhs: ConnectionHandler, rhs: ConnectionHandler) -> Bool {
            lhs === rhs
        }
        func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(self))
        }

        private let connection: NWConnection
        private unowned let server: LocalProxyServer
        private var buffer = Data()
        private var finished = false
        private var dispatched = false
        var onFinish: (() -> Void)?

        init(conn: NWConnection, server: LocalProxyServer) {
            self.connection = conn
            self.server = server
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.read()
                case .failed, .cancelled: self?.finish()
                default: break
                }
            }
            connection.start(queue: server.queue)
        }

        private func finish() {
            guard !finished else { return }
            finished = true
            connection.cancel()
            onFinish?()
        }

        private func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, _ in
                guard let self = self, !self.finished else { return }
                if let d = data, !d.isEmpty {
                    self.buffer.append(d)
                    self.consumeRequests()
                }
                if isComplete { self.finish() }
                else if !self.dispatched { self.read() }
            }
        }

        /// 处理一个完整请求（每连接单请求，响应后关闭，避免异步响应乱序）
        private func consumeRequests() {
            guard !dispatched else { return }
            guard let sep = buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
            let headerData = buffer[buffer.startIndex..<sep.upperBound]
            guard let headerText = String(data: headerData, encoding: .utf8) else { finish(); return }
            let lines = headerText.split(separator: "\r\n", omittingEmptySubsequences: false)
            guard let requestLine = lines.first else { finish(); return }
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2 else { finish(); return }
            let method = String(parts[0])
            let target = String(parts[1])

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }

            let bodyStart = sep.upperBound
            let contentLength = Int(headers["content-length"] ?? "") ?? 0
            let needed = bodyStart + contentLength
            guard buffer.count >= needed else { return }
            let body = contentLength > 0 ? Data(buffer[bodyStart..<needed]) : Data()
            dispatched = true

            let accept = headers["accept"] ?? ""
            let barePath = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
            // Accept 头优先；缺失时按已知 SSE 端点路径兜底，避免缓存等长流误走 30s 超时的普通转发通道
            let isSSE = accept.contains("text/event-stream") || LocalProxyServer.isSSEEndpoint(barePath)
            handle(method: method, target: target, headers: headers, body: body, isSSE: isSSE)
        }

        private func handle(method: String, target: String, headers: [String: String], body: Data, isSSE: Bool) {
            let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
            if path.hasPrefix("/api/") {
                if isSSE {
                    streamSSE(target: target, headers: headers)
                } else {
                    server.handleAPI(method: method, target: target, path: path, headers: headers, body: body) { [weak self] resp in
                        self?.send(resp)
                    }
                }
            } else {
                server.serveStatic(path: path) { [weak self] resp in
                    self?.send(resp)
                }
            }
        }

        private func send(_ resp: HTTPResponse) {
            guard !finished else { return }
            var data = Data()
            data.append(Data("HTTP/1.1 \(resp.status) \(resp.reason)\r\n".utf8))
            data.append(Data("Content-Type: \(resp.contentType)\r\n".utf8))
            data.append(Data("Content-Length: \(resp.body.count)\r\n".utf8))
            data.append(Data("Cache-Control: no-store\r\n".utf8))
            data.append(Data("Connection: close\r\n\r\n".utf8))
            data.append(resp.body)
            connection.send(content: data, completion: .contentProcessed { [weak self] _ in
                self?.finish()
            })
        }

        /// SSE 真流式转发：上游字节原样透传，代理只做 chunked 封装。
        /// 早期实现用 bytes.lines 拆行再逐行拼回，会破坏 SSE 空行/注释行/多字节边界，
        /// 且每行立即 send 无背压、错误事件缺 event: 头，导致点缓存就显示"缓存连接中断"。
        private func streamSSE(target: String, headers: [String: String]) {
            let base = server.baseURLString
            guard !base.isEmpty, let url = URL(string: base + target) else {
                endStream(); return
            }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 3600
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            if let auth = headers["authorization"] { req.setValue(auth, forHTTPHeaderField: "Authorization") }

            var head = Data()
            head.append(Data("HTTP/1.1 200 OK\r\n".utf8))
            head.append(Data("Content-Type: text/event-stream; charset=utf-8\r\n".utf8))
            head.append(Data("Cache-Control: no-cache\r\n".utf8))
            head.append(Data("Transfer-Encoding: chunked\r\n".utf8))
            head.append(Data("Connection: keep-alive\r\n\r\n".utf8))
            connection.send(content: head, completion: .contentProcessed { [weak self] _ in
                self?.pumpSSE(request: req)
            })
        }

        private func pumpSSE(request: URLRequest) {
            Task { [weak self] in
                guard let self = self, !self.finished else { return }
                do {
                    let (bytes, resp) = try await URLSession.shared.bytes(for: request)
                    if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw NSError(domain: "InkReaderSSE", code: http.statusCode,
                                      userInfo: [NSLocalizedDescriptionKey: "服务器返回 \(http.statusCode)"])
                    }
                    // 原样搬字节：事件边界完全由上游 SSE 决定，代理不解析、不重组。
                    // URLSession.AsyncBytes 逐字节产出(UInt8)，攒够一块再写回，带背压。
                    var pending = Data()
                    pending.reserveCapacity(16 * 1024)
                    for try await byte in bytes {
                        if self.finished { break }
                        pending.append(byte)
                        if pending.count >= 16 * 1024 {
                            let block = pending
                            pending.removeAll(keepingCapacity: true)
                            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                                self.writeSSEChunk(block) { cont.resume() }
                            }
                        }
                    }
                    if !pending.isEmpty, !self.finished {
                        let block = pending
                        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                            self.writeSSEChunk(block) { cont.resume() }
                        }
                    }
                } catch {
                    // 前端监听的是具名 error 事件，必须带 event: 头，否则只触发 onerror 显示笼统提示
                    let msg = error.localizedDescription.replacingOccurrences(of: "\"", with: "")
                    let payload = Data("event: error\ndata: {\"message\":\"缓存连接失败：\(msg)\"}\n\n".utf8)
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        self.writeSSEChunk(payload) { cont.resume() }
                    }
                }
                self.endStream()
            }
        }

        /// 把一个数据块封装成 chunked 写回；completion 提供背压，避免连续 send 堆积/乱序。
        private func writeSSEChunk(_ payload: Data, completion: @escaping () -> Void) {
            guard !payload.isEmpty, !self.finished else { completion(); return }
            var out = Data(String(format: "%zx\r\n", payload.count).utf8)
            out.append(payload)
            out.append(Data("\r\n".utf8))
            connection.send(content: out, completion: .contentProcessed { _ in completion() })
        }

        private func endStream() {
            connection.send(content: Data("0\r\n\r\n".utf8), completion: .contentProcessed { [weak self] _ in
                self?.finish()
            })
        }
    }

    // MARK: - API 转发 + 缓存

    func handleAPI(method: String, target: String, path: String, headers: [String: String], body: Data, completion: @escaping (HTTPResponse) -> Void) {
        let base = baseURLString
        guard !base.isEmpty, let url = URL(string: base + target) else {
            completion(HTTPResponse(status: 502, reason: "Bad Gateway",
                body: Data("{\"ok\":false,\"error\":\"未配置服务器地址\"}".utf8),
                contentType: "application/json; charset=utf-8"))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        for (k, v) in headers where ["content-type", "authorization", "if-none-match"].contains(k) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if !body.isEmpty { req.httpBody = body }

        let cacheable = method == "GET" && Self.isCacheable(path: path)
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, error in
            guard let self = self else { return }
            if let data = data, let http = resp as? HTTPURLResponse, http.statusCode < 500 {
                if cacheable { self.storeCache(data, for: target) }
                let type = http.allHeaderFields["Content-Type"] as? String ?? "application/json; charset=utf-8"
                completion(HTTPResponse(status: http.statusCode, reason: Self.reason(http.statusCode), body: data, contentType: type))
                return
            }
            if cacheable, let cached = self.cachedResponse(for: target) {
                completion(HTTPResponse(status: 200, reason: "OK", body: cached, contentType: Self.contentType(for: path)))
                return
            }
            let msg = (error?.localizedDescription ?? "服务器无响应").replacingOccurrences(of: "\"", with: "")
            completion(HTTPResponse(status: 502, reason: "Bad Gateway",
                body: Data("{\"ok\":false,\"error\":\"\(msg)\"}".utf8),
                contentType: "application/json; charset=utf-8"))
        }.resume()
    }

    // MARK: - 静态资源

    func serveStatic(path: String, completion: @escaping (HTTPResponse) -> Void) {
        let name = (path == "/" || path == "/index.html") ? "index.html" : String(path.dropFirst())
        guard !name.contains(".."), !name.contains("/"), !name.contains("\\") else {
            completion(HTTPResponse(status: 403, reason: "Forbidden", body: Data(), contentType: "text/plain")); return
        }
        // 沙盒热更新资源优先；没有再回落内置 Bundle
        let sandbox = WebAssetUpdater.shared.dir.appendingPathComponent(name)
        if let data = try? Data(contentsOf: sandbox) {
            completion(HTTPResponse(status: 200, reason: "OK", body: data, contentType: Self.contentType(for: name)))
            return
        }
        guard let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "WebAssets")
                ?? Bundle.main.url(forResource: name, withExtension: nil) else {
            completion(HTTPResponse(status: 404, reason: "Not Found", body: Data("not found".utf8), contentType: "text/plain")); return
        }
        guard let data = try? Data(contentsOf: url) else {
            completion(HTTPResponse(status: 500, reason: "Server Error", body: Data(), contentType: "text/plain")); return
        }
        completion(HTTPResponse(status: 200, reason: "OK", body: data, contentType: Self.contentType(for: name)))
    }

    // MARK: - 工具

    /// 已知 SSE 端点（Accept 头缺失时的兜底识别）。与 server/src/index.js 保持一致。
    static func isSSEEndpoint(_ path: String) -> Bool {
        if path == "/api/search" || path == "/api/repair-all" || path == "/api/sources/bench" { return true }
        if path.hasSuffix("/candidates") || path.hasSuffix("/cover-candidates/stream") || path.hasSuffix("/cache/stream") { return true }
        return false
    }

    static func isCacheable(path: String) -> Bool {
        if path.hasPrefix("/api/cover/") || path.hasPrefix("/api/chapters/") { return true }
        if path == "/api/books" { return true }
        if path.hasPrefix("/api/books/") {
            let rest = String(path.dropFirst("/api/books/".count))
            return rest.split(separator: "/").first.flatMap { Int($0) } != nil
        }
        return false
    }

    static func contentType(for path: String) -> String {
        if path.hasSuffix(".js") { return "application/javascript; charset=utf-8" }
        if path.hasSuffix(".css") { return "text/css; charset=utf-8" }
        if path.hasSuffix(".html") || path == "/" { return "text/html; charset=utf-8" }
        if path.hasSuffix(".json") { return "application/json; charset=utf-8" }
        if path.hasSuffix(".png") { return "image/png" }
        if path.hasSuffix(".svg") { return "image/svg+xml" }
        return "application/octet-stream"
    }

    static func reason(_ code: Int) -> String {
        switch code {
        case 200: return "OK"; case 201: return "Created"; case 204: return "No Content"
        case 301, 302: return "Moved"; case 304: return "Not Modified"
        case 400: return "Bad Request"; case 403: return "Forbidden"; case 404: return "Not Found"
        case 500: return "Server Error"; default: return "Response"
        }
    }
}

struct HTTPResponse {
    let status: Int
    let reason: String
    let body: Data
    let contentType: String
}
