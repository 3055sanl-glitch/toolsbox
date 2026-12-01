import SwiftUI
import AppKit

// MARK: - 头像素材库

/// 设备头像素材来自 OpenMoji（CC BY-SA 4.0），SVG 矢量，随包分发离线可用。
/// 每台设备按 device_id 做稳定哈希，固定映射到同一枚头像，跨会话、跨设备一致。
enum AvatarLibrary {
    /// 参与设备分配的码位（与 assets/avatars/<CODE>.svg 文件名对应）。
    static let deviceCodes: [String] = [
        "1F431", "1F436", "1F43C", "1F98A", "1F43B", "1F42F",
        "1F981", "1F438", "1F427", "1F989", "1F984", "1F916",
        "1F47D", "1F47E", "1F435", "1F430", "1F437", "1F42E",
        "1F419", "1F995", "1F996", "1F9A5", "1F42C", "1F41D"
    ]

    /// 群聊头像。
    static let groupCode = "1F465"

    // MARK: 稳定哈希

    /// FNV-1a：不受 Swift Hasher 每次启动随机种子的影响，保证设备头像永久稳定。
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return h
    }

    static func code(for deviceId: String) -> String {
        guard !deviceId.isEmpty else { return deviceCodes[0] }
        return deviceCodes[Int(hash(deviceId) % UInt64(deviceCodes.count))]
    }

    /// 头像底色色相（0...1），由设备身份决定，用于渐变托底。
    static func hue(for deviceId: String) -> Double {
        Double(hash(deviceId) % 360) / 360.0
    }

    // MARK: 素材定位

    /// 兼容三种运行形态：.app bundle / swift run 开发态 / 指定环境变量。
    static let assetsDir: URL? = {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let env = ProcessInfo.processInfo.environment["WORKBENCH_ASSETS"], !env.isEmpty {
            candidates.append(URL(fileURLWithPath: env))
        }
        if let r = Bundle.main.resourceURL {
            candidates.append(r.appendingPathComponent("avatars"))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/avatars"))

        // 从可执行文件向上回溯，适配 .build/debug/WorkbenchApp 这类开发路径。
        if let exe = Bundle.main.executableURL {
            var d = exe.deletingLastPathComponent()
            for _ in 0..<7 {
                candidates.append(d.appendingPathComponent("avatars"))
                candidates.append(d.appendingPathComponent("assets/avatars"))
                d = d.deletingLastPathComponent()
            }
        }
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("1F431.svg").path) }
    }()

    private static var rawCache: [String: NSImage] = [:]
    private static var rasterCache: [String: NSImage] = [:]

    /// 原始矢量图（NSImage 会以 _NSSVGImageRep 承载，按需光栅化）。
    static func vector(_ code: String) -> NSImage? {
        if let hit = rawCache[code] { return hit }
        guard let dir = assetsDir else { return nil }
        let url = dir.appendingPathComponent("\(code).svg")
        guard let img = NSImage(contentsOf: url) else { return nil }
        rawCache[code] = img
        return img
    }

    /// 按目标点数与缩放比光栅化，保证 Retina 清晰。
    static func raster(_ code: String, points: CGFloat) -> NSImage? {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let px = max(16, Int((points * scale).rounded()))
        let key = "\(code)@\(px)"
        if let hit = rasterCache[key] { return hit }
        guard let src = vector(code) else { return nil }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: points, height: points)

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            src.draw(in: NSRect(x: 0, y: 0, width: points, height: points),
                     from: .zero, operation: .sourceOver, fraction: 1.0,
                     respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: NSSize(width: points, height: points))
        out.addRepresentation(rep)
        rasterCache[key] = out
        return out
    }
}

// MARK: - 头像视图

/// 设备头像：渐变托底 + 表情素材 + 在线状态点。
struct DeviceAvatar: View {
    @Environment(\.colorScheme) private var scheme

    let deviceId: String
    var name: String = ""
    var size: CGFloat = 40
    var online: Bool = false
    var showsStatus: Bool = true
    var isGroup: Bool = false

    private var code: String {
        isGroup ? AvatarLibrary.groupCode : AvatarLibrary.code(for: deviceId)
    }

    private var hue: Double {
        isGroup ? 0.55 : AvatarLibrary.hue(for: deviceId)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                Circle()
                    .fill(tintGradient)
                if isGroup {
                    // 群聊用矢量标记，比灰调剪影表情更清晰。
                    Icon.group.body(size: size * 0.52)
                        .foregroundStyle(.white)
                } else if let img = AvatarLibrary.raster(code, points: size * 0.72) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size * 0.66, height: size * 0.66)
                        .offset(y: -size * 0.02)
                } else {
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))

            if showsStatus && online {
                Circle()
                    .fill(Palette.online)
                    .frame(width: size * 0.28, height: size * 0.28)
                    .overlay(
                        Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: max(1.5, size * 0.05))
                    )
                    .offset(x: size * 0.02, y: size * 0.02)
            }
        }
        .frame(width: size, height: size)
    }

    private var tintGradient: LinearGradient {
        let s: Double = scheme == .dark ? 0.50 : 0.62
        let b: Double = scheme == .dark ? 0.72 : 1.0
        return LinearGradient(
            colors: [
                Color(hue: hue, saturation: s * 0.55, brightness: b),
                Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: s, brightness: b * 0.94)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// 无素材时的兜底：单字头像。
struct InitialAvatar: View {
    let name: String
    var size: CGFloat = 40
    var tint: Color = .accentColor

    var body: some View {
        ZStack {
            Circle().fill(tint.gradient)
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}
