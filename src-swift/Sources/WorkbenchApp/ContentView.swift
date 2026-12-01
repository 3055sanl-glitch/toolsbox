import SwiftUI
import AppKit

// MARK: - 可拖拽分隔条

struct ResizeHandle: View {
    @Binding var width: CGFloat
    @State private var dragStart: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 7)
            .overlay(
                Rectangle()
                    .fill(Palette.hairline)
                    .frame(width: 1)
            )
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if dragStart == nil { dragStart = width }
                        let next = (dragStart ?? width) + value.translation.width
                        width = min(max(next, Metric.listMin), Metric.listMax)
                    }
                    .onEnded { _ in dragStart = nil }
            )
    }
}

// MARK: - 通用：面板头部

struct PaneHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    /// 顶部留白：不带分段条时给红绿灯留 30；分段条已经占过位时传 8。
    var topInset: CGFloat = 30
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold))
                if let s = subtitle, !s.isEmpty {
                    Text(s).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.top, topInset)
        .padding(.bottom, 10)
    }
}

extension PaneHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, topInset: CGFloat = 30) {
        self.init(title: title, subtitle: subtitle, topInset: topInset) { EmptyView() }
    }
}

/// 列表行：整行可点 + 悬停底色，避免"只有文字能点"的老问题。
struct RowHighlight: ViewModifier {
    var selected: Bool
    var hovered: Bool
    var radius: CGFloat = 9

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(selected ? Palette.selectionFill
                          : (hovered ? Color.primary.opacity(0.055) : Color.clear))
            )
    }
}

// MARK: - 会话列表

/// 聊天列表的一行：可能是局域网会话（群聊 / 私聊），也可能是某个 AI 的会话。
private struct ChatEntry: Identifiable {
    let id: String
    let sortAt: String
    let conv: Conversation?
    let ai: AIProfile?
}

struct ConversationListView: View {
    @EnvironmentObject var store: Store
    @State private var hoveredId: String?
    /// 待删除的会话（右键菜单点了「删除会话」，等二次确认）。
    @State private var pendingDelete: ChatEntry?

    var body: some View {
        VStack(spacing: 0) {
            // 头部：最左天气胶囊，右侧标题 + 诗句 + 日期（点日期看农历宜忌）。
            ChatListHeader()

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(entries) { entry in
                        Group {
                            if let conv = entry.conv {
                                ConversationRow(conv: conv, hovered: hoveredId == entry.id)
                            } else if let ai = entry.ai {
                                AIConversationRow(profile: ai, hovered: hoveredId == entry.id)
                            }
                        }
                        .onHover { hoveredId = $0 ? entry.id : (hoveredId == entry.id ? nil : hoveredId) }
                        .onTapGesture { store.openConversation(entry.id) }
                        .contextMenu {
                            Button(store.isPinned(entry.id) ? "取消置顶" : "置顶") {
                                withAnimation(Motion.snap) { store.togglePinned(entry.id) }
                            }
                            Divider()
                            Button("删除会话", role: .destructive) { pendingDelete = entry }
                        }
                        .padding(.horizontal, 6)
                    }
                }
                .padding(.vertical, 6)
            }.scrollIndicators(.hidden)
        }
        // 删除会话二次确认：确认后才真的清记录。
        .confirmationDialog(pendingDelete.map(pendingDeleteTitle) ?? "",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let id = pendingDelete?.id {
                    withAnimation(Motion.snap) { store.deleteConversation(id) }
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDeleteMessage)
        }
    }

    private func pendingDeleteTitle(_ e: ChatEntry) -> String {
        if let conv = e.conv { return "删除会话「\(conv.title)」？" }
        if let ai = e.ai { return "删除会话「\(ai.name)」？" }
        return "删除会话？"
    }

    private var pendingDeleteMessage: String {
        guard let e = pendingDelete else { return "" }
        if e.ai != nil { return "会删除与这个 AI 的全部聊天记录，AI 本身保留在通讯录。" }
        return "只删除本机的会话记录与未读标记；对方再发消息时会重新出现。"
    }

    /// 群聊 + 私聊 + 每个 AI 的会话：置顶的排最前，其余按最后一条消息时间倒序。
    /// AI 会话是本地会话（不落后端），所以排序键取自内存里的最后一条消息。
    private var entries: [ChatEntry] {
        var out = store.conversations.map {
            ChatEntry(id: $0.id, sortAt: $0.lastAt, conv: $0, ai: nil)
        }
        for p in store.aiProfiles {
            let last = store.messages(for: p.convId).last?.createdAt ?? ""
            out.append(ChatEntry(id: p.convId, sortAt: last, conv: nil, ai: p))
        }
        return out.sorted {
            let a = store.isPinned($0.id), b = store.isPinned($1.id)
            if a != b { return a }
            return $0.sortAt > $1.sortAt
        }
    }
}

