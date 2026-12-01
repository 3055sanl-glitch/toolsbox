import SwiftUI
import AppKit
import AVFoundation

// MARK: - 播放源

/// 一路可播放的地址：普通直链只有 `video`；B 站 DASH 是「视频轨 + 音频轨」两条。
struct VideoSource: Equatable {
    var video: URL
    /// 音轨候选（按优先级排序）。B 站会把音轨撒在不同 CDN 主机上，其中
    /// mcdn 代理节点证书非法，AVFoundation 握手直接失败 —— 所以要带候选逐个探测。
    var audio: [URL]
    var referer: String?
    var label: String?

    init(video: URL, audio: [URL] = [], referer: String? = nil, label: String? = nil) {
        self.video = video
        self.audio = audio
        self.referer = referer
        self.label = label
    }
}

/// 一个可选画质。
struct BiliQuality: Identifiable, Hashable {
    var qn: Int
    var label: String
    var video: URL
    var audio: [URL]
    /// 首选编码（avc1 / hev1 / av01），用于把默认画质选在兼容性最好的档位。
    var codec: String

    var id: Int { qn }
}

/// 解析结果：画质列表 + 兜底的 mp4 线路。
struct BiliSource {
    var bvid: String
    var title: String
    var qualities: [BiliQuality]
    /// DASH 里没有可用轨时（未登录 / 老视频），退回 html5 的 mp4 直链。
    var mp4Fallback: URL?
    var defaultQN: Int

    var defaultQuality: BiliQuality? {
        qualities.first { $0.qn == defaultQN } ?? qualities.first
    }
}

// MARK: - B 站播放地址

