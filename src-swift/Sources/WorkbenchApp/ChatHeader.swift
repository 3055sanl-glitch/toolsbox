import SwiftUI

// MARK: - 天气数据（会话列表 / 聊天区左上角）

/// 一份压缩过的天气快照：只留界面要显示的几个字段，整份塞缓存里。
struct WeatherNow: Codable, Equatable {
    var temp: Double
    /// 短名（区县），用于紧凑胶囊。
    var place: String
    /// 完整名（省 · 市 · 区县），用于设置页与详情。
    var placeFull: String = ""
    var humidity: Int?
    var wind: Double?
    /// 后端拿的是本地缓存而不是新抓的。
    var stale: Bool
    var at: Date

    /// 四舍五入到整度，-0.4 也显示 0 而不是 -0。
    var tempText: String {
        let t = (temp * 10).rounded() / 10
        let shown = abs(t) < 0.5 ? 0 : t
        return String(format: "%.0f°", shown)
    }

    var tempDetail: String { String(format: "%.1f°C", temp) }
}

// MARK: - 天气胶囊

/// 紧凑的「城市 12°」胶囊，点开看详情并能跳到设置里改定位。
/// 放在会话列表头部与聊天区头部的最左侧（用户要求：不再挂在群名旁边）。
struct WeatherChip: View {
    @EnvironmentObject var store: Store
    @AppStorage("ui.showWeather") private var showWeather = true
    @State private var open = false

    var body: some View {
        if showWeather {
            Button { open.toggle() } label: { capsule }
                .buttonStyle(.plain)
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    WeatherPopover(onOpenSettings: {
                        open = false
                        store.requestedTab = .settings
                    })
                    .environmentObject(store)
                }
                .help("当前天气 · 点击查看详情")
        }
    }

    private var capsule: some View {
        HStack(spacing: 5) {
            Icon.weather.body(size: 11)
                .foregroundStyle(Palette.warn)
            if let w = store.weatherNow {
                Text(w.place)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(w.tempText)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
            } else {
                Text("天气 —")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Palette.warn.opacity(0.12)))
        .overlay(Capsule().stroke(Palette.warn.opacity(0.16), lineWidth: 1))
        .contentShape(Capsule())
    }
}

private struct WeatherPopover: View {
    @EnvironmentObject var store: Store
    var onOpenSettings: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let w = store.weatherNow {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(w.tempDetail)
                        .font(.system(size: 30, weight: .light, design: .rounded))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(w.place).font(.system(size: 12, weight: .medium))
                        Text(w.stale ? "本地缓存 · 稍后自动更新" : "实时 · 每 10 分钟刷新")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                    Icon.weather.body(size: 20).foregroundStyle(Palette.warn.opacity(0.85))
                }

                Rectangle().fill(Palette.hairline).frame(height: 1)

                HStack(spacing: 18) {
                    metric("湿度", w.humidity.map { "\($0)%" } ?? "—")
                    metric("风速", w.wind.map { String(format: "%.0f km/h", $0) } ?? "—")
                    metric("更新", w.at.shortTime)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在获取天气…").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }

            Button { onOpenSettings() } label: {
                HStack(spacing: 4) {
                    Icon.settings.body(size: 10)
                    Text("在设置里改地区").font(.system(size: 11))
                }
                .foregroundStyle(Palette.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 268)
        .background(scheme == .dark ? Color.black.opacity(0.2) : Color.clear)
    }

    private func metric(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.system(size: 9.5)).foregroundStyle(.tertiary)
            Text(v).font(.system(size: 12, weight: .medium)).monospacedDigit()
        }
    }
}

// MARK: - 今日日期 + 黄历浮窗

/// 诗句下方的日期，点开是农历与今日宜忌。
struct TodayBadge: View {
    @State private var open = false
    private let now = Date()

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Icon.almanac.body(size: 9.5).foregroundStyle(.tertiary)
                Text(Self.dateText(now))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Icon.chevron.body(size: 8).foregroundStyle(.quaternary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            AlmanacPopover(date: now)
        }
        .help("查看农历与今日宜忌")
    }

    static func dateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 EEEE"
        return f.string(from: d)
    }
}

private struct AlmanacPopover: View {
    @EnvironmentObject var store: Store
    let date: Date

    @State private var data: AlmanacData?
    @State private var failed = false

    private var dayKey: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TodayBadge.dateText(date)).font(.system(size: 12.5, weight: .semibold))
                Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }

            if let d = data {
                if let q = d.jieQi, !q.isEmpty {
                    Text(q)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Palette.accent.opacity(0.12)))
                        .foregroundStyle(Palette.accent)
                }

                sideRow("宜", color: Palette.online, items: d.yi)
                sideRow("忌", color: .red, items: d.ji)

                if let c = d.chong, !c.isEmpty {
                    HStack(alignment: .top, spacing: 7) {
                        Text("冲").font(.system(size: 10)).foregroundStyle(.tertiary)
                        Text(c).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            } else if failed {
                Text("黄历数据暂时读不到，稍后再点一次试试。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("读取黄历…").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .task { await load() }
    }

    private var subtitle: String {
        guard let d = data else { return "农历加载中…" }
        var parts = ["农历 \(d.lunar)"]
        if !d.ganZhi.isEmpty { parts.append(d.ganZhi) }
        return parts.joined(separator: " · ")
    }

    private func sideRow(_ title: String, color: Color, items: [String]) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(color))
            Text(items.isEmpty ? "无" : items.prefix(8).joined(separator: "、"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func load() async {
        let key = "almanac-\(dayKey)"
        if let hit = DiskCache.shared.load(key, as: AlmanacData.self) {
            data = hit.value
        }
        do {
            let fresh: AlmanacData = try await store.apiCall("/api/almanac?date=\(dayKey)")
            data = fresh
            DiskCache.shared.save(key, fresh)
        } catch {
            if data == nil { failed = true }
        }
    }
}

// MARK: - 会话列表头部

/// 会话列表头：标题行右侧是天气胶囊，下面一行放诗句与日期（点开看黄历）。
/// v0.6.18：诗句与日期合并成一行——原来三行挤在 50pt 里，行距比字高还小。
struct ChatListHeader: View {
    @EnvironmentObject var store: Store
    @Environment(\.layout) private var layout
    @AppStorage("ui.showPoem") private var showPoem = true
    @AppStorage("ui.showDate") private var showDate = true

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .center, spacing: Space.m) {
                Text("协作").font(Type.heading)
                Spacer(minLength: Space.xs)
                WeatherChip()
            }

            if showPoem || showDate {
                HStack(alignment: .center, spacing: Space.m) {
                    if showPoem {
                        Text(store.poem)
                            .font(Type.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: Space.xs)
                    if showDate {
                        TodayBadge().layoutPriority(1)
                    }
                }
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.top, Space.xs)
        .padding(.bottom, Space.m)
    }
}
