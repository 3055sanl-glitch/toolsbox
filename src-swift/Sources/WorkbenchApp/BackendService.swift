import Foundation
import Darwin

/// 管理内嵌的 Rust server 子进程：App 启动时自动拉起，退出时自动终止。
/// stdout 读取 WORKBENCH_SERVER_READY 行拿 device_id/name/port/version。
final class BackendService {
    private var process: Process?
    private let readyPipe = Pipe()
    private var readySeen = false
    private var onReady: ((DeviceInfo) -> Void)?

    /// 在 Bundle 里找 server 二进制；开发期也支持同目录 fallback。
    private func serverURL() -> URL? {
        let fm = FileManager.default
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/workbench-server"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/workbench-server"),
            Bundle.main.resourceURL?.appendingPathComponent("workbench-server"),
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("workbench-server")
        ].compactMap { $0 }
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    /// 拉起后端；通过 completion 回传本机身份。若端口已有实例，直接复用。
    func start(completion: @escaping (DeviceInfo) -> Void) {
        self.onReady = completion

        // 已有实例（例如上一次没关干净）：直接探测复用。
        if probeExisting() { return }

        guard let bin = serverURL() else {
            // 找不到二进制时，仍给一个默认身份，让 UI 显示"后端未连接"而不是卡死。
            DispatchQueue.main.async {
                completion(DeviceInfo())
            }
            return
        }

        let p = Process()
        p.executableURL = bin
        p.standardOutput = readyPipe
        p.standardError = readyPipe
        p.terminationHandler = { [weak self] proc in
            NSLog("workbench-server exited: \(proc.terminationStatus)")
            self?.process = nil
        }
        do {
            try p.run()
            self.process = p
        } catch {
            NSLog("Failed to start server: \(error)")
            DispatchQueue.main.async { completion(DeviceInfo()) }
            return
        }

        // 异步读 READY 行，避免阻塞主线程。
        readyPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self = self, !self.readySeen else { return }
            let data = handle.availableData
            guard !data.isEmpty,
                  let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") where line.contains("WORKBENCH_SERVER_READY") {
                if let info = Self.parseReady(String(line)) {
                    self.readySeen = true
                    handle.readabilityHandler = nil
                    DispatchQueue.main.async { self.onReady?(info) }
                }
            }
        }

        // 兜底：4 秒还没读到 READY（比如日志格式变了），也放行 UI。
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self = self, !self.readySeen else { return }
            self.readySeen = true
            self.readyPipe.fileHandleForReading.readabilityHandler = nil
            completion(DeviceInfo(port: 8787))
        }
    }

    /// 再拉一次服务（「一起看 → 开启服务」用）。
    ///
    /// 与 `start` 的区别：允许在首次启动失败/退出之后重来，会重置 READY 标志；
    /// 已经有一个实例在跑时直接复用，不重复起进程。
    func ensure(completion: @escaping (Bool) -> Void) {
        if let p = process, p.isRunning, readySeen {
            completion(true)
            return
        }
        readySeen = false
        start { info in completion(info.port > 0) }
    }

    /// 探测 8787 是否已有本 App 的实例在跑。
    private func probeExisting() -> Bool {
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        let url = URL(string: "http://127.0.0.1:8787/health")!
        URLSession.shared.dataTask(with: url) { _, resp, _ in
            ok = (resp as? HTTPURLResponse)?.statusCode == 200
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 0.8)
        if ok {
            // 通过 WS hello 拿 device_id；这里先用占位，Store 会用 /api/peers 覆盖。
            DispatchQueue.main.async {
                self.onReady?(DeviceInfo(port: 8787))
            }
        }
        return ok
    }

    private static func parseReady(_ line: String) -> DeviceInfo? {
        guard let start = line.range(of: "{"), let end = line.range(of: "}", options: .backwards),
              let data = String(line[start.lowerBound..<end.upperBound]).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return DeviceInfo(
            deviceId: obj["device_id"] as? String ?? "",
            name: obj["name"] as? String ?? "",
            port: obj["port"] as? Int ?? 8787,
            version: obj["version"] as? String ?? ""
        )
    }

    func stop() {
        guard let p = process, p.isRunning else { return }
        p.terminate()
        // 给 1.5s 优雅退出，否则强杀。
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }

    deinit { stop() }
}