enum BilibiliPlay {
    private static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    static func bvid(in link: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "(BV[A-Za-z0-9]{10})"),
              let m = re.firstMatch(in: link, range: NSRange(link.startIndex..., in: link)),
              let r = Range(m.range(at: 1), in: link) else { return nil }
        return String(link[r])
    }

    /// 取 cid + 画质列表。DASH 优先（有 1080P/4K），拿不到再退 html5 mp4。
    static func resolve(bvid: String) async throws -> BiliSource {
        guard let view = await get("https://api.bilibili.com/x/web-interface/view?bvid=\(bvid)"),
              let vdata = view["data"] as? [String: Any],
              let cid = vdata["cid"] as? Int else {
            throw BilibiliError.api("取不到这个视频的信息")
        }
        let title = (vdata["title"] as? String) ?? ""

        // DASH：fnval=4048 打开 dash + 4K + 杜比，登录后才有 1080P 以上。
        var qualities: [BiliQuality] = []
        var defaultQN = 64
        if let play = await get("https://api.bilibili.com/x/player/playurl?bvid=\(bvid)&cid=\(cid)"
                                + "&fnval=4048&fnver=0&fourk=1&qn=127"),
           let pdata = play["data"] as? [String: Any],
           let dash = pdata["dash"] as? [String: Any] {
            let videos = dash["video"] as? [[String: Any]] ?? []
            let audios = dash["audio"] as? [[String: Any]] ?? []

            // 音轨候选：正规节点优先，其次按码率高到低；主机去重最多带 3 条探测候选。
            let audioCandidates = Self.rankAudio(audios)

            var labels: [Int: String] = [:]
            for f in (pdata["support_formats"] as? [[String: Any]]) ?? [] {
                if let q = f["quality"] as? Int, let d = f["new_description"] as? String {
                    labels[q] = cleanLabel(d)
                }
            }
            if let q = pdata["quality"] as? Int { defaultQN = q }

            // 同一 qn 可能给 avc1 / hvc1 / av01 三种编码，落在不同 CDN 主机。
            // 排序规则：avc1 兼容性最好（Intel 无 AV1 解码器，选错就绿屏）；
            // 同编码里正规 bilivideo 主机优先（mcdn 代理节点证书非法）。
            for qn in Set(videos.compactMap { $0["id"] as? Int }).sorted(by: >) {
                let sameQN = videos.filter { ($0["id"] as? Int) == qn }
                let pick = sameQN.min { a, b in
                    let ra = (Self.codecRank(a), Self.hostRank(a))
                    let rb = (Self.codecRank(b), Self.hostRank(b))
                    return (ra.0, ra.1) < (rb.0, rb.1)
                }
                guard let pick, let vURL = url(in: pick) else { continue }
                let codec = (pick["codecs"] as? String) ?? ""
                qualities.append(BiliQuality(qn: qn,
                                            label: labels[qn] ?? "\(pick["height"] as? Int ?? 0)P",
                                            video: vURL,
                                            audio: audioCandidates,
                                            codec: codec))
            }

            // 默认画质选「有 avc1 的最高档」：av01 / 部分 hev1 在 Intel 机器上解不出画面（绿屏）。
            if let best = qualities.filter({ $0.codec.hasPrefix("avc1") }).map(\.qn).max() {
                defaultQN = best
            } else if let best = qualities.map(\.qn).max() {
                defaultQN = best
            }
        }

        // mp4 兜底：html5 平台最高 720P，但一定能播。
        var mp4: URL?
        if let play = await get("https://api.bilibili.com/x/player/playurl?bvid=\(bvid)&cid=\(cid)"
                                + "&fnval=0&platform=html5&high_quality=1&qn=80"),
           let pdata = play["data"] as? [String: Any],
           let durl = pdata["durl"] as? [[String: Any]],
           let raw = durl.first?["url"] as? String {
            mp4 = URL(string: raw)
        }

        if qualities.isEmpty, let mp4 {
            qualities = [BiliQuality(qn: 64, label: "720P 高清", video: mp4, audio: [], codec: "avc1")]
            defaultQN = 64
        }
        guard !qualities.isEmpty else { throw BilibiliError.api("这个视频没有可用的播放地址") }

        return BiliSource(bvid: bvid,
                          title: title,
                          qualities: qualities,
                          mp4Fallback: mp4,
                          defaultQN: qualities.contains { $0.qn == defaultQN } ? defaultQN : qualities[0].qn)
    }

    private static func url(in obj: [String: Any]) -> URL? {
        let list = (obj["baseUrl"] as? String).map { [$0] }
            ?? (obj["base_url"] as? String).map { [$0] }
            ?? (obj["url_list"] as? [String])
            ?? []
        guard let first = list.first, !first.isEmpty else { return nil }
        return URL(string: first)
    }

    /// CDN 主机分级。0 = 正规 bilivideo 节点；1 = mcdn 代理 / 二级域名节点（证书经常非法，
    /// AVFoundation TLS 握手直接失败，实测音频轨全落在这些节点上会整条丢声）。
    private static func hostRank(_ obj: [String: Any]) -> Int {
        guard let host = url(in: obj)?.host?.lowercased() else { return 2 }
        if host.contains("mcdn") || host.contains("mountaintoys") || host.contains("xycdn") { return 1 }
        return 0
    }

    /// 编码分级。0 = avc1（所有 Mac 都能解）；1 = hev1/hvc1（软件解码可用）；
    /// 2 = av01（Intel Mac 没有 AV1 解码器，AVPlayer 会解出绿屏花屏）。
    private static func codecRank(_ obj: [String: Any]) -> Int {
        let c = (obj["codecs"] as? String) ?? ""
        if c.hasPrefix("avc1") { return 0 }
        if c.hasPrefix("hev1") || c.hasPrefix("hvc1") { return 1 }
        return 2
    }

    /// 音轨候选排序：正规主机优先、码率其次；主机去重，最多 3 条。
    private static func rankAudio(_ audios: [[String: Any]]) -> [URL] {
        var seen = Set<String>()
        var out: [URL] = []
        for a in audios.sorted(by: { (hostRank($0), -($0["bandwidth"] as? Int ?? 0))
                                     < (hostRank($1), -($1["bandwidth"] as? Int ?? 0)) }) {
            guard let u = url(in: a) else { continue }
            let host = u.host ?? ""
            guard !seen.contains(host) else { continue }
            seen.insert(host)
            out.append(u)
            if out.count == 3 { break }
        }
        return out
    }

    /// 「高清 1080P」「480P 标清」这类系统文案换成更顺口的写法：
    /// 去掉与分辨率重复的品质词，保留 60帧 / HDR / 杜比这类有信息量的后缀。
    private static func cleanLabel(_ raw: String) -> String {
        let redundant: Set<String> = ["高清", "超清", "准高清", "标清", "流畅", "超高清"]
        let kept = raw.split(separator: " ")
            .map(String.init)
            .filter { !redundant.contains($0) }
        let joined = kept.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? raw : joined
    }

    /// 取 B 站 cookie：优先用抓取层的线程安全镜像；镜像还没建好（比如启动即解析）时
    /// 现从 `LoginStore` 取一次 —— 少了 SESSDATA 只能拿到 480P。
    private static func cookieHeader() async -> String? {
        if let mirror = CookieBox.shared.get(.bilibili), !mirror.isEmpty { return mirror }
        let live = await MainActor.run { LoginStore.shared.cookieHeader(for: .bilibili) }
        if let live, !live.isEmpty {
            CookieBox.shared.set(live, for: .bilibili)
            return live
        }
        return nil
    }

    private static func get(_ urlString: String) async -> [String: Any]? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        if let cookie = await cookieHeader() {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }
}

