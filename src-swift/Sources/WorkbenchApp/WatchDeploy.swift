import SwiftUI
import AppKit

/// 一起看的「服务端部署包」：随 App 打包在 Resources 里，可以一键导出到下载目录。
///
/// 包里是 Dockerfile / docker-compose / systemd unit / Caddyfile / run.sh / README，
/// 不包含任何编译产物 —— 部署时在服务器上构建，避免把本机二进制带出去。
enum WatchDeploy {
    static let folderName = "一起看服务端部署包"

    /// App 包里的部署包目录。
    static func bundled() -> URL? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("watch-server-deploy"),
            Bundle.main.resourceURL?.appendingPathComponent("Resources/watch-server-deploy")
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 导出到 `~/Downloads/个人工作台/一起看服务端部署包/`，已存在则覆盖同名文件。
    @discardableResult
    static func export() throws -> URL {
        guard let src = bundled() else {
            throw NSError(domain: "WatchDeploy", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "App 包里没找到部署包，可能是开发版未打包资源。"])
        }
        let fm = FileManager.default
        let base = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        let dest = base
            .appendingPathComponent("个人工作台", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)

        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: src.path)) ?? [] {
            let from = src.appendingPathComponent(name)
            let to = dest.appendingPathComponent(name)
            if fm.fileExists(atPath: to.path) { try? fm.removeItem(at: to) }
            try fm.copyItem(at: from, to: to)
        }
        return dest
    }

    /// 部署说明正文：优先读包里的 README，读不到给一段兜底。
    static var readme: String {
        if let url = bundled()?.appendingPathComponent("README.md"),
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.isEmpty {
            return text
        }
        return """
        # 一起看 · 房间服务

        App 自带的服务已经够局域网用了：娱乐 → 一起看 → 开启服务。

        需要跨公网时，把部署包里的 Dockerfile / docker-compose.yml 放到服务器上构建：
            docker compose up -d --build

        服务只转发房间码与播放信令，不中转视频；WebSocket 路径 /api/watch/ws?room=CODE，
        健康检查 /health，默认端口 8787。反代要记得放行 Upgrade。
        """
    }

    /// 在访达里显示导出的目录。
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

// MARK: - 部署说明面板

struct WatchDeploySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var exported: URL?
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("服务端部署说明").font(Type.heading)
                    Text("局域网可以只用 App 自带的服务；跨公网才需要独立部署。")
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            ScrollView {
                Text(WatchDeploy.readme)
                    .font(.system(size: 12))
                    .lineSpacing(4)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.l)
            }
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(Palette.inset(scheme)))
            .scrollIndicators(.visible)

            HStack(spacing: Space.m) {
                Button {
                    do {
                        let url = try WatchDeploy.export()
                        exported = url
                        WatchDeploy.reveal(url)
                    } catch {
                        self.error = error.localizedDescription
                    }
                } label: {
                    Text("导出部署包到下载").font(Type.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if let exported {
                    Button("在访达中显示") { WatchDeploy.reveal(exported) }
                        .buttonStyle(.borderless)
                        .font(Type.caption)
                }
                Spacer()
                if !error.isEmpty {
                    Text(error).font(Type.caption).foregroundStyle(Palette.danger).lineLimit(2)
                }
            }
        }
        .padding(Space.xl)
        .frame(width: 620, height: 520)
    }
}
