import SwiftUI
import AppKit
import AVFoundation
import CryptoKit
import WebKit

// MARK: - 主体类型

/// 阅读器拿到的「这一条到底是什么」。抓不到直链时退化成外链，而不是空白页。
enum FeedMediaPlan {
    case video(VideoSource)
    /// B 站：先解析画质列表，播放器里可以切。
    case bilibili(BiliSource)
    /// 图集：静态图 + 与之一一对应的实况短视频（空串 = 这一张没有实况）。
    case images([URL], live: [URL?])
    case text(String)
    /// 酷安帖子：正文 + 图文流的完整阅读态。
    case article(FeedItem)
    /// 应用内网页（带登录态）：小红书登录后正文、整组图片都在这里读。
    case web(URL, platform: FeedPlatform, note: String)
    case external(URL, reason: String)
}

/// 解析 + 加载状态。解析可能要联网（B 站要换一次播放地址），所以单独一个模型。
@MainActor
final class FeedReaderModel: ObservableObject {
    @Published private(set) var plan: FeedMediaPlan?
    @Published private(set) var loading = true
    @Published private(set) var note = ""

    /// 实况片段与图集一一对齐：数量不足补 nil，空串当没有。
    static func alignedLive(_ item: FeedItem) -> [URL?] {
        guard !item.gallery.isEmpty else { return [] }
        return (0..<item.gallery.count).map { i in
            guard i < item.live.count else { return nil }
            let text = item.live[i].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return FeedURL.url(text)
        }
    }

    func resolve(_ item: FeedItem) async {
        // 换作品时先把上一条的解析结果清掉：否则复用到旧 plan 就会播上一条。
        plan = nil
        note = ""
        loading = true
        defer { loading = false }

        // 1) B 站：走画质解析（比抓列表时的单一直链更全）
        if item.platform == .bilibili, let bvid = BilibiliPlay.bvid(in: item.link) {
            note = "正在获取播放地址…"
            if let src = try? await BilibiliPlay.resolve(bvid: bvid) {
                plan = .bilibili(src)
                note = ""
                return
            }
            note = "这条视频取不到播放地址，已切到原站。"
        }

        // 2) 酷安帖子：图文流完整阅读态（编辑精选没有视频，不再回原站）
        if item.platform == .coolapk {
            plan = .article(item)
            return
        }

        // 3) 小红书：**必须先于图集判断**。列表抓取会给每篇笔记一张封面（gallery=[cover]），
        //    旧顺序里图集分支先命中，视频帖永远停在封面图上 ——「打开是图片」就是这么来的。
        //    现在一律先读笔记详情：能同时拿到视频直链与整组图，拿到哪个用哪个。
        if item.platform == .xiaohongshu, let url = URL(string: item.link), url.isWebLink {
            // 只有真正指向「某篇笔记」的链接才值得开详情页；
            // 列表没解析出 note_id 时 link 会退回主页，去读主页只会白等十几秒。
            let isNoteLink = item.link.contains("/explore/") || item.link.contains("/discovery/item")
            note = isNoteLink ? "正在读取笔记内容…" : ""
            let detail = isNoteLink ? await XhsWeb.shared.noteDetail(url: item.link) : nil
            if let v = detail?.videoURL, let vu = URL(string: v) {
                plan = .video(VideoSource(video: vu, audio: [],
                                          referer: "https://www.xiaohongshu.com",
                                          label: "笔记视频"))
                note = ""
                return
            }
            let imgs = (detail?.images ?? []).compactMap { FeedURL.url($0) }
            if !imgs.isEmpty {
                let rawLive = detail?.live ?? []
                let live: [URL?] = imgs.indices.map { i in
                    guard i < rawLive.count, let s = rawLive[i] else { return nil }
                    return FeedURL.url(s)
                }
                plan = .images(imgs, live: live)
                note = ""
                return
            }
            // 详情拿不到（匿名被验证码拦 / 网络慢）：至少把抓列表时的封面当单图看。
            if !item.gallery.isEmpty {
                plan = .images(item.gallery.compactMap { FeedURL.url($0) }, live: [])
                note = "笔记详情暂读不到，先看封面图。"
                return
            }
            // 都不行且已登录：退回带登录态的网页兜底。
            if LoginStore.shared.isLoggedIn(.xiaohongshu) {
                plan = .web(url, platform: .xiaohongshu, note: "已用保存的登录态打开笔记")
                return
            }
            note = "小红书笔记需要登录才能读全文。"
        }

        // 4) 图集 / 实况：多图必然是图集；单图才可能是视频的封面兜底。
        //    老缓存里图集也带着 mediaURL，而那个地址其实是抖音的背景音乐 mp3，
        //    先走直链就会把一首歌当视频播：黑屏、只有声音 —— 实况「打不开」就是这么来的。
        let looksLikeAlbum = item.media == .images || item.gallery.count > 1
        if looksLikeAlbum, !item.gallery.isEmpty {
            let imgs = item.gallery.compactMap { FeedURL.url($0) }
            if !imgs.isEmpty {
                plan = .images(imgs, live: Self.alignedLive(item))
                note = ""
                return
            }
        }

        // 5) 抓作品时已经带回来了直链
        if item.media != .images, let raw = item.mediaURL, let url = URL(string: raw) {
            plan = .video(VideoSource(video: url,
                                      audio: [],
                                      referer: item.platform == .bilibili
                                          ? "https://www.bilibili.com" : "https://www.douyin.com/",
                                      label: "直链"))
            return
        }

        // 6) 抖音视频：列表接口不再给 play_addr，点开时去分享页现取一次。
        //    图集 / 实况（aweme_type 68/150/2）在抓取阶段就分流成 images，不会走到这里。
        if item.platform == .douyin, item.media == .video {
            note = "正在解析抖音视频地址…"
            if let id = Self.awemeID(item), let raw = await DouyinWeb.shared.playURL(awemeID: id) {
                if let url = URL(string: raw) {
                    plan = .video(VideoSource(video: url, audio: [],
                                              referer: "https://www.iesdouyin.com/",
                                              label: "直链"))
                    note = ""
                    return
                }
            }
            note = "这条视频暂时取不到直链，可回原站观看。"
        }

        // 7) 图集兜底：media 不是 images 但带了图（老缓存 / 外部源），也直接看
        if !item.gallery.isEmpty {
            let live = Self.alignedLive(item)
            plan = .images(item.gallery.compactMap { FeedURL.url($0) }, live: live)
            return
        }

        // 8) 纯文字动态
        let body = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if item.media == .text, !body.isEmpty {
            plan = .text(body)
            return
        }

        // 9) 兜底：外链
        if let url = URL(string: item.link), url.isWebLink {
            let reason: String
            switch item.platform {
            case .xiaohongshu:
                reason = LoginStore.shared.isLoggedIn(.xiaohongshu)
                    ? "这篇笔记没解析出正文，点「在平台打开」可看全文。"
                    : "小红书笔记正文需要登录才能读；登录后这里会直接显示正文。"
            case .douyin:
                reason = "这条视频取不到播放地址；如果是图集或实况，点「在平台打开」回原站查看。"
            case .coolapk:
                reason = "这篇帖子暂时读不出内容，点「在平台打开」回原站查看。"
            default:
                reason = "这条内容没有可以直接播放的地址。"
            }
            plan = .external(url, reason: reason)
        } else {
            plan = .external(URL(string: "https://www.bilibili.com")!, reason: "这条内容没有可打开的原站地址。")
        }
    }