// MARK: - 播放器控制

/// 播放器状态收在一个 ObservableObject 里：定时回调改 State 容易踩 SwiftUI 更新时序问题。
final class VideoController: ObservableObject {
    let player = AVPlayer()

    @Published var playing = false
    @Published var muted = false
    @Published var volume: Float = 1
    @Published var rate: Float = 1
    @Published var progress: Double = 0
    @Published var duration: Double = 0
    @Published var failed = false
    /// 当前正在播的线路名（画质 / 兜底说明）。
    @Published var currentLabel = ""
    /// 视频宽高比（宽/高）。阅读器拿它给播放面按原片比例留位，
    /// 竖屏视频就给竖屏的框，横屏给横屏的框 —— 不裁剪、不留多余的无效黑边。
    @Published var aspect: CGFloat?

    private var timeToken: Any?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var rateObserver: NSObjectProtocol?
    private(set) var isScrubbing = false

    /// 载入一路播放源；DASH 的「视频 + 音频」会合成一条组合轨。
    func load(_ source: VideoSource, startAt: Double = 0) {
        currentLabel = source.label ?? ""
        failed = false

        Task { @MainActor in
            guard let made = await Self.makeItem(source) else {
                // 组合轨失败（fMP4 不兼容等）—— 交给调用方换兜底线路。
                self.failed = true
                return
            }
            self.aspect = made.aspect
            self.player.replaceCurrentItem(with: made.item)
            self.player.isMuted = self.muted
            self.player.volume = self.volume
            if startAt > 0 {
                _ = await self.player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600))
            }
            self.player.rate = self.rate
            self.playing = true
            if let d = try? await made.item.asset.load(.duration) {
                let secs = CMTimeGetSeconds(d)
                if secs.isFinite, secs > 0 { self.duration = secs }
            }
            self.observe(made.item)
        }
    }

    /// 返回播放条目 + 视频宽高比（用于按原片比例适配显示区）。
    private static func makeItem(_ source: VideoSource) async -> (item: AVPlayerItem, aspect: CGFloat?)? {
        var headers: [String: String] = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15"
        ]
        if let referer = source.referer { headers["Referer"] = referer }
        let options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]

        let videoAsset = AVURLAsset(url: source.video, options: options)
        // 视频轨先探测：加载失败（TLS / 403）直接交给调用方切兜底线路，别拿坏数据硬解。
        guard let vTrack = (try? await videoAsset.loadTracks(withMediaType: .video))?.first else {
            fputs("[播放诊断] 视频轨加载失败 host=\(source.video.host ?? "?")\n", stderr)
            return nil
        }
        let natSize = (try? await vTrack.load(.naturalSize)) ?? .zero
        let natTransform = (try? await vTrack.load(.preferredTransform)) ?? .identity
        let natDescs = (try? await vTrack.load(.formatDescriptions)) ?? []
        let codec: FourCharCode = natDescs.first.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0
        let codecBytes = [UInt8((codec >> 24) & 0xFF), UInt8((codec >> 16) & 0xFF),
                          UInt8((codec >> 8) & 0xFF), UInt8(codec & 0xFF)]
        fputs("[播放诊断] host=\(source.video.host ?? "?") size=\(natSize) transform=\(natTransform) "
            + "codec=\(String(bytes: codecBytes, encoding: .ascii) ?? "?") audioCandidates=\(source.audio.count)\n", stderr)
        let aspect = await Self.naturalAspect(track: vTrack)
        guard !source.audio.isEmpty else {
            return (AVPlayerItem(asset: videoAsset), aspect)
        }

        // DASH：把视频轨和音频轨塞进一条组合轨，AVPlayer 才能同时出画出声。
        // 音轨候选逐个探测 —— mcdn 节点证书非法，loadTracks 会 TLS 失败，换下一条。
        let vDur = (try? await videoAsset.load(.duration)) ?? .zero
        for audioURL in source.audio {
            let audioAsset = AVURLAsset(url: audioURL, options: options)
            guard let aTrack = (try? await audioAsset.loadTracks(withMediaType: .audio))?.first,
                  let aDur = try? await audioAsset.load(.duration) else { continue }
            let composition = AVMutableComposition()
            do {
                if let target = composition.addMutableTrack(withMediaType: .video,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try target.insertTimeRange(CMTimeRange(start: .zero, duration: vDur), of: vTrack, at: .zero)
                }
                let len = CMTimeGetSeconds(aDur) > CMTimeGetSeconds(vDur) ? vDur : aDur
                if let target = composition.addMutableTrack(withMediaType: .audio,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try target.insertTimeRange(CMTimeRange(start: .zero, duration: len), of: aTrack, at: .zero)
                }
                return (AVPlayerItem(asset: composition), aspect)
            } catch {
                continue
            }
        }
        // 所有音轨候选都失败：退回纯视频轨（无声但能看），别整条断掉。
        return (AVPlayerItem(asset: videoAsset), aspect)
    }

    /// 从已加载的视频轨读原始尺寸（含旋转矩阵），折算成宽高比。读不到返回 nil（退回「填满容器」）。
    private static func naturalAspect(track: AVAssetTrack) async -> CGFloat? {
        guard let size = try? await track.load(.naturalSize) else { return nil }
        let transform = (try? await track.load(.preferredTransform)) ?? .identity
        let final = size.applying(transform)
        guard final.width > 1, final.height > 1 else { return nil }
        return final.width / final.height
    }

    private func observe(_ item: AVPlayerItem) {
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            guard let self else { return }
            Task { @MainActor in
                if it.status == .failed { self.failed = true }
            }
        }

        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.failed = true }
        }

        if let rateObserver { NotificationCenter.default.removeObserver(rateObserver) }
        rateObserver = NotificationCenter.default.addObserver(
            forName: AVPlayer.rateDidChangeNotification,
            object: player, queue: .main
        ) { [weak self] _ in
            let r = self?.player.rate ?? 0
            Task { @MainActor in self?.playing = r != 0 }
        }

        if let timeToken { player.removeTimeObserver(timeToken) }
        timeToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] t in
            Task { @MainActor in
                guard let self, !self.isScrubbing, t.seconds.isFinite else { return }
                self.progress = t.seconds
            }
        }
    }

    func togglePlay() {
        if playing { player.pause() } else { player.rate = rate }
        playing.toggle()
    }

    func setVolume(_ v: Float) {
        volume = v
        player.volume = v
        if v > 0 { muted = false; player.isMuted = false }
        if v == 0 { muted = true; player.isMuted = true }
    }

    func toggleMute() {
        muted.toggle()
        player.isMuted = muted
        player.volume = muted ? 0 : volume
    }

    func seekStarting() {
        isScrubbing = true
        player.pause()
    }

    /// 拖动中允许 0.3s 容差：每帧都做精确 seek 会把主线程和解码器拖住，拖动反而卡。
    func seekMoving(to secs: Double) {
        let t = CMTime(seconds: secs, preferredTimescale: 600)
        let slack = CMTime(seconds: 0.3, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: slack, toleranceAfter: slack)
    }

    /// 松手时再对齐一次精确位置，然后恢复原来的播放状态。
    func seekEnded() {
        isScrubbing = false
        let target = progress
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                if self.playing { self.player.rate = self.rate }
            }
        }
    }

    func teardown() {
        if let timeToken { player.removeTimeObserver(timeToken) }
        timeToken = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let rateObserver { NotificationCenter.default.removeObserver(rateObserver) }
        if let statusObserver { statusObserver.invalidate() }
        endObserver = nil
        rateObserver = nil
        statusObserver = nil
        player.pause()
    }
}

