import Foundation

/// WebAssets 热更新器
/// - 从服务器 `/ios/inventory.json` 读取资源清单，有新版本则下载到沙盒 WebAssets 目录
/// - 本地代理优先提供沙盒资源，没有则回落 App 内置 Bundle，全程失败静默、永不白屏
/// - 内置资源基线版本为 2（含章内分页翻书）；只有清单版本更高才覆盖
final class WebAssetUpdater {
    static let shared = WebAssetUpdater()

    private let fm = FileManager.default
    let dir: URL
    // 内置 WebAssets 基线：2=章内分页；4=翻页锁死纵向滚动(v86 前端)。
    // 沙盒里版本 <= 此值的旧资源一律丢弃，确保内置修复不被旧热更新覆盖。
    private let bundledVersion = 4
    private var checking = false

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

    /// 刷新按钮调用：丢弃沙盒资源，回落到内置最新版。
    func resetSandbox() { clearSandboxFiles() }

    private func clearSandboxFiles() {
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for item in items { try? fm.removeItem(at: item) }
    }

    /// 当前生效版本：沙盒版本与内置版本取高者（内置是基线，沙盒不得低于它）
    private var localVersion: Int {
        guard let s = try? String(contentsOf: versionURL, encoding: .utf8),
              let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return bundledVersion }
        return max(v, bundledVersion)
    }

    func check(base: String) {
        guard !checking, !base.isEmpty else { return }
        guard let inv = URL(string: base + remotePath + "inventory.json") else { return }
        checking = true
        URLSession.shared.dataTask(with: inv) { [weak self] data, resp, _ in
            guard let self = self else { return }
            defer { self.checking = false }
            guard let data = data,
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let ver = obj["version"] as? Int, ver > self.localVersion,
                  let files = obj["files"] as? [String], !files.isEmpty else { return }
            self.download(files: files, version: ver, base: base)
        }.resume()
    }

    private func download(files: [String], version: Int, base: String) {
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
            guard let self = self else { return }
            defer { try? self.fm.removeItem(at: tmp) }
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
            // 资源已替换，下次冷启动自动用新资源（沙盒优先）。不主动 reload，避免打断当前阅读。
        }
    }
}
