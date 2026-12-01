import Foundation

// MARK: - 命令执行
//
// 选型说明（踩过的坑都在这里）：
//   1. **不用 Pipe + readabilityHandler**：管道缓冲区 64KB，读得比写得慢就会死锁；
//      输出重定向到临时文件，进程退出后一次性读，简单且不会卡。
//   2. **必须能超时**：模型让你跑 `npm install` 时，前台会一直等；超时就 terminate，
//      结果里明确写「已超时」，模型才知道要换策略而不是无限重试。
//   3. **环境变量要清**：`PAGER=cat`、`NO_COLOR=1`、`TERM=dumb` 三个能去掉绝大部分
//      分页器与 ANSI 转义，否则回灌给模型的是一堆 \u{1b}[32m。
//   4. **zsh -lc**：走登录 shell 才能拿到用户 PATH（nvm / homebrew），否则 `node` 找不到。

struct ShellResult {
    var code: Int32
    var output: String
    var seconds: Double
    var timedOut: Bool = false
}

enum AgentShell {
    static let baseEnv: [String: String] = [
        "PATH": "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": NSHomeDirectory(),
        "LANG": "en_US.UTF-8",
        "LC_ALL": "en_US.UTF-8",
        "PAGER": "cat",
        "GIT_PAGER": "cat",
        "GIT_TERMINAL_PROMPT": "0",
        "NO_COLOR": "1",
        "TERM": "dumb",
        "CI": "1"
    ]

    private static let outputCap = 4_000_000

    static func run(_ executable: String,
                    _ args: [String],
                    cwd: URL,
                    timeout: Double,
                    env: [String: String]) async throws -> ShellResult {
        let started = Date()
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wb-agent-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: tmp.path) else {
            throw AgentError.badArguments("无法创建临时输出文件")
        }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: tmp)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = cwd
        var merged = ProcessInfo.processInfo.environment
        for (k, v) in baseEnv { merged[k] = v }
        for (k, v) in env { merged[k] = v }
        process.environment = merged
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice

        let box = ResumeBox()
        let result: ShellResult = try await withCheckedThrowingContinuation { cont in
            process.terminationHandler = { proc in
                guard box.claim() else { return }
                var out = ""
                if let data = try? Data(contentsOf: tmp) {
                    let slice = data.count > outputCap ? data.suffix(outputCap) : data
                    out = String(decoding: slice, as: UTF8.self)
                }
                cont.resume(returning: ShellResult(code: proc.terminationStatus,
                                                   output: out,
                                                   seconds: Date().timeIntervalSince(started),
                                                   timedOut: box.timedOut))
            }
            do {
                try process.run()
            } catch {
                if box.claim() { cont.resume(throwing: error) }
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    box.markTimedOut()
                    process.terminate()
                    // SIGTERM 不一定立即生效，给 2 秒后补 SIGKILL
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                }
            }
        }
        if result.timedOut {
            return ShellResult(code: -1,
                               output: result.output + "\n（命令超过 \(Int(timeout)) 秒被终止）",
                               seconds: result.seconds,
                               timedOut: true)
        }
        return result
    }

    /// 保证 continuation 只 resume 一次（terminationHandler 与超时可能同时到）。
    private final class ResumeBox {
        private let lock = NSLock()
        private var claimed = false
        private var _timedOut = false

        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
        func markTimedOut() {
            lock.lock(); _timedOut = true; lock.unlock()
        }
        var timedOut: Bool {
            lock.lock(); defer { lock.unlock() }
            return _timedOut
        }
    }
}