// MARK: - AVPlayerLayer 承载视图
// 不用 AVKit 的 VideoPlayer：命令行 SwiftPM 构建缺 _AVKit_SwiftUI 的元数据覆盖，
// 运行到 getSuperclassMetadata 直接 abort（SIGABRT，栈顶 _AVKit_SwiftUI）。

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    final class Surface: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            playerLayer.videoGravity = .resizeAspect
            playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        v.playerLayer.player = player
        return v
    }

    func updateNSView(_ nsView: Surface, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }
}

// MARK: - 全屏播放窗口

/// 无边框窗口默认 `canBecomeKey == false`，那样 Esc 与点击都收不到，必须放开。
private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 阅读器是个 sheet，直接进系统全屏很别扭；这里开一个无边框窗口铺满屏幕，
/// 复用同一个 AVPlayer 与控件，Esc 或左上角按钮退出。
@MainActor
final class FullScreenPlayer {
    static let shared = FullScreenPlayer()
    private var window: NSWindow?
    /// 窗口级 Esc 监听：`.onExitCommand` 依赖 SwiftUI 响应链，视频拿到焦点时
    /// keyDown 会被 AVPlayer 的 NSView 吞掉，Esc 就「失灵」。本地监听兜底，
    /// 只在全屏窗口是 key window 时拦截，关窗即注销。
    private var escMonitor: Any?