    /// 抖音作品的 aweme_id：`<authorId>::<awemeId>` 或视频链接里取。
    static func awemeID(_ item: FeedItem) -> String? {
        if let tail = item.id.split(separator: "::").last, tail.allSatisfy({ $0.isNumber }), !tail.isEmpty {
            return String(tail)
        }
        if let re = try? NSRegularExpression(pattern: "/video/(\\d+)"),
           let m = re.firstMatch(in: item.link, range: NSRange(item.link.startIndex..., in: item.link)),
           let r = Range(m.range(at: 1), in: item.link) {
            return String(item.link[r])
        }
        return nil
    }
}

// MARK: - 阅读器面板

/// 阅读器外壳：铺在窗口内容之上的一层，自带遮罩 + 圆角卡片。
///
/// 为什么不用 `.sheet`：AppKit 的 sheet 会把超出父窗口的部分直接裁掉，
/// 尺寸还给不到我们手里 —— 结果就是关闭按钮跑到窗口外、播放控件被切一半。
/// 这里用 GeometryReader 拿窗口的真实可用尺寸，卡片按可用空间收缩，
/// 任何窗口大小下控件都在屏内。
struct FeedReaderOverlay: View {
    let item: FeedItem
    var onClose: () -> Void

    var body: some View {
        GeometryReader { geo in
            // 标准展示尺寸随屏幕分辨率 / DPI 走（见 standardBox），再和窗口真实可用空间取交，
            // 卡片实际尺寸交给阅读器按媒体比例决定：竖屏视频就收成竖卡，横屏视频就摊平，
            // 图片按原图比例，控件永远在框里。
            let box = Self.standardBox(window: geo.size)

            ZStack {
                Color.black.opacity(0.26)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)

                FeedReaderSheet(item: item, box: box, onClose: onClose)
                    // 每条内容一份独立状态（尺寸、翻页、实况播放），换作品即重建。
                    .id(item.id)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        // 出入场：轻微缩放 + 淡入淡出，比纯透明度更有「浮层」的纵深感。
        .transition(.scale(scale: 0.965, anchor: .center).combined(with: .opacity))
        .onExitCommand(perform: onClose)
    }

    /// 按屏幕分辨率与 DPI 计算阅读器的「标准展示尺寸」。
    ///
    /// - 屏幕可视区（点）越大，给阅读器的标准框越大：小屏笔记本 ~0.68×0.74 的可视区，
    ///   外接大屏则封顶，避免卡片大得离谱。
    /// - DPI 感知：1x 屏（无超采样，点 = 物理像素）同样点数观感更大，乘 0.9 收一档；
    ///   2x/3x Retina 用满系数，媒体按原片像素 1:1.4 以上的清晰度呈现。
    /// - 结果再与主窗口可用空间取交（调用处），窗口小于标准框时以窗口为准。
    /// - **下限同样受窗口钳制**：早期固定 620×400 的下限会把卡片顶得比窗口还大，
    ///   画面与关闭按钮被窗口边缘裁掉 —— 这正是「视频显示不全」的根因之一。
    private static func standardBox(window: CGSize) -> CGSize {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame.size ?? window
        let scale = screen?.backingScaleFactor ?? 2.0
        let dpi: CGFloat = scale >= 2 ? 1.0 : 0.9
        let w = min(vf.width * 0.68 * dpi, 1180 * dpi)
        let h = min(vf.height * 0.74 * dpi, 760 * dpi)
        let availW = max(window.width - 48, 320)
        let availH = max(window.height - 44, 280)
        return CGSize(width: min(max(w, min(520, availW)), availW),
                      height: min(max(h, min(400, availH)), availH))
    }
}

/// 卡片布局：媒体区 / 侧栏 / 整卡尺寸都由媒体真实比例算出来。
private struct ReaderLayout {
    var card: CGSize
    var media: CGSize
    /// 0 表示不显示右侧信息栏（酷安帖子通栏阅读）。
    var info: CGFloat
}

struct FeedReaderSheet: View {
    let item: FeedItem
    /// 外层给的可用空间（已扣掉四周留白）。
    var box: CGSize = CGSize(width: 1080, height: 720)
    /// 浮层场景由外部关；`nil` 时退回环境里的 dismiss（兼容旧的 sheet 用法）。
    var onClose: (() -> Void)?

    @StateObject private var model = FeedReaderModel()
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var feeds = FeedsStore.shared
    @ObservedObject private var dl = FeedDownloader.shared

    /// 媒体真实宽高比（宽 / 高）。视频从 AVTrack 读，图片解码后读，拿不到就退回默认版式。
    @State private var aspect: CGFloat?

    /// 顶栏固定高度。
    private static let topBarHeight: CGFloat = 44

    private var author: FeedAuthor? { feeds.author(item.sourceId) }

    /// 顶栏展示的源名称：外部导入源用导入时的名字，内置平台作者用昵称。
    private var sourceName: String {
        let name = author?.name ?? item.author
        return name.isEmpty ? "订阅源" : name
    }

    private var isArticle: Bool {
        if case .article = model.plan { return true }
        return false
    }

    /// 图集有底部独立工具条；视频控制栏悬浮不占高度。
    private var isGallery: Bool {
        if case .images = model.plan { return true }
        return false
    }

