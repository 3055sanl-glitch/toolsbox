import SwiftUI
import AppKit

// MARK: - 平台品牌图标

/// 各订阅平台的「真实品牌图标」，替换掉此前的通用 SF Symbol 占位。
///
/// 字形来源：B 站 / 小红书 / 抖音取自开源项目 simple-icons（CC0 协议）的官方 path 数据，
/// 酷安 simple-icons 未收录，按官方 logo 用贝塞尔手绘「K」字形。
/// 渲染：path 数据内嵌成 SVG 字符串，交给 NSImage 的原生 SVG 支持（macOS 11+）矢量渲染。
/// SVG 渲染失败时回退到旧的通用图标，不会出现空图。
struct PlatformBrandIcon: View {
    let platform: FeedPlatform
    var size: CGFloat

    var body: some View {
        Group {
            if platform == .coolapk {
                coolapkImage
            } else if let svg = Self.svg(platform), let nsImage = Self.svgImage(svg) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
            } else {
                platform.icon.body(size: size)
            }
        }
    }

    /// 酷安：官网 apple-touch-icon 位图（绿底白 logo），按显示尺寸圆角裁切，与其他三家圆角底一致。
    @ViewBuilder
    private var coolapkImage: some View {
        if let img = Self.officialCoolapk {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            platform.icon.body(size: size)
        }
    }

    /// SVG → NSImage（结果按 SVG 串缓存，列表里几百个图标只解析一次）。
    ///
    /// **分辨率关键点**：NSImage 的 SVG 表示按「当前 size」栅格化并缓存位图；
    /// 之前固定 24pt，列表里被放到 2x/3x 屏就显得糊。改成 128pt 栅格 +
    /// SwiftUI 高质量缩小（.interpolation(.high)），9~38pt 任何显示尺寸都锐利。
    private static func svgImage(_ svg: String) -> NSImage? {
        Self.cache[svg] ?? {
            guard let data = svg.data(using: .utf8), let img = NSImage(data: data) else { return nil }
            img.size = NSSize(width: 128, height: 128)
            Self.cache[svg] = img
            return img
        }()
    }

    /// 酷安官方 logo（static.coolapk.com apple-touch-icon.png，152×152，base64 内嵌随包离线）。
    /// 解码后同样放大到 128pt 显示尺寸，供缩小渲染。
    private static let officialCoolapk: NSImage? = {
        guard let data = Data(base64Encoded: coolapkPngBase64),
              let img = NSImage(data: data) else { return nil }
        img.size = NSSize(width: 128, height: 128)
        return img
    }()

    private static var cache: [String: NSImage] = [:]

    // MARK: 各平台的 SVG（圆角底 + 白色字形）

    private static func svg(_ platform: FeedPlatform) -> String? {
        switch platform {
        case .bilibili: return rounded("#FB7299", glyph: biliGlyph)
        case .xiaohongshu: return rounded("#FF2442", glyph: xhsGlyph)
        case .douyin: return rounded("#161823", glyph: douyinGlyph)
        // 酷安走 officialCoolapk 位图；外部源用通用图标。
        case .coolapk, .external: return nil
        }
    }

    private static func rounded(_ bg: String, glyph: String) -> String {
        """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
          <rect x="0" y="0" width="24" height="24" rx="5.2" fill="\(bg)"/>
          <path fill="#FFFFFF" d="\(glyph)"/>
        </svg>
        """
    }

    // MARK: 字形 path 数据（simple-icons，CC0）

    private static let biliGlyph = "M17.813 4.653h.854c1.51.054 2.769.578 3.773 1.574 1.004.995 1.524 2.249 1.56 3.76v7.36c-.036 1.51-.556 2.769-1.56 3.773s-2.262 1.524-3.773 1.56H5.333c-1.51-.036-2.769-.556-3.773-1.56S.036 18.858 0 17.347v-7.36c.036-1.511.556-2.765 1.56-3.76 1.004-.996 2.262-1.52 3.773-1.574h.774l-1.174-1.12a1.234 1.234 0 0 1-.373-.906c0-.356.124-.658.373-.907l.027-.027c.267-.249.573-.373.92-.373.347 0 .653.124.92.373L9.653 4.44c.071.071.134.142.187.213h4.267a.836.836 0 0 1 .16-.213l2.853-2.747c.267-.249.573-.373.92-.373.347 0 .662.151.929.4.267.249.391.551.391.907 0 .355-.124.657-.373.906zM5.333 7.24c-.746.018-1.373.276-1.88.773-.506.498-.769 1.13-.786 1.894v7.52c.017.764.28 1.395.786 1.893.507.498 1.134.756 1.88.773h13.334c.746-.017 1.373-.275 1.88-.773.506-.498.769-1.129.786-1.893v-7.52c-.017-.765-.28-1.396-.786-1.894-.507-.497-1.134-.755-1.88-.773zM8 11.107c.373 0 .684.124.933.373.25.249.383.569.4.96v1.173c-.017.391-.15.711-.4.96-.249.25-.56.374-.933.374s-.684-.125-.933-.374c-.25-.249-.383-.569-.4-.96V12.44c0-.373.129-.689.386-.947.258-.257.574-.386.947-.386zm8 0c.373 0 .684.124.933.373.25.249.383.569.4.96v1.173c-.017.391-.15.711-.4.96-.249.25-.56.374-.933.374s-.684-.125-.933-.374c-.25-.249-.383-.569-.4-.96V12.44c.017-.391.15-.711.4-.96.249-.249.56-.373.933-.373Z"

    private static let xhsGlyph = "M22.405 9.879c.002.016.01.02.07.019h.725a.797.797 0 0 0 .78-.972.794.794 0 0 0-.884-.618.795.795 0 0 0-.692.794c0 .101-.002.666.001.777zm-11.509 4.808c-.203.001-1.353.004-1.685.003a2.528 2.528 0 0 1-.766-.126.025.025 0 0 0-.03.014L7.7 16.127a.025.025 0 0 0 .01.032c.111.06.336.124.495.124.66.01 1.32.002 1.981 0 .01 0 .02-.006.023-.015l.712-1.545a.025.025 0 0 0-.024-.036zM.477 9.91c-.071 0-.076.002-.076.01a.834.834 0 0 0-.01.08c-.027.397-.038.495-.234 3.06-.012.24-.034.389-.135.607-.026.057-.033.042.003.112.046.092.681 1.523.787 1.74.008.015.011.02.017.02.008 0 .033-.026.047-.044.147-.187.268-.391.371-.606.306-.635.44-1.325.486-1.706.014-.11.021-.22.03-.33l.204-2.616.022-.293c.003-.029 0-.033-.03-.034zm7.203 3.757a1.427 1.427 0 0 1-.135-.607c-.004-.084-.031-.39-.235-3.06a.443.443 0 0 0-.01-.082c-.004-.011-.052-.008-.076-.008h-1.48c-.03.001-.034.005-.03.034l.021.293c.076.982.153 1.964.233 2.946.05.4.186 1.085.487 1.706.103.215.223.419.37.606.015.018.037.051.048.049.02-.003.742-1.642.804-1.765.036-.07.03-.055.003-.112zm3.861-.913h-.872a.126.126 0 0 1-.116-.178l1.178-2.625a.025.025 0 0 0-.023-.035l-1.318-.003a.148.148 0 0 1-.135-.21l.876-1.954a.025.025 0 0 0-.023-.035h-1.56c-.01 0-.02.006-.024.015l-.926 2.068c-.085.169-.314.634-.399.938a.534.534 0 0 0-.02.191.46.46 0 0 0 .23.378.981.981 0 0 0 .46.119h.59c.041 0-.688 1.482-.834 1.972a.53.53 0 0 0-.023.172.465.465 0 0 0 .23.398c.15.092.342.12.475.12l1.66-.001c.01 0 .02-.006.023-.015l.575-1.28a.025.025 0 0 0-.024-.035zm-6.93-4.937H3.1a.032.032 0 0 0-.034.033c0 1.048-.01 2.795-.01 6.829 0 .288-.269.262-.28.262h-.74c-.04.001-.044.004-.04.047.001.037.465 1.064.555 1.263.01.02.03.033.051.033.157.003.767.009.938-.014.153-.02.3-.06.438-.132.3-.156.49-.419.595-.765.052-.172.075-.353.075-.533.002-2.33 0-4.66-.007-6.991a.032.032 0 0 0-.032-.032zm11.784 6.896c0-.014-.01-.021-.024-.022h-1.465c-.048-.001-.049-.002-.05-.049v-4.66c0-.072-.005-.07.07-.07h.863c.08 0 .075.004.075-.074V8.393c0-.082.006-.076-.08-.076h-3.5c-.064 0-.075-.006-.075.073v1.445c0 .083-.006.077.08.077h.854c.075 0 .07-.004.07.07v4.624c0 .095.008.084-.085.084-.37 0-1.11-.002-1.304 0-.048.001-.06.03-.06.03l-.697 1.519s-.014.025-.008.036c.006.01.013.008.058.008 1.748.003 3.495.002 5.243.002.03-.001.034-.006.035-.033v-1.539zm4.177-3.43c0 .013-.007.023-.02.024-.346.006-.692.004-1.037.004-.014-.002-.022-.01-.022-.024-.005-.434-.007-.869-.01-1.303 0-.072-.006-.071.07-.07l.733-.003c.041 0 .081.002.12.015.093.025.16.107.165.204.006.431.002 1.153.001 1.153zm2.67.244a1.953 1.953 0 0 0-.883-.222h-.18c-.04-.001-.04-.003-.042-.04V10.21c0-.132-.007-.263-.025-.394a1.823 1.823 0 0 0-.153-.53 1.533 1.533 0 0 0-.677-.71 2.167 2.167 0 0 0-1-.258c-.153-.003-.567 0-.72 0-.07 0-.068.004-.068-.065V7.76c0-.031-.01-.041-.046-.039H17.93s-.016 0-.023.007c-.006.006-.008.012-.008.023v.546c-.008.036-.057.015-.082.022h-.95c-.022.002-.028.008-.03.032v1.481c0 .09-.004.082.082.082h.913c.082 0 .072.128.072.128V11.19s.003.117-.06.117h-1.482c-.068 0-.06.082-.06.082v1.445s-.01.068.064.068h1.457c.082 0 .076-.006.076.079v3.225c0 .088-.007.081.082.081h1.43c.09 0 .082.007.082-.08v-3.27c0-.029.006-.035.033-.035l2.323-.003c.098 0 .191.02.28.061a.46.46 0 0 1 .274.407c.008.395.003.79.003 1.185 0 .259-.107.367-.33.367h-1.218c-.023.002-.029.008-.028.033.184.437.374.871.57 1.303a.045.045 0 0 0 .04.026c.17.005.34.002.51.003.15-.002.517.004.666-.01a2.03 2.03 0 0 0 .408-.075c.59-.18.975-.698.976-1.313v-1.981c0-.128-.01-.254-.034-.38 0 .078-.029-.641-.724-.998z"

    private static let douyinGlyph = "M12.525.02c1.31-.02 2.61-.01 3.91-.02.08 1.53.63 3.09 1.75 4.17 1.12 1.11 2.7 1.62 4.24 1.79v4.03c-1.44-.05-2.89-.35-4.2-.97-.57-.26-1.1-.59-1.62-.93-.01 2.92.01 5.84-.02 8.75-.08 1.4-.54 2.79-1.35 3.94-1.31 1.92-3.58 3.17-5.91 3.21-1.43.08-2.86-.31-4.08-1.03-2.02-1.19-3.44-3.37-3.65-5.71-.02-.5-.03-1-.01-1.49.18-1.9 1.12-3.72 2.58-4.96 1.66-1.44 3.98-2.13 6.15-1.72.02 1.48-.04 2.96-.04 4.44-.99-.32-2.15-.23-3.02.37-.63.41-1.11 1.04-1.36 1.75-.21.51-.15 1.07-.14 1.61.24 1.64 1.82 3.02 3.5 2.87 1.12-.01 2.19-.66 2.77-1.61.19-.33.4-.67.41-1.06.1-1.79.06-3.57.07-5.36.01-4.03-.01-8.05.02-12.07z"

    /// 酷安官方 logo PNG（static.coolapk.com apple-touch-icon，152×152，
    /// 绿色方底 + 白色丝带「圆环连 V」字形；base64 内嵌随包离线）。
    private static let coolapkPngBase64 = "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"

}

extension FeedPlatform {
    /// 真实品牌图标（圆角底 + 官方字形）。
    func brandIcon(_ size: CGFloat) -> some View {
        PlatformBrandIcon(platform: self, size: size)
    }
}