    func show(ctl: VideoController, title: String, onClose: @escaping () -> Void = {}) {
        close()
        guard let screen = NSScreen.main else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 /* Esc */ else { return event }
            guard let win = self.window, win.isKeyWindow else { return event }
            self.close()
            onClose()
            return nil
        }
        let win = KeyableWindow(contentRect: screen.frame,
                                styleMask: [.borderless],
                                backing: .buffered,
                                defer: false)
        win.level = .mainMenu + 1
        win.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
        win.backgroundColor = .black
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: FullScreenVideoView(ctl: ctl, title: title) { [weak self] in
            self?.close()
            onClose()
        })
        win.makeKeyAndOrderFront(nil)
        window = win
    }

    func close() {
        if let monitor = escMonitor {
            NSEvent.removeMonitor(monitor)
            escMonitor = nil
        }
        window?.orderOut(nil)
        window = nil
    }
}

private struct FullScreenVideoView: View {
    @ObservedObject var ctl: VideoController
    let title: String
    let onExit: () -> Void

    @State private var showControls = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: ctl.player)
                .ignoresSafeArea()
                .onTapGesture { withAnimation(Motion.soft) { showControls.toggle() } }

            if showControls {
                VStack {
                    HStack(spacing: 10) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                        Spacer()
                        Text("Esc 退出全屏")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.4))
                        Button(action: onExit) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 18)

                    Spacer()

                    VideoControlBar(ctl: ctl, onFullscreen: nil, onDark: true)
                        .padding(.horizontal, 22)
                        .padding(.bottom, 22)
                }
                .transition(.opacity)
            }
        }
        .environment(\.colorScheme, .dark)
        .onExitCommand(perform: onExit)
    }
}

// MARK: - 播放器控件条

/// 视频控件条：进度 + 播放 + 音量 + 倍速 + 画质 + 全屏。浅色/深色两种底都用它。
struct VideoControlBar: View {
    @ObservedObject var ctl: VideoController
    /// nil 表示当前就在全屏窗口里，不再显示全屏按钮。
    var onFullscreen: (() -> Void)?
    var onDark = false
    /// 画质列表（只有 B 站有）。
    var qualities: [BiliQuality] = []
    var currentQN: Int = 0
    var onPickQuality: ((BiliQuality) -> Void)?

    private var fg: Color { onDark ? .white : .primary }
    private var dim: Color { onDark ? .white.opacity(0.55) : .secondary }

    var body: some View {
        VStack(spacing: 6) {
            progressRow
            toolRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            if onDark {
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            } else {
                // 卡片内的控件条：实心铺底（不叠在视频上），视频不会透出来，浅色/深色都读得清。
                Rectangle().fill(Color(nsColor: .windowBackgroundColor))
            }
        }
    }