    /// 全部尺寸在这里一次算清，避免「谁该多宽」在视图树里来回猜。
    private var layout: ReaderLayout {
        let top = Self.topBarHeight
        let maxW = box.width
        let maxH = box.height
        let chrome: CGFloat = isGallery ? ReaderGalleryPane.barHeight + 1 : 0

        // 酷安帖子：单栏阅读，不要右侧信息栏（正文可读宽度优先）。
        if isArticle {
            let w = min(920, maxW)
            return ReaderLayout(card: CGSize(width: w, height: maxH),
                                media: CGSize(width: w, height: maxH - top - 1),
                                info: 0)
        }

        // 还不知道媒体比例：用固定的 1020×660 版式，等比例到了再收。
        guard let raw = aspect, raw > 0.1, raw.isFinite else {
            let w = min(1020, maxW)
            let h = min(660, maxH)
            let info: CGFloat = w >= 940 ? 296 : 244
            return ReaderLayout(card: CGSize(width: w, height: h),
                                media: CGSize(width: max(w - info - 1, 160),
                                              height: max(h - top - 1, 120)),
                                info: info)
        }

        // 超长截图 / 超宽全景按有限比例算卡：图自己在框里滚动或留边，卡片不会变成一条缝。
        let a = min(max(raw, 0.62), 3.4)
        let info: CGFloat = a < 0.95 ? 224 : (maxW >= 940 ? 296 : 244)
        let availW = max(maxW - info - 1, 200)
        let availH = max(maxH - top - 1 - chrome, 160)
        var mw = availW
        var mh = availW / a
        if mh > availH {
            mh = availH
            mw = availH * a
        }
        return ReaderLayout(card: CGSize(width: mw + info + 1, height: mh + chrome + top + 1),
                            media: CGSize(width: mw, height: mh + chrome),
                            info: info)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .frame(height: Self.topBarHeight)
            Rectangle().fill(Palette.hairline).frame(height: 1)

            HStack(spacing: 0) {
                mediaPane
                    .frame(width: layout.media.width, height: layout.media.height)
                    .clipped()
                if layout.info > 0 {
                    Rectangle().fill(Palette.hairline).frame(width: 1)
                    infoPane
                        .frame(width: layout.info, height: layout.media.height)
                        .clipped()
                }
            }
        }
        .frame(width: layout.card.width, height: layout.card.height)
        .background(sheetBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.26), radius: 34, x: 0, y: 14)
        // 比例一到，卡片平滑过渡到「正好装下这条内容」的尺寸。
        .animation(Motion.smooth, value: layout.card.width)
        .animation(Motion.smooth, value: layout.card.height)
        // 以作品 id 为触发键：换一条内容必须重新解析。
        // 以前是无 id 的 `.task`，浮层没被移除时（连着从别处打开另一条）会沿用上一条的 plan，
        // 结果「点的是 A、放的是 B」。
        .task(id: item.id) { await model.resolve(item) }
        .onDisappear { FullScreenPlayer.shared.close() }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var sheetBackground: some View {
        ZStack {
            Rectangle().fill(.regularMaterial)
            Rectangle().fill(Color.primary.opacity(0.02))
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 8) {
            // 统一「源」模型：外部导入源直接展示源配置里的名称，不再单独标「外部源」。
            if item.platform == .external {
                Icon.rss.body(size: 13)
                    .foregroundStyle(.secondary)
                Text(sourceName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            } else {
                item.platform.brandIcon(16)
                Text(item.platform.shortLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(item.platform.tint)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(item.platform.tint.opacity(0.14)))
            }

            Text(headerKind)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(-1)

            Spacer(minLength: 8)

            if !model.note.isEmpty {
                Text(model.note)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(-1)
            }

            downloadButton

            // 明确的关闭按钮：图标 + 文字，任何平台都长一样，Esc 同效。
            Button { close() } label: {
                HStack(spacing: 4) {
                    Icon.close.body(size: 10)
                    Text("关闭").font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06)))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .keyboardShortcut(.cancelAction)
            .help("关闭阅读器（Esc）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: 下载

    /// 当前这条能下载什么：图集存整组图 + 实况片段，视频存单个 mp4。
    private var downloadPayload: FeedDownloader.Payload {
        var p = FeedDownloader.Payload(title: item.title,
                                       platform: item.platform,
                                       referer: downloadReferer)
        switch model.plan {
        case .images(let urls, let live):
            p.images = urls
            p.live = live
        case .video(let src):
            p.video = src.video
            if let r = src.referer { p.referer = r }
        case .bilibili(let src):
            // DASH：画面与声音分开取，下载时合成一个 mp4。没有分轨就用 mp4 兜底线路。
            if let q = src.defaultQuality {
                p.video = q.video
                p.audio = q.audio.first
            } else if let mp4 = src.mp4Fallback {
                p.video = mp4
            }
            p.referer = "https://www.bilibili.com"
        default:
            if let cover = item.cover, let u = FeedURL.url(cover) { p.images = [u] }
        }
        return p
    }

    private var downloadReferer: String? {
        switch item.platform {
        case .bilibili: return "https://www.bilibili.com"
        case .douyin: return "https://www.douyin.com/"
        case .coolapk: return CoolapkEditor.pageURL
        case .xiaohongshu, .external: return nil
        }
    }

    private var downloadButton: some View {
        let phase = dl.phase(item.id)
        let enabled = downloadPayload.hasAnything
        return Button {
            dl.trigger(item.id, payload: downloadPayload)
        } label: {
            HStack(spacing: 4) {
                switch phase {
                case .running:
                    ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 10, height: 10)
                case .finished(_, let skipped):
                    Image(systemName: skipped > 0 ? "checkmark.circle.badge.questionmark" : "checkmark.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(skipped > 0 ? Palette.warn : Palette.online)
                    Text(skipped > 0 ? "已下 \(downloadCount - skipped) 项" : "已下载")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                default:
                    Icon.download.body(size: 10)
                        .foregroundStyle(enabled ? Palette.accent : Color.secondary)
                }
                if case .idle = phase {
                    Text("下载").font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(enabled ? Palette.accent : Color.secondary)
                } else if case .failed = phase {
                    Text("重试").font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.warn)
                } else if case .running(let done, let total) = phase {
                    Text("\(done)/\(total)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Palette.accent)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.06)))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(!enabled)
        .help(downloadHint(phase))
    }

    private var downloadCount: Int {
        let p = downloadPayload
        return p.images.count + p.live.compactMap { $0 }.count + (p.video == nil ? 0 : 1)
    }

    private func downloadHint(_ phase: FeedDownloader.Phase) -> String {
        switch phase {
        case .idle: return "下载到「下载/个人工作台」，图片与实况各存一份"
        case .running(let done, let total): return "正在下载 \(done)/\(total)"
        case .finished(let folder, let skipped):
            return (skipped > 0 ? "已完成，\(skipped) 项失败；" : "已下载；")
                + "点一下在访达显示：\(folder.lastPathComponent)"
        case .failed(let why): return "下载失败：\(why)"
        }
    }

    private var headerKind: String {
        switch model.plan {
        case .video: return "视频"
        case .bilibili(let src): return "视频 · \(src.qualities.count) 档画质"
        case .images(let list, let live):
            let n = live.compactMap { $0 }.count
            return n > 0 ? "图片 · \(list.count) 张 · 实况 \(n)" : "图片 · \(list.count) 张"
        case .text: return "文字"
        case .article: return "帖子"
        case .web: return "笔记"
        case .external: return "原站"
        case .none: return model.loading ? "载入中" : "内容"
        }
    }

    // MARK: 内容区（随类型切换）

    @ViewBuilder
    private var mediaPane: some View {
        if model.loading, model.plan == nil {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在准备内容…").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        } else {
            switch model.plan {
            case .video(let source):
                ReaderVideoPane(sources: nil, source: source, poster: item.cover,
                                title: item.title, width: layout.media.width, height: layout.media.height,
                                onAspect: { aspect = $0 })
            case .bilibili(let src):
                ReaderVideoPane(sources: src, source: nil, poster: item.cover,
                                title: item.title, width: layout.media.width, height: layout.media.height,
                                onAspect: { aspect = $0 })
            case .images(let urls, let live):
                ReaderGalleryPane(urls: urls,
                                  live: live,
                                  width: layout.media.width,
                                  height: layout.media.height,
                                  onAspect: { aspect = $0 })
            case .text(let body):
                ReaderTextPane(text: body)
            case .article(let post):
                ReaderArticlePane(item: post, width: layout.media.width, height: layout.media.height)
            case .web(let url, let platform, let note):
                ReaderWebPane(url: url, platform: platform, note: note)
            case .external(let url, let reason):
                ReaderExternalPane(url: url, reason: reason, cover: item.cover, title: item.title)
            case .none:
                ReaderExternalPane(url: URL(string: item.link) ?? URL(string: "https://www.bilibili.com")!,
                                   reason: "没能解析出可播放的内容。",
                                   cover: item.cover, title: item.title)
            }
        }
    }

    // MARK: 右侧信息

    private var infoPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        if let likes = item.likes, !likes.isEmpty {
                            statChip(icon: .eye, text: "\(likes) 赞")
                        }
                        if !item.publishedAt.isEmpty, let d = Date.fromISO(item.publishedAt) {
                            statChip(icon: .almanac, text: d.shortTime)
                        }
                        statChip(icon: item.media == .video ? .play : .photo, text: item.kindText)
                    }
                }

                Rectangle().fill(Palette.hairline).frame(height: 1)

                if let author {
                    HStack(spacing: 9) {
                        AuthorAvatar(author: author, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(author.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            if item.platform != .external {
                                HStack(spacing: 4) {
                                    Text(author.platform.shortLabel)
                                    if let fans = author.fansText {
                                        Text("·")
                                        Text(fans)
                                    }
                                }
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            } else if let fans = author.fansText {
                                Text(fans)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }

                if !item.summary.isEmpty, item.summary != item.title {
                    Text(item.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button {
                        SafeOpen.open(item.link)
                    } label: {
                        HStack(spacing: 5) {
                            Icon.external.body(size: 10.5)
                            Text("在平台打开").font(.system(size: 11.5))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(item.platform.tint.opacity(0.14)))
                        .foregroundStyle(item.platform.tint)
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.link, forType: .string)
                    } label: {
                        Icon.copy.body(size: 11)
                            .frame(width: 30, height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.06)))
                            .foregroundStyle(.secondary)
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("复制链接")
                }

                Spacer(minLength: 0)
            }
            .padding(16)
        }.scrollIndicators(.hidden)
    }

    private func statChip(icon: Icon, text: String) -> some View {
        HStack(spacing: 3) {
            icon.body(size: 9).foregroundStyle(.tertiary)
            Text(text).font(.system(size: 9.5)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - 视频

private struct ReaderVideoPane: View {
    /// B 站：可切画质。
    var sources: BiliSource?
    /// 普通直链（抖音等）。
    var source: VideoSource?

    let poster: String?
    let title: String
    /// 视频区可用宽高（由外层卡片算好传入）：控件条按这个宽度排版，
    /// 不会被 Slider 的固有宽度撑出卡片右边。
    let width: CGFloat
    let height: CGFloat
    /// 读出原片比例后回传给阅读器：整张卡会收成「正好装下这条片子」的尺寸。
    var onAspect: ((CGFloat) -> Void)? = nil

    @StateObject private var ctl = VideoController()
    @State private var qn = 0
    @State private var triedFallback = false
    /// 控制栏显隐：点视频区切换；播放中 4 秒无操作自动收起，暂停时始终显示。
    @State private var barVisible = true
    @State private var hideTask: Task<Void, Never>?

    /// 控件条高度：两行（进度 / 工具）+ 内边距。
    private static let barHeight: CGFloat = 76

    var body: some View {
        // 悬浮控制栏（参考腾讯视频 / 优酷）：控件条带渐变遮罩**盖在画面上**，
        // 显隐只动遮罩的透明度与位移，播放区始终占满整个媒体高度 ——
        // 控件出现 / 收起都不会挤压或改变视频画面。
        ZStack(alignment: .bottom) {
            stage
                .frame(width: width, height: height)
                .clipped()

            if barVisible {
                VideoControlBar(ctl: ctl,
                                onFullscreen: { FullScreenPlayer.shared.show(ctl: ctl, title: title) },
                                onDark: true,
                                qualities: sources?.qualities ?? [],
                                currentQN: qn,
                                onPickQuality: { pick($0) })
                    .frame(width: width, height: Self.barHeight)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height, alignment: .bottom)
        .clipped()
        .onAppear {
            start()
            scheduleHide()
            if let a = ctl.aspect, a > 0 { onAspect?(a) }
        }
        .onDisappear {
            hideTask?.cancel()
            ctl.teardown()
        }
        .onChange(of: ctl.playing) { _ in scheduleHide() }
        // 原片比例读出来了：交给外层把卡片收成对应形状。
        .onChange(of: ctl.aspect) { a in
            if let a, a > 0 { onAspect?(a) }
        }
        .onChange(of: ctl.failed) { failed in
            // DASH 播不出来时退回 mp4 兜底线路，别让用户卡在错误页。
            guard failed, let src = sources, let mp4 = src.mp4Fallback, !triedFallback else { return }
            triedFallback = true
            ctl.load(VideoSource(video: mp4, audio: [],
                                 referer: "https://www.bilibili.com",
                                 label: "720P 兼容线路"))
        }
    }

    /// 播放区：黑底 + 一块**铺满 stage 的单一播放面**。
    /// 历史教训：曾按读到的比例给 PlayerSurface 显式 frame，aspect 一发布 SwiftUI 就
    /// 在「无 frame / 有 frame」两个分支间换 NSView —— AVPlayerLayer 换宿主叠加卡片
    /// 同步改尺寸，videoRect 算错，画面会被裁成一条横带（抖音实测复现）。
    /// 现在播放面是同一实例、始终铺满 stage，由 resizeAspect 层内适配（永不裁剪）；
    /// stage 本身已按原片比例成型（卡片随 aspect 收缩），不会有浪费黑边。
    private var stage: some View {
        // 黑底 + 低透明度封面 + **铺满 stage 的单一播放面**。
        // 历史教训①：曾按读到的比例给 PlayerSurface 显式 frame，aspect 一发布 SwiftUI
        // 就在「无 frame / 有 frame」两个分支间换 NSView —— AVPlayerLayer 换宿主叠加
        // 卡片同步改尺寸，videoRect 算错，画面会被裁成一条横带（抖音实测复现）。
        // 现在播放面是同一实例、始终铺满 stage，由 resizeAspect 层内适配（永不裁剪）。
        // 历史教训②：**封面不能用 .blur()**。macOS 26 上与 NSViewRepresentable 同容器
        // 的模糊视图会让 SwiftUI 的几何同步错乱 —— 播放面被给到一个错误的尺寸
        // （实测 1057×595）后再也不更新，画面错位/只剩一条缝（B 站竖屏实测复现；
        // 全屏窗口没有模糊封面所以一直正常）。封面只做低透明度平铺。
        ZStack {
            Color.black
            if let poster, let u = FeedURL.url(poster) {
                FillCover(url: u)
                    .opacity(0.18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            PlayerSurface(player: ctl.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 控制栏收起后给一个极简状态角标，点哪里都能唤回控制栏。
            if !barVisible {
                HStack(spacing: 5) {
                    Image(systemName: ctl.playing ? "play.fill" : "pause.fill")
                        .font(.system(size: 8, weight: .semibold))
                    Text(timeText(ctl.progress))
                        .font(.system(size: 9, design: .monospaced))
                        .monospacedDigit()
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.black.opacity(0.45)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(10)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { toggleBar() }
    }

    private func timeText(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    // MARK: 控制栏显隐

    private func toggleBar() {
        guard !ctl.failed else { return }
        withAnimation(Motion.soft) { barVisible.toggle() }
        scheduleHide()
    }

    /// 播放中 4 秒无操作自动收起；暂停、加载失败时永远显示。
    private func scheduleHide() {
        hideTask?.cancel()
        guard barVisible, ctl.playing, !ctl.failed else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, ctl.playing, barVisible else { return }
            withAnimation(Motion.soft) { barVisible = false }
        }
    }

    private func start() {
        if let src = sources, let q = src.defaultQuality {
            qn = q.qn
            ctl.load(VideoSource(video: q.video, audio: q.audio,
                                 referer: "https://www.bilibili.com", label: q.label))
        } else if let source {
            ctl.load(source)
        }
    }

    private func pick(_ q: BiliQuality) {
        guard q.qn != qn else { return }
        let resume = ctl.progress
        qn = q.qn
        ctl.load(VideoSource(video: q.video, audio: q.audio,
                             referer: "https://www.bilibili.com", label: q.label),
                 startAt: resume)
        scheduleHide()
    }
}

// MARK: - 图集

/// 图集：一张一张看，图片按原图比例完整显示（不裁剪）。
/// 长图（截图、竖幅漫画）不再缩成一条：整宽铺开、上下滚动看全。
private struct ReaderGalleryPane: View {
    let urls: [URL]
    /// 实况照片的动态片段，与 `urls` 同下标；nil = 这张是静态图。
    var live: [URL?] = []
    let width: CGFloat
    let height: CGFloat
    /// 当前这张的原图比例，回传给阅读器把卡片收成合适形状。
    var onAspect: ((CGFloat) -> Void)? = nil

    @State private var index = 0
    @State private var zoomed = false
    @State private var currentSize: CGSize?
    @State private var sentAspect: CGFloat?
    /// 当前这张是否在放实况片段。
    @State private var playingLive = false
    /// 实况片段的下载 / 播放状态。
    @StateObject private var clip = LiveClipModel()
    /// 翻到实况图就自动播（可在工具条里关掉，偏好记在本地）。
    @AppStorage("feeds.liveAutoplay") private var autoLive = true

    /// 底部工具条高度（含分隔线）：算卡高时外层已经预留，这里保持一致。
    static let barHeight: CGFloat = 34

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black.opacity(0.92)

                if urls.indices.contains(index) {
                    ZoomableImage(url: urls[index], zoomed: $zoomed) { size in
                        guard size.width > 1, size.height > 1 else { return }
                        currentSize = size
                        report(size)
                    }
                    .id(index)

                    // 实况：点「实况」把短片叠在静态图上循环播；再点回到静态图。
                    // 片段先落盘再播（见 LiveClipModel）：抖音直链 302 到签名 CDN，
                    // 直接丢给 AVPlayer 会静默失败，只剩一张黑屏。
                    if playingLive, let source = liveClip {
                        if let file = clip.file {
                            LiveClipView(url: file)
                                .id(file)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        } else if clip.failed {
                            VStack(spacing: 8) {
                                Image(systemName: "livephoto.slash")
                                    .font(.system(size: 26, weight: .light))
                                Text("这段实况没取到动态片段")
                                    .font(.system(size: 12, weight: .medium))
                                Text("静态图还能看，或回原站看实况")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.white.opacity(0.65))
                                Button("重试") { clip.load(source) }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .semibold))
                                    .padding(.horizontal, 12).padding(.vertical, 5)
                                    .background(Capsule().fill(.white.opacity(0.16)))
                            }
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(18)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(.black.opacity(0.55)))
                        } else {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                    }
                }

                HStack {
                    arrow(.back) { step(-1) }
                    Spacer()
                    arrow(.chevron) { step(1) }
                }
                .padding(.horizontal, 10)

                // 左上角实况角标：告诉用户「这张会动」，点它就播 / 停。
                // 以前只有底部工具条一个小按钮，实况图看着和静态图没区别。
                if liveClip != nil {
                    Button { toggleLive() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: playingLive ? "livephoto.play" : "livephoto")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(playingLive ? "实况播放中" : "实况")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 7).padding(.vertical, 3.5)
                        .background(Capsule().fill(.black.opacity(playingLive ? 0.55 : 0.42)))
                        .overlay(Capsule().strokeBorder(.white.opacity(playingLive ? 0.28 : 0.12),
                                                       lineWidth: 0.8))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(10)
                    .help(playingLive ? "暂停实况片段" : "播放实况片段")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .onAppear { syncLive() }
            .onChange(of: index) { _ in syncLive() }
            .onChange(of: autoLive) { _ in syncLive() }

            Rectangle().fill(Palette.hairline).frame(height: 1)

            // 图片专属工具条：翻页 + 序号 + 缩放（卡片窄的时候自动收起缩略图）
            HStack(spacing: 10) {
                Button { zoomed.toggle() } label: {
                    HStack(spacing: 4) {
                        Icon.search.body(size: 10)
                        Text(zoomed ? "还原" : "放大").font(.system(size: 9.5))
                    }
                    .foregroundStyle(zoomed ? Palette.accent : Color.secondary)
                }
                .buttonStyle(.plain)

                if liveClip != nil {
                    Divider().frame(height: 12)
                    Button { toggleLive() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: playingLive ? "livephoto.play" : "livephoto")
                                .font(.system(size: 9.5))
                            Text(playingLive ? "停止" : "实况").font(.system(size: 9.5))
                        }
                        .foregroundStyle(playingLive ? Palette.accent : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("实况照片：按一下播放动态片段")

                    // 自动播放偏好：长图集里连着看实况时不用一张张点。
                    Button {
                        autoLive.toggle()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: autoLive ? "wand.and.stars" : "wand.and.stars.inverse")
                                .font(.system(size: 9))
                            Text("自动").font(.system(size: 9.5))
                        }
                        .foregroundStyle(autoLive ? Palette.accent : Color.secondary.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    .help(autoLive ? "翻到实况图自动播放（点一下关掉）" : "翻到实况图不自动播放")
                }

                Divider().frame(height: 12)

                Text("\(index + 1) / \(urls.count)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                if let s = currentSize {
                    Text(verbatim: "\(Int(s.width))×\(Int(s.height))")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 4)

                // 缩略条：点多张图时快速切换；窄卡片放不下就整条隐藏。
                if urls.count > 1, width > 560 {
                    HStack(spacing: 4) {
                        ForEach(Array(urls.prefix(12).enumerated()), id: \.offset) { i, u in
                            Button {
                                index = i; zoomed = false; playingLive = false; clip.stop()
                            } label: {
                                FillCover(url: u)
                                    .frame(width: 22, height: 22)
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(i == index ? Palette.accent : .clear, lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Self.barHeight)
            .background(Color.primary.opacity(0.03))
        }
        .frame(width: width, height: height)
    }

    private func report(_ size: CGSize) {
        let a = size.width / size.height
        if let sent = sentAspect, abs(sent - a) < 0.01 { return }
        sentAspect = a
        onAspect?(a)
    }

    private var liveClip: URL? {
        guard live.indices.contains(index) else { return nil }
        return live[index]
    }

    private func step(_ d: Int) {
        guard !urls.isEmpty else { return }
        index = min(max(index + d, 0), urls.count - 1)
        zoomed = false
        playingLive = false
        clip.stop()
    }

    /// 播放 / 暂停当前这张的实况片段。
    private func toggleLive() {
        guard let src = liveClip else { return }
        withAnimation(Motion.soft) { playingLive.toggle() }
        if playingLive { clip.load(src) } else { clip.stop() }
    }

    /// 翻页后同步实况状态：开了「自动」就直接播，关掉就停在静态图。
    private func syncLive() {
        guard autoLive, let src = liveClip else {
            playingLive = false
            clip.stop()
            return
        }
        playingLive = true
        clip.load(src)
    }

    private func arrow(_ icon: Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon.body(size: 13)
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 30, height: 30)
                .background(Circle().fill(.black.opacity(0.32)))
                .rotationEffect(.degrees(icon == .back ? 0 : 180))
        }
        .buttonStyle(.plain)
    }
}

/// 实况片段的取用状态。
///
/// 以前直接把抖音直链塞 `AVPlayerItem(url:)`：那个地址会 302 到签名 CDN，
/// AVPlayer 自带的加载器不认我们补的 Referer/UA，失败也不抛错 —— 表现就是
/// 「点了实况没反应 / 一直是黑屏」。现在先用 URLSession 下到本地再播：
/// 成功有文件、失败能说清原因，重复播放也不耗流量。
@MainActor
private final class LiveClipModel: ObservableObject {
    @Published private(set) var file: URL?
    @Published private(set) var failed = false

    private var current: URL?
    private var task: Task<Void, Never>?

    func load(_ url: URL) {
        // 已经在播这一条就不用重复下；失败 / 重新点「实况」时允许再试一次。
        if current == url, file != nil { return }
        current = url
        file = nil
        failed = false
        task?.cancel()
        task = Task { [weak self] in
            let local = await LiveClipCache.shared.local(for: url)
            guard !Task.isCancelled, let self, self.current == url else { return }
            if let local {
                self.file = local
            } else {
                self.failed = true
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        current = nil
        file = nil
        failed = false
    }
}

/// 实况片段的磁盘缓存（`cache/live/<sha256>.mp4`）。
/// 顺带做一次轻量清理：7 天没碰过的片段直接删，避免无声涨到几百兆。
actor LiveClipCache {
    static let shared = LiveClipCache()

    private let fm = FileManager.default
    private let dir: URL
    private let ttl: TimeInterval = 7 * 24 * 3600

    private init() {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        dir = base
            .appendingPathComponent("cn.workbench.swift", isDirectory: true)
            .appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent("live", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func local(for url: URL) async -> URL? {
        prune()
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        let dst = dir.appendingPathComponent("\(name).mp4")
        if let size = (try? dst.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 4096 {
            return dst
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        // 抖音 CDN 认这两样；缺了会 403 或返回一段 0 字节的壳。
        req.setValue("https://www.douyin.com/", forHTTPHeaderField: "Referer")
        req.setValue(FeedCache.browserUA, forHTTPHeaderField: "User-Agent")

        guard let (tmp, resp) = try? await URLSession.shared.download(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let size = (try? tmp.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 4096
        else { return nil }

        try? fm.removeItem(at: dst)
        guard (try? fm.moveItem(at: tmp, to: dst)) != nil else { return nil }
        return dst
    }

    private func prune() {
        let cutoff = Date().addingTimeInterval(-ttl)
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        for n in names {
            let u = dir.appendingPathComponent(n)
            guard let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            else { continue }
            if m < cutoff { try? fm.removeItem(at: u) }
        }
    }
}

/// 实况照片的动态片段：静音循环播放，铺在静态图上面。
private struct LiveClipView: NSViewRepresentable {
    /// 本地文件（已落盘的片段），不是网络地址。
    let url: URL

    func makeNSView(context: Context) -> LiveClipHost {
        let host = LiveClipHost()
        host.play(url)
        return host
    }

    func updateNSView(_ host: LiveClipHost, context: Context) {
        host.play(url)
    }

    static func dismantleNSView(_ host: LiveClipHost, coordinator: ()) {
        host.stop()
    }
}

final class LiveClipHost: NSView {
    private let player = AVPlayer()
    private let playerLayer = AVPlayerLayer()
    private var current: URL?
    private var loopObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        player.isMuted = true
        player.actionAtItemEnd = .none
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
        loopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            self.player.seek(to: .zero)
            self.player.play()
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        player.pause()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func play(_ url: URL) {
        guard current != url else {
            if player.rate == 0 { player.play() }
            return
        }
        current = url
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.play()
    }

    func stop() {
        player.pause()
    }
}


/// 可双击 / 捏合缩放的图片：拖动查看细节。
/// 比例比显示区更“瘦长”时改走纵向滚动，避免长图被压成细条。
private struct ZoomableImage: View {
    let url: URL
    @Binding var zoomed: Bool
    var onSize: ((CGSize) -> Void)? = nil

    @State private var image: NSImage?
    @State private var failed = false
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image {
                    let imageAspect = image.size.width / max(image.size.height, 1)
                    let areaAspect = geo.size.width / max(geo.size.height, 1)
                    if scale <= 1.01, imageAspect < areaAspect - 0.02 {
                        // 长图：整宽显示 + 上下滚动，整张内容都能看到。
                        ScrollView(.vertical, showsIndicators: true) {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(imageAspect, contentMode: .fit)
                                .frame(width: geo.size.width)
                                .onTapGesture(count: 2) {
                                    withAnimation(Motion.snap) {
                                        scale = 2.2
                                        offset = .zero
                                    }
                                }
                        }.scrollIndicators(.hidden)
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .scaleEffect(scale)
                            .offset(offset)
                            .gesture(
                                DragGesture()
                                    .onChanged { v in
                                        guard scale > 1 else { return }
                                        offset = v.translation
                                    }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(Motion.snap) {
                                    scale = scale > 1 ? 1 : 2.2
                                    offset = .zero
                                }
                            }
                            .onChange(of: zoomed) { z in
                                withAnimation(Motion.snap) {
                                    scale = z ? 2.2 : 1
                                    offset = .zero
                                }
                            }
                    }
                } else if failed {
                    VStack(spacing: 6) {
                        Icon.photo.body(size: 22).foregroundStyle(.white.opacity(0.45))
                        Text("这张图取不到，可用右侧「在平台打开」看原图")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                } else {
                    ProgressView().controlSize(.small).tint(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipped()
        .task(id: url) {
            image = nil
            failed = false
            scale = 1
            offset = .zero
            await load()
        }
    }

    private func load() async {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(Self.referer(for: url), forHTTPHeaderField: "Referer")
        // 酷安图床除了 Referer 还挑 UA，少了就返回 567 / 空响应（图集一片黑）。
        req.setValue(FeedCache.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let img = NSImage(data: data) else {
            failed = true
            return
        }
        image = img
        onSize?(img.size)
    }

    /// 图床多数校验 referer：B 站、酷安不带就是 403 / 567。
    private static func referer(for url: URL) -> String {
        let host = url.host ?? ""
        if host.contains("coolapk") { return CoolapkEditor.pageURL }
        if host.contains("hdslb") || host.contains("biliimg") { return "https://www.bilibili.com" }
        return "https://www.xiaohongshu.com"
    }
}

// MARK: - 应用内网页（登录态）

/// 小红书登录后直接读笔记页：正文、整组图片、评论都在平台自己的页面里。
/// 用平台专属的持久存储，所以页面看到的就是用户已登录的样子。
///
/// 小红书的笔记页会带整套社区 UI（评论区、点赞收藏分享、关注、底部输入条）。
/// 这里默认开「只显示内容」：注入 CSS + 一次扫描把这些交互隐藏，只留图片 / 视频 / 实况。
private struct ReaderWebPane: View {
    let url: URL
    let platform: FeedPlatform
    let note: String

    @State private var webView: WKWebView?
    @State private var nav: WebPaneDelegate?
    @State private var loading = true
    /// 纯净阅读：小红书默认开，其它平台没有这套社区 UI，直接关。
    @State private var contentOnly = true

    private var cleanable: Bool { platform == .xiaohongshu }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.primary.opacity(0.02)
                if let webView {
                    WebViewBox(webView: webView)
                } else {
                    ProgressView().controlSize(.small)
                }
                if loading {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在打开\(platform.label)…").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(Palette.hairline).frame(height: 1)

            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Circle().fill(LoginStore.shared.isLoggedIn(platform) ? Palette.online : Palette.warn)
                        .frame(width: 5, height: 5)
                    Text(note).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                .layoutPriority(-1)

                Spacer(minLength: 6)

                if cleanable {
                    Button { toggleContentOnly() } label: {
                        HStack(spacing: 4) {
                            Icon.eye.body(size: 9.5)
                            Text(contentOnly ? "只显示内容" : "显示完整页面")
                                .font(.system(size: 9.5))
                        }
                        .foregroundStyle(contentOnly ? Palette.accent : Color.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(contentOnly ? "当前隐藏了评论、点赞等交互，点此恢复完整页面" : "隐藏评论、点赞、收藏等交互")
                }

                Button {
                    SafeOpen.open(url)
                } label: {
                    HStack(spacing: 4) {
                        Icon.external.body(size: 9.5)
                        Text("在浏览器打开").font(.system(size: 9.5))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Button {
                    loading = true
                    webView?.reload()
                } label: {
                    Icon.refresh.body(size: 10).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("重新加载")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.03))
        }
        .onAppear(perform: build)
        .onDisappear { webView?.stopLoading() }
    }

    private func toggleContentOnly() {
        contentOnly.toggle()
        // 页面已在：直接开关注入的样式，不重建，滚动位置与视频播放都不受影响。
        if let view = webView, !view.isLoading {
            view.evaluateJavaScript("window.__wbContentOnly && window.__wbContentOnly(\(contentOnly ? "false" : "true"));")
            return
        }
        rebuild()
    }

    /// 还没加载完就切模式：只能重建（脚本是挂配置上的）。
    private func rebuild() {
        webView?.stopLoading()
        webView = nil
        nav = nil
        loading = true
        build()
    }

    private func build() {
        guard webView == nil else { return }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = LoginStore.shared.dataStore(for: platform)
        cfg.applicationNameForUserAgent =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15"
        if cleanable, contentOnly {
            cfg.userContentController.addUserScript(
                WKUserScript(source: XhsClean.script,
                             injectionTime: .atDocumentEnd,
                             forMainFrameOnly: true))
        }
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 700, height: 600), configuration: cfg)
        let delegate = WebPaneDelegate { loading = false }
        view.navigationDelegate = delegate
        view.allowsBackForwardNavigationGestures = false
        nav = delegate
        view.load(URLRequest(url: url))
        webView = view
    }
}

private final class WebPaneDelegate: NSObject, WKNavigationDelegate {
    private let onFinish: () -> Void
    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        WebScheme.decide(navigationAction, decisionHandler)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onFinish()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onFinish()
    }
}

// MARK: - 文字

private struct ReaderTextPane: View {
    let text: String

    @State private var size: Double = 14
    @AppStorage("reader.lineSpacing") private var lineSpacing: Double = 7

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(text)
                    .font(.system(size: size))
                    .lineSpacing(lineSpacing)
                    .textSelection(.enabled)
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }.scrollIndicators(.hidden)

            // 文字专属工具条：字号 + 行距
            HStack(spacing: 10) {
                Text("字号").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                Text("\(Int(size))").font(.system(size: 10, weight: .medium, design: .rounded)).monospacedDigit()
                Stepper("", value: $size, in: 11...24, step: 1).labelsHidden().scaleEffect(0.8)

                Divider().frame(height: 12)

                Text("行距").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                Text(String(format: "%.0f", lineSpacing))
                    .font(.system(size: 10, weight: .medium, design: .rounded)).monospacedDigit()
                Slider(value: $lineSpacing, in: 0...16, step: 1).frame(width: 90)

                Spacer()

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    HStack(spacing: 4) {
                        Icon.copy.body(size: 9.5)
                        Text("复制全文").font(.system(size: 9.5))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.03))
        }
    }
}

// MARK: - 帖子（酷安）

/// 酷安帖子的阅读器，排版对齐酷安网页的帖子页：
/// 作者头像 + 昵称 + 「日期 · 机型」 → 大标题 → 正文段落与插图按原顺序穿插（图带着自己的灰色图注）
/// → 互动数（赞 / 回复 / 收藏）→ 底部一条「原文 / 复制」工具条。
///
/// 内容来源是 `coolapk.com/feed/<id>` 的服务端渲染页：编辑精选列表只给摘要（结尾「查看更多」），
/// 点进来要再取一次详情页才能拿到全文与全部插图。取不到就退回列表里的摘要，并说明原因。
private struct ReaderArticlePane: View {
    let item: FeedItem
    let width: CGFloat
    let height: CGFloat

    @State private var post: CoolapkPost?
    @State private var note = ""
    @State private var loading = true
    @State private var zoomURL: URL?

    /// 正文栏宽：网页是 ~700px 单栏，这里按卡片宽度自适应并封顶，行长不会太长。
    private var columnWidth: CGFloat { min(660, max(width - 64, 260)) }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        titleView
                        bodyBlocks
                        statsRow
                    }
                    .frame(width: columnWidth, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, 22)
                    .padding(.bottom, 26)
                    .frame(maxWidth: .infinity, alignment: .center)
                }.scrollIndicators(.hidden)

                Rectangle().fill(Palette.hairline).frame(height: 1)
                bottomBar
            }

            // 点图看大图：全屏遮罩 + 可缩放
            if let url = zoomURL {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.94)
                        .onTapGesture { zoomURL = nil }
                    ZoomableImage(url: url, zoomed: .constant(false))
                    Button {
                        zoomURL = nil
                    } label: {
                        Icon.close.body(size: 12)
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(.white.opacity(0.16)))
                    }
                    .buttonStyle(.plain)
                    .padding(14)
                }
                .transition(.opacity)
            }
        }
        .background(Color.primary.opacity(0.018))
        .task { await load() }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 10) {
            ArticleAvatar(url: post?.avatar ?? item.authorAvatar,
                          fallback: post?.author ?? item.author,
                          size: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text(post?.author ?? (item.author.isEmpty ? "酷安" : item.author))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(dateText)
                    if !deviceText.isEmpty {
                        Text("·")
                        Text(deviceText)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                item.platform.brandIcon(10)
                Text("编辑精选").font(.system(size: 9.5, weight: .medium))
            }
            .foregroundStyle(item.platform.tint)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(item.platform.tint.opacity(0.12)))
        }
        .padding(.bottom, 14)
    }

    private var titleView: some View {
        Text(post?.title ?? item.title)
            .font(.system(size: 20, weight: .bold))
            .lineSpacing(5)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 14)
    }

    // MARK: 正文

    @ViewBuilder
    private var bodyBlocks: some View {
        let blocks = resolvedBlocks
        if blocks.isEmpty {
            Text("这篇帖子没有可读的正文，点下方「原文」到酷安查看。")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .padding(.vertical, 20)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .text(let s):
                        Text(s)
                            .font(.system(size: 15))
                            .lineSpacing(8)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 14)

                    case .caption(let s):
                        Text(s)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.top, -4)
                            .padding(.bottom, 14)

                    case .image(let raw):
                        if let url = URL(string: raw) {
                            ArticleImage(url: url, maxWidth: columnWidth)
                                .onTapGesture { zoomURL = url }
                                .help("点开看大图")
                                .padding(.bottom, 14)
                        }
                    }
                }
            }
        }
    }

    /// 互动数（赞 / 回复 / 收藏）+ 抓取失败说明，放在正文末尾，和网页一致。
    private var statsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Palette.hairline).frame(height: 1)
                .padding(.top, 6)

            HStack(spacing: 14) {
                stat("hand.thumbsup", post?.likes ?? item.likes)
                stat("bubble.left", post?.replies)
                stat("star", post?.favorites)
                Spacer(minLength: 6)
                if loading {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("正在读取全文…").font(.system(size: 9.5))
                    }
                    .foregroundStyle(.tertiary)
                }
            }

            if !note.isEmpty {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func stat(_ symbol: String, _ value: String?) -> some View {
        if let value, !value.isEmpty, value != "0" {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9))
                Text(value).font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
        }
    }

    // MARK: 底部工具条

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Text("酷安 · 帖子正文来自网页版")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Spacer(minLength: 6)

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.link, forType: .string)
            } label: {
                HStack(spacing: 4) {
                    Icon.copy.body(size: 9.5)
                    Text("复制链接").font(.system(size: 9.5))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Button {
                SafeOpen.open(item.link)
            } label: {
                HStack(spacing: 4) {
                    Icon.external.body(size: 9.5)
                    Text("原文 / 评论").font(.system(size: 9.5))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: 数据

    private var dateText: String {
        if let p = post, !p.date.isEmpty { return p.date }
        if let d = Date.fromISO(item.publishedAt) { return d.shortDate }
        return ""
    }

    private var deviceText: String { post?.device ?? item.device ?? "" }

    /// 详情页拿到了就用它的块；还没有（或失败）就把列表里的摘要按段切开顶上。
    private var resolvedBlocks: [CoolapkBlock] {
        if let p = post, !p.blocks.isEmpty { return p.blocks }
        var out: [CoolapkBlock] = item.summary
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { CoolapkBlock.text($0) }
        out.append(contentsOf: item.gallery.compactMap { CoolapkBlock.image($0) })
        return out
    }

    private func load() async {
        // 编辑器精选的 id 就是 feed id。
        let feedId = item.id.hasPrefix("coolapk-") ? String(item.id.dropFirst(8)) : item.id
        loading = true
        defer { loading = false }
        do {
            post = try await CoolapkEditor.article(id: feedId)
            note = ""
        } catch {
            note = "全文没读下来（\(FeedsStore.humanize(error))），先看摘要。"
        }
    }
}

/// 酷安圆形头像：带 Referer 拉取，失败时用名字首字占位。
private struct ArticleAvatar: View {
    let url: String?
    let fallback: String
    var size: CGFloat = 36

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Circle().fill(FeedPlatform.coolapk.tint.opacity(0.16))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Text(String(fallback.prefix(1)))
                    .font(.system(size: size * 0.4, weight: .medium))
                    .foregroundStyle(FeedPlatform.coolapk.tint)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard let raw = url, let u = URL(string: raw) else { return }
            var req = URLRequest(url: u)
            req.timeoutInterval = 12
            req.setValue("https://www.coolapk.com/", forHTTPHeaderField: "Referer")
            req.setValue(FeedCache.browserUA, forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await URLSession.shared.data(for: req) {
                image = NSImage(data: data)
            }
        }
    }
}

/// 帖子内嵌图：按原比例展示（不裁剪），加载失败给出提示。
private struct ArticleImage: View {
    let url: URL
    let maxWidth: CGFloat

    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: maxWidth)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            } else if failed {
                HStack(spacing: 6) {
                    Icon.photo.body(size: 13)
                    Text("图片加载失败").font(.system(size: 10.5))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: maxWidth)
                .frame(height: 90)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.05)))
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .frame(maxWidth: maxWidth)
                    .frame(height: 140)
                    .overlay(ProgressView().controlSize(.small))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: url) {
            image = nil
            failed = false
            await load()
        }
    }

    private func load() async {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("https://www.coolapk.com/editorChoice", forHTTPHeaderField: "Referer")
        req.setValue(FeedCache.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let img = NSImage(data: data) else {
            failed = true
            return
        }
        image = img
    }
}

