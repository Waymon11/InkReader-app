import Foundation

/// WebAssets 热更新器
/// - 从服务器 `/ios/inventory.json` 读取资源清单，有新版本则下载到沙盒 WebAssets 目录
/// - 本地代理优先提供沙盒资源，没有则回落 App 内置 Bundle，全程失败静默、永不白屏
/// - 内置资源基线版本为 4；内置内容已同步到 PWA v89，只有清单版本更高才覆盖沙盒
final class WebAssetUpdater {
    static let shared = WebAssetUpdater()

    private let fm = FileManager.default
    let dir: URL
    // 内置 WebAssets 版本令牌保持 4（沙盒 <=4 视为过期一律丢弃）；
    // 内置文件内容已同步到 PWA v89，刷新回落内置时也带「工具栏默认收起」修复。
    private let bundledVersion = 4
    private var checking = false
    // 刷新按钮需要等热更新落地后再重载；多个请求排队，避免检查中直接回落旧内置资源。
    private var completions: [() -> Void] = []
    private let completionLock = NSLock()

    private var versionURL: URL { dir.appendingPathComponent(".version") }

    /// 清单与资源在服务器上的目录（相对服务器根）。独立目录，不覆盖现网 web 文件。
    private let remotePath = "/ios/"

    private init() {
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        dir = support.appendingPathComponent("WebAssets", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        pruneStaleSandbox()
    }

    /// 清掉沙盒里版本不高于内置的过期资源（如旧版 CSS），让内置修复版生效。
    /// 沙盒加载优先于 Bundle，若不清，旧热更新会一直盖住新打包的修复。
    private func pruneStaleSandbox() {
        let v = (try? String(contentsOf: versionURL, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let v = v, v > bundledVersion { return } // 沙盒确实更新，保留
        clearSandboxFiles()
    }

    /// 刷新按钮调用：清掉沙盒后立即重拉热更新，等资源落地后再让调用方重载页面。
    /// 检查/下载失败也会回调，此时本地代理会回落到内置资源（已同步到 v89），不会白屏。
    func refresh(base: String, completion: @escaping () -> Void) {
        resetSandbox()
        check(base: base, completion: completion)
    }

    private func resetSandbox() { clearSandboxFiles() }

    private func clearSandboxFiles() {
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for item in items { try? fm.removeItem(at: item) }
    }

    private func beginCheck() -> Bool {
        completionLock.lock()
        defer { completionLock.unlock() }
        if checking { return false }
        checking = true
        return true
    }

    private func finishCheck() {
        completionLock.lock()
        checking = false
        let pending = completions
        completions.removeAll()
        completionLock.unlock()
        guard !pending.isEmpty else { return }
        DispatchQueue.main.async { pending.forEach { $0() } }
    }

    /// 当前生效版本：沙盒版本与内置版本取高者（内置是基线，沙盒不得低于它）
    private var localVersion: Int {
        guard let s = try? String(contentsOf: versionURL, encoding: .utf8),
              let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return bundledVersion }
        return max(v, bundledVersion)
    }

    func check(base: String, completion: (() -> Void)? = nil) {
        if let completion {
            completionLock.lock()
            completions.append(completion)
            completionLock.unlock()
        }
        guard !base.isEmpty, let inv = URL(string: base + remotePath + "inventory.json") else {
            finishCheck()
            return
        }
        guard beginCheck() else { return } // 已有检查在跑，回调排队等它结束
        URLSession.shared.dataTask(with: inv) { [weak self] data, resp, _ in
            guard let self = self else { return }
            var job: (files: [String], ver: Int)?
            if let data = data,
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let ver = obj["version"] as? Int, ver > self.localVersion,
               let files = obj["files"] as? [String], !files.isEmpty {
                job = (files, ver)
            }
            if let job {
                self.download(files: job.files, version: job.ver, base: base) {
                    self.finishCheck()
                }
            } else {
                self.finishCheck()
            }
        }.resume()
    }

    private func download(files: [String], version: Int, base: String, onDone: @escaping () -> Void) {
        let tmp = dir.appendingPathComponent(".incoming-" + UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let group = DispatchGroup()
        let lock = NSLock()
        var allOK = true

        for name in files {
            // 只接受纯文件名，挡住路径穿越
            guard !name.contains(".."), !name.contains("/"), !name.contains("\\") else {
                lock.lock(); allOK = false; lock.unlock(); continue
            }
            guard let url = URL(string: base + remotePath + name) else {
                lock.lock(); allOK = false; lock.unlock(); continue
            }
            group.enter()
            URLSession.shared.dataTask(with: url) { data, resp, _ in
                defer { group.leave() }
                guard let data = data,
                      let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    lock.lock(); allOK = false; lock.unlock(); return
                }
                try? data.write(to: tmp.appendingPathComponent(name), options: .atomic)
            }.resume()
        }

        group.notify(queue: .global(qos: .utility)) { [weak self] in
            guard let self = self else { onDone(); return }
            defer {
                try? self.fm.removeItem(at: tmp)
                onDone()
            }
            guard allOK else { return }

            // 先确认每个文件都下到了，避免半套资源覆盖导致页面坏掉
            for name in files where !self.fm.fileExists(atPath: tmp.appendingPathComponent(name).path) {
                return
            }

            let old = self.dir.appendingPathComponent(".old-" + UUID().uuidString, isDirectory: true)
            let items = (try? self.fm.contentsOfDirectory(at: self.dir, includingPropertiesForKeys: nil)) ?? []
            for item in items where !item.lastPathComponent.hasPrefix(".") {
                try? self.fm.moveItem(at: item, to: old.appendingPathComponent(item.lastPathComponent))
            }
            for name in files {
                let src = tmp.appendingPathComponent(name)
                if self.fm.fileExists(atPath: src.path) {
                    try? self.fm.moveItem(at: src, to: self.dir.appendingPathComponent(name))
                }
            }
            try? String(version).write(to: self.versionURL, atomically: true, encoding: .utf8)
            try? self.fm.removeItem(at: old)
            // 资源已替换。刷新按钮等回调后重载；正常启动不主动 reload，避免打断当前阅读。
        }
    }
}