/// AI 会话行：和私聊行同构，只是头像换成 AI 首字，右上角标一个「AI」。
struct AIConversationRow: View {
    @EnvironmentObject var store: Store
    let profile: AIProfile
    var hovered: Bool = false

    private var selected: Bool { store.selectedConversation == profile.convId }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AIAvatar(profile: profile, size: 42)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(profile.name)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)
                    if store.isAIStreaming(profile.convId) {
                        Text("回复中")
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Palette.accent.opacity(0.12)))
                    }
                    Spacer(minLength: 2)
                    Text(timeLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                HStack(spacing: 6) {
                    Text(store.aiPreview(profile))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .modifier(RowHighlight(selected: selected, hovered: hovered))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var timeLabel: String {
        guard let raw = store.messages(for: profile.convId).last?.createdAt,
              let d = Date.fromISO(raw) else { return "" }
        return Calendar.current.isDateInToday(d) ? d.shortTime : d.shortDate
    }
}

struct ConversationRow: View {
    @EnvironmentObject var store: Store
    let conv: Conversation
    var hovered: Bool = false

    private var selected: Bool { store.selectedConversation == conv.id }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            DeviceAvatar(
                deviceId: peerId ?? "group",
                name: displayTitle,
                size: 42,
                online: conv.peerOnline,
                showsStatus: !conv.isGroup,
                isGroup: conv.isGroup
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayTitle)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(timeLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                HStack(spacing: 6) {
                    Text(store.preview(of: conv))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    let unread = store.unread[conv.id] ?? 0
                    if unread > 0 {
                        Text("\(unread)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.red))
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .modifier(RowHighlight(selected: selected, hovered: hovered))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var displayTitle: String { store.title(of: conv) }

    private var peerId: String? {
        conv.id.hasPrefix("d:") ? String(conv.id.dropFirst(2)) : nil
    }

    private var timeLabel: String {
        guard let d = Date.fromISO(conv.lastAt) else { return "" }
        return Calendar.current.isDateInToday(d) ? d.shortTime : d.shortDate
    }
}

// MARK: - 通讯录

struct ContactsListView: View {
    @EnvironmentObject var store: Store
    @State private var hoveredId: String?

    var body: some View {
        VStack(spacing: 0) {
            ListHeader(title: "设备与智能",
                       subtitle: "AI \(store.aiProfiles.count) 个 · 同网 \(store.otherPeers.count) 台",
                       topInset: 4) {
                // 右上角「+」：造一份新 AI 草稿，在右侧栏打开配置面板；
                // 点「保存」才写入通讯录，取消即丢弃。
                IconButton(icon: .plus, help: "添加 AI 助手（地址 / Key / 模型）") {
                    store.beginAICreation()
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !store.device.deviceId.isEmpty {
                        sectionLabel("本机")
                        selfRow
                    }

                    sectionLabel("智能")
                    if store.aiProfiles.isEmpty {
                        aiEmptyRow
                    }
                    ForEach(store.aiProfiles) { p in
                        aiRow(p)
                            .onHover { hoveredId = $0 ? p.convId : (hoveredId == p.convId ? nil : hoveredId) }
                            // 单击开设置、双击进聊天：用 exclusively 让双击优先，
                            // 单击在系统判定「不是双击」之后才触发，不会误开设置面板。
                            .gesture(
                                TapGesture(count: 2).onEnded { openAIChat(p) }
                                    .exclusively(before: TapGesture(count: 1).onEnded {
                                        store.beginAIEdit(p.id)
                                    })
                            )
                            .contextMenu {
                                Button("打开聊天") { openAIChat(p) }
                                Button("AI 设置") { store.beginAIEdit(p.id) }
                                Divider()
                                Button("删除这个 AI", role: .destructive) {
                                    store.removeAIProfile(id: p.id)
                                }
                            }
                    }

                    sectionLabel("局域网设备")

                    if store.otherPeers.isEmpty {
                        VStack(spacing: 6) {
                            Icon.wifi.body(size: 26).foregroundStyle(.tertiary)
                            Text("扫描中…").font(.system(size: 12)).foregroundStyle(.secondary)
                            Text("同一 Wi-Fi 下打开本应用即会自动出现")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }

                    ForEach(store.otherPeers) { peer in
                        peerRow(peer)
                            .onHover { hoveredId = $0 ? peer.deviceId : (hoveredId == peer.deviceId ? nil : hoveredId) }
                            .onTapGesture { store.openConversation("d:" + peer.deviceId) }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
            }.scrollIndicators(.hidden)
        }
    }

    /// 双击 / 右键「打开聊天」：切到聊天页并选中这个 AI 的会话。
    private func openAIChat(_ p: AIProfile) {
        NotificationCenter.default.post(name: .switchTab, object: RailTab.collaborate)
        store.openConversation(p.convId)
    }

    /// 一个 AI 条目：头像 + 名字 + 模型/状态；单击开设置，双击进聊天。
    private func aiRow(_ p: AIProfile) -> some View {
        let selected = store.selectedConversation == p.convId
        let hot = hoveredId == p.convId
        return HStack(spacing: 10) {
            AIAvatar(profile: p, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(p.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if !p.ready {
                        Text("待配置")
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(Palette.warn)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Palette.warn.opacity(0.14)))
                    }
                }
                Text(store.aiPreview(p))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)

            if store.isAIStreaming(p.convId) {
                ProgressView().controlSize(.mini)
            } else if hot {
                HStack(spacing: 6) {
                    Text("单击设置 · 双击聊天")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                    Icon.chevron.body(size: 11).foregroundStyle(.quaternary)
                }
            } else {
                Icon.chevron.body(size: 11).foregroundStyle(.quaternary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .modifier(RowHighlight(selected: selected, hovered: hot))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var aiEmptyRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("还没有 AI 助手").font(.system(size: 12, weight: .medium))
            Text("点右上角「+」添加：填好 API 地址、Key 和模型名，就能在聊天里对话。可以加多个，各自的会话互不干扰。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.primary.opacity(0.035)))
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var selfRow: some View {
        HStack(spacing: 10) {
            DeviceAvatar(deviceId: store.device.deviceId, name: store.device.name, size: 38, showsStatus: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.device.name.isEmpty ? "本机" : store.device.name)
                    .font(.system(size: 13, weight: .medium))
                Text(store.device.lanAddress)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text("我").font(.system(size: 10)).foregroundStyle(.tertiary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
    }

    private func peerRow(_ peer: Peer) -> some View {
        HStack(spacing: 10) {
            DeviceAvatar(deviceId: peer.deviceId, name: peer.name, size: 38, online: true, showsStatus: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text("\(peer.ip):\(peer.port)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Icon.chevron.body(size: 11).foregroundStyle(.quaternary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .modifier(RowHighlight(selected: false, hovered: hoveredId == peer.deviceId))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}


// MARK: - 应用内消息浮条

/// 前台收到「非当前会话」消息时的提示条：点一下直接跳过去。
struct ToastBanner: View {
    let item: ToastItem
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 9) {
                ZStack {
                    Circle().fill(Palette.accent.opacity(0.16))
                    Icon.bell.body(size: 12).foregroundStyle(Palette.accent)
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(item.body)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: 260, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Palette.cardStroke, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("点击查看该会话")
    }
}
