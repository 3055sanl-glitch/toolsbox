import SwiftUI
import AppKit

// MARK: - 进度条
//
// SwiftUI 的 Slider 画不出「已缓冲」，也不好在拖动时显示预览时间，
// 所以这里自己画一条：轨道 / 缓冲 / 已播 / 圆点，四层叠在一起。
// 交互按播放器的习惯来：按住拖动实时预览，松手才真正 seek（并同步给房间）。

struct WatchScrubber: View {
    let value: Double
    let buffered: Double
    let duration: Double
    @Binding var isScrubbing: Bool
    var onCommit: (Double) -> Void
    /// 拖动中的实时位置，给时间气泡用。
    var onPreview: (Double) -> Void = { _ in }

    @State private var hover = false
    @State private var local: Double = 0

    /// 时长还没探到时（直播/刚起播）不把进度条画满：按 0 处理，只留空轨道。
    private var ready: Bool { duration.isFinite && duration > 0.05 }
    private var total: Double { ready ? duration : 1 }
    private var shown: Double { ready ? (isScrubbing ? local : min(max(value, 0), total)) : 0 }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let played = CGFloat(min(shown / total, 1)) * w
            let bufferedX = CGFloat(min(max(buffered / total, 0), 1)) * w
            let knob: CGFloat = (hover || isScrubbing) ? 11 : 8

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 4)

                Capsule()
                    .fill(Color.primary.opacity(0.20))
                    .frame(width: max(bufferedX, 0), height: 4)

                Capsule()
                    .fill(Palette.accent)
                    .frame(width: max(played, 0), height: 4)

                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 0.5)
                    .frame(width: knob, height: knob)
                    .offset(x: max(played - knob / 2, 0))
                    .opacity(ready ? 1 : 0)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard ready else { return }
                        isScrubbing = true
                        let ratio = min(max(g.location.x / w, 0), 1)
                        local = ratio * total
                        onPreview(local)
                    }
                    .onEnded { g in
                        guard ready else { isScrubbing = false; return }
                        let ratio = min(max(g.location.x / w, 0), 1)
                        let target = ratio * total
                        local = target
                        isScrubbing = false
                        onCommit(target)
                    }
            )
            .animation(Motion.soft, value: hover)
        }
        .frame(height: 18)
    }
}

// MARK: - 控制条

/// 视频下方那一行：播放/暂停、时间、进度、总长、倍速、画质。
/// 所有状态都直接读 `WatchPlayer`，不在视图里另存一份，避免「按钮显示在播、画面其实停了」。
struct WatchControlBar: View {
    @ObservedObject var playback: WatchPlayer
    /// 拖动中要暂停跟随房间事件，由页面持有。
    @Binding var scrubbing: Bool
    /// 本机拖动产生的 seek 要上报给房间。
    var onSeek: (Double) -> Void
    /// 倍速变化要上报给房间（速率影响所有人的进度对齐）。
    var onRate: (WatchRate) -> Void

    @State private var previewSeek: Double = 0

    var body: some View {
        HStack(spacing: 10) {
            Button {
                _ = playback.toggle()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.07)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(playback.isPlaying ? "暂停（空格）" : "播放（空格）")

            Text(clock(scrubbing ? previewSeek : playback.currentTime))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 46, alignment: .trailing)

            WatchScrubber(value: playback.currentTime,
                          buffered: playback.buffered,
                          duration: playback.duration,
                          isScrubbing: $scrubbing,
                          onCommit: onSeek,
                          onPreview: { previewSeek = $0 })
                .frame(minWidth: 120)
                .overlay(alignment: .top) {
                    if scrubbing {
                        Text(clock(previewSeek))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Capsule().fill(.regularMaterial))
                            .offset(y: -16)
                            .allowsHitTesting(false)
                    }
                }

            Text(playback.duration > 0.05 ? clock(playback.duration) : "--:--")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .frame(width: 46, alignment: .leading)

            rateMenu
            qualityMenu
        }
    }

    // MARK: 倍速

    private var rateMenu: some View {
        Menu {
            ForEach(WatchRate.allCases) { r in
                Button {
                    playback.setRate(r)
                    onRate(r)
                } label: {
                    Text(playback.rate == r ? "✓ \(r.label)" : r.label)
                }
            }
        } label: {
            Text(playback.rate.label)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .frame(width: 34, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.07)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("倍速（会同步给房间里所有人，否则进度会越差越远）")
    }

    // MARK: 画质

    private var qualityMenu: some View {
        Menu {
            ForEach(WatchQuality.allCases) { q in
                Button {
                    playback.setQuality(q)
                } label: {
                    Text(playback.quality == q ? "✓ \(q.label)" : q.label)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "rectangle.on.rectangle").font(.system(size: 9))
                Text(playback.quality.short).font(.system(size: 10.5))
            }
            .foregroundStyle(playback.supportsQuality ? Color.primary : Color.secondary)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.07)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!playback.supportsQuality)
        .help(playback.supportsQuality
              ? "画质只影响本机，不会改变别人的画面（HLS 多码率按此上限挑选）"
              : "当前片源是单码率文件（mp4 等），没有可切换的档位；换成 m3u8 才有")
    }

    private func clock(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "00:00" }
        let s = Int(t.rounded())
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