// MARK: - 外链降级

private struct ReaderExternalPane: View {
    let url: URL
    let reason: String
    let cover: String?
    let title: String

    var body: some View {
        VStack(spacing: 14) {
            if let cover, let u = FeedURL.url(cover) {
                FillCover(url: u)
                    .frame(maxWidth: 260, maxHeight: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            }

            Text(reason)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)

            Button {
                SafeOpen.open(url)
            } label: {
                HStack(spacing: 5) {
                    Icon.external.body(size: 11)
                    Text("在浏览器打开").font(.system(size: 11.5))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(Palette.accent.opacity(0.14)))
                .foregroundStyle(Palette.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.015))
    }
}

// MARK: - 小红书笔记页：只留内容

/// 小红书笔记页的「纯净阅读」脚本。
///
/// 笔记页自带整套社区 UI：右侧/底部评论区、点赞收藏分享、关注、底部输入框。
/// 阅读器只负责「看内容」，这些交互一律隐藏。做法是两条线索并用：
/// 1. 类名：评论 / engage / interact / like-wrapper 这些容器直接 CSS 隐藏；
/// 2. 文案：扫描短文本节点，命中「评论 / 点赞 / 收藏 / 分享 / 说点什么」等再隐藏。
///    页面改版换了类名时这条还能兜住，比纯选择器稳。
enum XhsClean {
    static let script = #"""
    (function(){
      if (window.__wbXhsClean) { return; }
      window.__wbXhsClean = true;

      var css = [
        '.comments-container', '.comment-container', '.comment-list', '.comment-item',
        '.interact-container', '.engage-bar', '.side-bar', '.bottom-container',
        '.note-bottom', '.comment-input', '.input-box', '.publish-comment',
        '.like-wrapper', '.collect-wrapper', '.share-wrapper', '.follow-btn',
        '[class*="engage"]', '[class*="interact"]', '[class*="comments-"]',
        '[class*="like-wrapper"]', '[class*="collect-wrapper"]', '[class*="share-wrapper"]',
        '[class*="bottom-bar"]'
      ].join(',') + '{ display: none !important; }'
        + 'html, body { overflow-x: hidden !important; }';

      var style = document.createElement('style');
      style.id = 'wb-xhs-clean';
      style.textContent = css;
      (document.head || document.documentElement).appendChild(style);

      var WORDS = { '评论': 1, '点赞': 1, '收藏': 1, '分享': 1, '说点什么': 1,
                    '发送': 1, '关注': 1, '已关注': 1, '举报': 1 };

      function hide(el) {
        if (!el || el.__wbHidden) { return; }
        el.__wbHidden = true;
        el.setAttribute('data-wb-hidden', '1');
        el.style.setProperty('display', 'none', 'important');
      }

      // 只认「短文案叶子节点」：整段正文里出现「点赞」不会误伤。
      function sweep() {
        try {
          var nodes = document.querySelectorAll('button, a, span, div, p');
          for (var i = 0; i < nodes.length; i++) {
            var el = nodes[i];
            if (el.__wbHidden || el.children.length > 2) { continue; }
            var t = (el.innerText || '').trim();
            if (!t || t.length > 6) { continue; }
            if (WORDS[t]) { hide(el); }
          }
        } catch (e) {}
      }

      // 供「显示完整页面」用：撤掉注入的样式与内联隐藏。
      window.__wbContentOnly = function(off) {
        var st = document.getElementById('wb-xhs-clean');
        if (st) { st.disabled = off; }
        var list = document.querySelectorAll('[data-wb-hidden]');
        for (var i = 0; i < list.length; i++) {
          var el = list[i];
          if (off) {
            el.style.removeProperty('display');
            el.removeAttribute('data-wb-hidden');
            el.__wbHidden = false;
          }
        }
        if (!off) { sweep(); }
      };

      sweep();
      var n = 0;
      var timer = setInterval(function(){ sweep(); if (++n > 24) { clearInterval(timer); } }, 500);
      document.addEventListener('DOMContentLoaded', sweep);
      window.addEventListener('load', sweep);
    })();
    """#
}