    private var progressRow: some View {
        HStack(spacing: 9) {
            Button(action: ctl.togglePlay) {
                Image(systemName: ctl.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(onDark ? .white : Color.primary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(onDark ? .black.opacity(0.42) : Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help(ctl.playing ? "暂停" : "播放")

            Text(mmss(ctl.progress))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(dim)
                .frame(width: 34, alignment: .trailing)
                .monospacedDigit()
                .fixedSize()
                .layoutPriority(1)

            Slider(
                value: Binding(
                    get: { min(ctl.progress, max(ctl.duration, 0.1)) },
                    set: { v in
                        ctl.progress = v
                        ctl.seekMoving(to: v)
                    }
                ),
                in: 0...max(ctl.duration, 0.1),
                onEditingChanged: { editing in
                    if editing { ctl.seekStarting() } else { ctl.seekEnded() }
                }
            )
            .controlSize(.mini)
            .tint(onDark ? .white : Palette.accent)
            .disabled(ctl.duration <= 0)
            .help("拖动调整播放进度")

            Text(mmss(ctl.duration))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(dim)
                .frame(width: 34, alignment: .leading)
                .monospacedDigit()
                .fixedSize()
                .layoutPriority(1)
        }
    }

    private var toolRow: some View {
        // 窄窗口（阅读器侧栏占掉宽度）时自动降级：先去掉来源说明，再收起「倍速」字样，
        // 保证进度、音量、倍速、画质、全屏这些真控件一个都不被挤出去。
        ViewThatFits(in: .horizontal) {
            toolRowContent(showLabel: true, showRateTitle: true)
            toolRowContent(showLabel: false, showRateTitle: true)
            toolRowContent(showLabel: false, showRateTitle: false)
        }
    }

    private func toolRowContent(showLabel: Bool, showRateTitle: Bool) -> some View {
        HStack(spacing: 10) {
            Button(action: ctl.toggleMute) {
                Image(systemName: ctl.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(ctl.muted ? Palette.accent : dim)
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            .help(ctl.muted ? "取消静音" : "静音")

            Slider(value: Binding(get: { Double(ctl.muted ? 0 : ctl.volume) },
                                  set: { ctl.setVolume(Float($0)) }),
                   in: 0...1)
                .frame(width: 70)
                .controlSize(.mini)
                .tint(onDark ? .white : Palette.accent)
                .help("音量")

            Divider().frame(height: 12)

            HStack(spacing: 4) {
                if showRateTitle {
                    Text("倍速").font(.system(size: 9.5)).foregroundStyle(dim)
                }
                ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { r in
                    Button {
                        ctl.rate = Float(r)
                        if ctl.playing { ctl.player.rate = Float(r) }
                    } label: {
                        Text(r == 1.0 ? "1×" : String(format: "%.1f×", r))
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .foregroundStyle(ctl.rate == Float(r) ? Palette.accent : dim)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(ctl.rate == Float(r) ? Palette.accent.opacity(0.12) : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(String(format: "%.1f", r)) 倍速")
                }
            }
            .fixedSize()

            if !qualities.isEmpty, let onPickQuality {
                Divider().frame(height: 12)
                qualityMenu(onPickQuality)
            }

            Spacer(minLength: 6)

            if showLabel, !ctl.currentLabel.isEmpty {
                Text(ctl.currentLabel)
                    .font(.system(size: 9))
                    .foregroundStyle(dim.opacity(0.8))
                    .lineLimit(1)
                    .layoutPriority(-1)
            }

            if let onFullscreen {
                Button(action: onFullscreen) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(fg.opacity(0.85))
                        .frame(width: 24, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("全屏播放")
            }
        }
    }

    private func qualityMenu(_ pick: @escaping (BiliQuality) -> Void) -> some View {
        Menu {
            ForEach(qualities) { q in
                Button {
                    pick(q)
                } label: {
                    if q.qn == currentQN {
                        Label(q.label, systemImage: "checkmark")
                    } else {
                        Text(q.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(qualities.first { $0.qn == currentQN }?.label ?? "画质")
                    .font(.system(size: 9.5, weight: .medium))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 7))
            }
            .foregroundStyle(fg.opacity(0.85))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("选择画质")
    }

    private func mmss(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
