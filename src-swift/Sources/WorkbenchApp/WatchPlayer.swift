import SwiftUI
import AVKit
import AppKit

// MARK: - 画质档位
//
// AVPlayer 对 HLS（.m3u8）支持「按带宽/分辨率挑码率」，对单文件 mp4 无档可切。
// 所以这里不假装能切：`supportsQuality` 只在 HLS 片源时为真，菜单才可用，
// 其余情况明确写「当前片源单码率」，避免出现点了没反应的假开关。

enum WatchQuality: String, CaseIterable, Identifiable {
    case auto, p1080, p720, p480

    var id: String { rawValue }

    var short: String {
        switch self {
        case .auto: return "自动"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p480: return "480p"
        }
    }

    var label: String {
        switch self {
        case .auto: return "自动（按带宽选）"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p480: return "480p"
        }
    }

    var maxResolution: CGSize? {
        switch self {
        case .auto: return nil
        case .p1080: return CGSize(width: 1920, height: 1080)
        case .p720: return CGSize(width: 1280, height: 720)
        case .p480: return CGSize(width: 854, height: 480)
        }
    }

    /// 峰值码率上限（bps）；0 表示不限制。
    var peakBitRate: Double {
        switch self {
        case .auto: return 0
        case .p1080: return 6_000_000
        case .p720: return 3_000_000
        case .p480: return 1_200_000
        }
    }
}

enum WatchRate: Double, CaseIterable, Identifiable {
    case half = 0.5, threeQuarter = 0.75, normal = 1.0, fast = 1.25, faster = 1.5, double = 2.0

    var id: Double { rawValue }
    var label: String {
        rawValue == 1 ? "1×" : (rawValue == floor(rawValue) ? "\(Int(rawValue))×" : "\(rawValue)×")
    }

    static func nearest(_ v: Double) -> WatchRate {
        allCases.min { abs($0.rawValue - v) < abs($1.rawValue - v) } ?? .normal
    }
}

// MARK: - 播放器
//
// 只负责「一个 AVPlayer + 它的可观测量」。房间同步、UI、上报都在外面，
// 这样播放器可以在别处（比如以后的全屏页）单独复用。

@MainActor
final class WatchPlayer: ObservableObject {
    let player = AVPlayer()

    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    /// 已缓冲到的位置（秒），进度条上画在已播后面那一层。
    @Published private(set) var buffered: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var loading = false
    @Published private(set) var failed = ""
    @Published private(set) var quality: WatchQuality = .auto
    @Published private(set) var rate: WatchRate = .normal
    /// 片源是否支持多档画质（HLS）。
    @Published private(set) var supportsQuality = false
    /// 播完一次自增，页面据此把「暂停」同步给房间。
    @Published private(set) var endedTick = 0

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var loadedURL = ""
    private var didReportFailure = false

    init() {
        player.actionAtItemEnd = .pause
        player.allowsExternalPlayback = false
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.4, preferredTimescale: 600),
                                                      queue: .main) { [weak self] t in
            self?.tick(t)
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                             object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isPlaying = false
            self.endedTick += 1
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    private func tick(_ t: CMTime) {
        currentTime = t.seconds.isFinite ? max(0, t.seconds) : 0
        isPlaying = player.rate != 0
        if let item = player.currentItem {
            let d = item.duration.seconds
            if d.isFinite, d > 0 { duration = d }
            buffered = Self.bufferedEnd(item)
            // 拉流失败时给一句人话，而不是永远转圈。
            if item.status == .failed, !didReportFailure {
                didReportFailure = true
                loading = false
                let reason = item.error?.localizedDescription ?? "片源无法播放"
                failed = "拉流失败：\(reason)"
            } else if item.status == .readyToPlay {
                loading = false
            }
        } else {
            buffered = 0
        }
    }

    private static func bufferedEnd(_ item: AVPlayerItem) -> Double {
        item.loadedTimeRanges
            .compactMap { $0.timeRangeValue }
            .map { $0.start.seconds + $0.duration.seconds }
            .filter { $0.isFinite }
            .max() ?? 0
    }

    // MARK: 装载

    /// 换片源。同一个地址重复调用直接忽略（房间每收到一条同步帧都会调它）。
    func load(_ urlString: String, quality: WatchQuality = .auto) {
        guard urlString != loadedURL else { return }
        self.quality = quality
        replace(url: urlString, position: 0, autoplay: false)
    }

    private func replace(url urlString: String, position: Double, autoplay: Bool) {
        loadedURL = urlString
        didReportFailure = false
        failed = ""
        guard let url = URL(string: urlString) else {
            failed = "视频地址不合法"
            return
        }
        let lower = urlString.lowercased()
        supportsQuality = lower.contains(".m3u8") || lower.contains("format=m3u8")

        let item = AVPlayerItem(url: url)
        if let res = quality.maxResolution {
            item.preferredMaximumResolution = res
        }
        item.preferredPeakBitRate = quality.peakBitRate

        loading = true
        player.replaceCurrentItem(with: item)
        duration = 0
        buffered = 0
        currentTime = 0
        isPlaying = false

        if position > 0 {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if autoplay {
            player.playImmediately(atRate: Float(rate.rawValue))
            isPlaying = true
        }
    }

    /// 切画质：记住位置与播放态，重建 item（AVPlayer 的画质偏好只能在 item 上设）。
    func setQuality(_ q: WatchQuality) {
        guard q != quality, !loadedURL.isEmpty, supportsQuality else { return }
        let keepTime = currentTime
        let wasPlaying = player.rate != 0
        quality = q
        replace(url: loadedURL, position: keepTime, autoplay: wasPlaying)
    }

    // MARK: 播放控制

    func setPlaying(_ play: Bool) {
        if play {
            player.playImmediately(atRate: Float(rate.rawValue))
        } else {
            player.pause()
        }
        isPlaying = play
    }

    /// 倍速：正在播就立刻按新速率播；暂停时只记住，下次开播生效。
    func setRate(_ r: WatchRate) {
        rate = r
        if player.rate != 0 {
            player.rate = Float(r.rawValue)
            isPlaying = true
        }
    }

    func seek(to seconds: Double) {
        let target = max(0, min(seconds, duration > 0 ? duration : seconds))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
    }

    func seek(by delta: Double) {
        seek(to: currentTime + delta)
    }

    func toggle() -> Bool {
        let next = player.rate == 0
        setPlaying(next)
        return next
    }

    /// 跟随房间状态：位置差超过 1.2 秒才 seek，避免每帧都抖；
    /// 速率差超过 0.001 才改，避免自己刚设的倍速被回环事件打回去。
    func follow(playing: Bool, target: Double, rate targetRate: WatchRate) {
        if rate != targetRate { setRate(targetRate) }
        if abs(currentTime - target) > 1.2 { seek(to: target) }
        if playing != (player.rate != 0) { setPlaying(playing) }
    }

    func stop() {
        player.pause()
        isPlaying = false
    }
}

// MARK: - 视频面

struct WatchVideoSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> WatchPlayerHost {
        let host = WatchPlayerHost()
        host.attach(player)
        return host
    }

    func updateNSView(_ host: WatchPlayerHost, context: Context) {
        host.attach(player)
    }
}

final class WatchPlayerHost: NSView {
    private let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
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

    func attach(_ player: AVPlayer) {
        if playerLayer.player !== player { playerLayer.player = player }
    }
}
