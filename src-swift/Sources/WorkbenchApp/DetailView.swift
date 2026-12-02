import SwiftUI
import AppKit

// MARK: - 聊天窗口

struct ChatWindow: View {
    @EnvironmentObject var store: Store

    @State private var draft = ""
    @State private var inputHeight: CGFloat = 34
    @State private var isFocused = false
    @State private var showEmoji = LaunchConfig.flag("emoji")
    @State private var showGroupSettings = false
    @State private var inputController = ChatInputController()
    // AI 绘图弹层
    @State private var showDraw = false
    @State private var drawPrompt = ""

    /// 输入框最小高度：可在设置里自定义。
    @AppStorage("chat.inputMinHeight") private var inputMin: Double = 34

    private var convId: String { store.selectedConversation }
    private var isGroup: Bool { convId == "group:lan" }
    /// 当前会话对应的 AI（不是 AI 会话就 nil）。
    private var aiProfile: AIProfile? { store.aiProfile(convId: convId) }

    /// AI 会话右上角「AI 设置」：跳到通讯录页（设备与智能），面板在右侧栏打开（不用悬浮弹窗）。
    /// 之前只切了 tab、没切段：collabSeg 停在「会话」时面板永远不出现，看起来就是按钮点不动。
    private func openAISettings() {
        guard let p = aiProfile else { return }
        store.beginAIEdit(p.id)
        NotificationCenter.default.post(name: .switchCollabSeg, object: CollabSegment.devices)
        NotificationCenter.default.post(name: .switchTab, object: RailTab.collaborate)
    }
    private var isAI: Bool { aiProfile != nil }
    private var peerId: String? { convId.hasPrefix("d:") ? String(convId.dropFirst(2)) : nil }

    private var title: String {
        if let aiProfile { return aiProfile.name }
        if isGroup { return store.groupName }
        guard let pid = peerId else { return "聊天" }
        return store.peerName(pid)
    }

    private var messages: [ChatMessage] { store.messages(for: convId) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Palette.hairline).frame(height: 1)

            // 执行助手：项目、确认强度、计划进度、停止键。纯聊天会话不显示。
            if let ai = aiProfile, ai.agentEnabled {
                AgentRunBar(convId: convId, profile: ai)
                    .environmentObject(store)
                Rectangle().fill(Palette.hairline).frame(height: 1)
            }

            messageList

            composer
        }
        .sheet(isPresented: $showGroupSettings) {
            GroupSettingsSheet()
                .environmentObject(store)
        }
        .onAppear {
            inputHeight = CGFloat(inputMin)
        }
        .onChange(of: inputMin) { newValue in
            if draft.isEmpty { inputHeight = CGFloat(newValue) }
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 10) {
            if let aiProfile {
                AIAvatar(profile: aiProfile, size: 34)
            } else {
                DeviceAvatar(
                    deviceId: peerId ?? "group",
                    name: title,
                    size: 34,
                    online: isGroup ? !store.otherPeers.isEmpty : store.isPeerOnline(peerId ?? ""),
                    showsStatus: !isGroup,
                    isGroup: isGroup
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Type.heading).lineLimit(1)
                Text(subtitle).font(Type.caption).foregroundStyle(.secondary).lineLimit(1)
            }

            Spacer(minLength: 8)

            if isAI {
                // AI 会话右上角：跳到通讯录，配置面板在右侧栏展示（不用悬浮弹窗）。
                Button {
                    openAISettings()
                } label: {
                    HStack(spacing: 4) {
                        Icon.settings.body(size: 11.5)
                        Text("AI 设置").font(.system(size: 11))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("配置 AI 服务地址、Key 与模型")
            } else if isGroup {
                Button {
                    showGroupSettings = true
                } label: {
                    HStack(spacing: 4) {
                        Icon.settings.body(size: 11.5)
                        Text("群设置").font(.system(size: 11))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("编辑群名称与成员")
            } else if let pid = peerId {
                let online = store.isPeerOnline(pid)
                HStack(spacing: 5) {
                    Circle().fill(online ? Palette.online : Color.secondary.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(online ? "在线" : "离线")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(0.05)))
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 34)
        .padding(.bottom, Space.l)
    }

    private var subtitle: String {
        if let aiProfile {
            if store.isAIStreaming(convId) { return "正在回复…" }
            return aiProfile.ready
                ? "已接入 \(aiProfile.model) · 流式回复"
                : "还没填 API Key · 点右上角「AI 设置」接入"
        }
        if isGroup {
            let n = store.otherPeers.count
            return n == 0 ? "广播给所有在线设备 · 暂无其他设备" : "广播给所有在线设备 · 当前 \(n) 台"
        }
        guard let pid = peerId else { return "" }
        return store.isPeerOnline(pid) ? "点对点私聊 · 局域网直连" : "离线 · 消息暂存本机"
    }

    // MARK: 消息区

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // 这里用非惰性 VStack：聊天记录最多几百条，全量渲染代价可以接受，
                // 换来的是 scrollTo / defaultScrollAnchor 一定命中真实行——
                // LazyVStack 下目标行未实例化时 scrollTo 会静默失效。
                VStack(spacing: 15) {
                    if messages.isEmpty {
                        emptyState
                    }
                    ForEach(messages) { msg in
                        MessageRow(
                            msg: msg,
                            isMine: isMine(msg),
                            showSender: isGroup && !isMine(msg),
                            senderName: isGroup ? msg.sender : title
                        )
                        .id(msg.id)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }.scrollIndicators(.hidden)
            .defaultScrollAnchor(.bottom)
            .onChange(of: messages.count) { _ in
                stickToBottom(proxy)
            }
            // AI 流式回复改的是最后一条的 body，不触发 count 变化，单独盯住。
            .onChange(of: messages.last?.body ?? "") { _ in
                stickToBottom(proxy, animated: false)
            }
            .onChange(of: convId) { _ in
                stickToBottom(proxy, animated: false)
            }
            .onAppear { stickToBottom(proxy, animated: false) }
            // 图片解码完成后气泡会从占位高度变成真实高度，
            // 内容整体下移，必须再贴一次底，否则视角会停在倒数第二条。
            .onReceive(NotificationCenter.default.publisher(for: .messageLayoutChanged)) { _ in
                stickToBottom(proxy)
            }
        }
    }

    /// 贴底滚动：LazyVStack 只实例化可见行，图片又是异步解码的，
    /// 单次 scrollTo 会停在「当时已布局的最后一条」。这里按多个时间点补滚，
    /// 保证新消息、图片、长文本加载完之后视角仍然在底部。
    private func stickToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        for delay in [0.02, 0.18, 0.45] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                scrollToBottom(proxy, animated: animated)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let last = messages.last else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) }
        } else {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if let aiProfile {
                AIAvatar(profile: aiProfile, size: 40)
                Text("问问 \(aiProfile.name) 任何事")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Text(aiProfile.ready
                     ? "回复由 \(aiProfile.model) 生成 · 流式输出"
                     : "先点右上角「AI 设置」填好 API 地址、Key 和模型")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            } else {
                Icon.logo.body(size: 34).foregroundStyle(.quaternary)
                Text(isGroup ? "这里还没有消息" : "和 \(title) 开始聊天")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Text("↵ 发送 · ⌃↵ 换行 · 支持直接发图片与 10 MB 内文件")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    // MARK: 输入区

    private var composer: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .topLeading) {
                if draft.isEmpty && !isFocused {
                    Text(isAI ? "问问 AI…"
                             : (isGroup ? "发送到\(store.groupName)…" : "发消息…"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 1)
                        .allowsHitTesting(false)
                }
                MessageInput(
                    text: $draft,
                    height: $inputHeight,
                    minHeight: CGFloat(inputMin),
                    isFocused: $isFocused,
                    controller: inputController,
                    onSubmit: send
                )
            }
            .frame(height: inputHeight)

            HStack(spacing: 2) {
                composerIcon(.smile, help: "表情") { showEmoji.toggle() }
                    .popover(isPresented: $showEmoji, arrowEdge: .bottom) {
                        EmojiPicker { emoji in
                            inputController.insert(emoji)
                        }
                    }

                // AI 绘图：配了绘图模型的 AI 才显示；生成结果以图片气泡展示在会话里。
                if isAI, aiProfile?.drawingReady == true {
                    composerIcon(.photo, help: "AI 绘图") { showDraw.toggle() }
                        .popover(isPresented: $showDraw, arrowEdge: .bottom) {
                            drawPopover
                        }
                }

                if !isAI {
                    composerIcon(.photo, help: "发送图片") {
                        Attachments.chooseFile(imagesOnly: true) { url in
                            guard let url = url else { return }
                            Task { @MainActor in
                                await store.sendImage(url: url, in: convId)
                            }
                        }
                    }

                    composerIcon(.paperclip, help: "发送文件（≤10 MB）") {
                        Attachments.chooseFile(imagesOnly: false) { url in
                            guard let url = url else { return }
                            Task { @MainActor in
                                await store.sendFile(url: url, in: convId)
                            }
                        }
                    }
                }

                if isAI && store.isAIStreaming(convId) {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("正在回复…")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 4)
                }

                if !store.sendingAttachment.isEmpty {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(store.sendingAttachment)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }

                Spacer(minLength: 6)

                Text("↵ 发送 · ⌃↵ 换行")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 2)

                sendButton
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(GlassSurface(kind: .floating, cornerRadius: Metric.rScreen))
        .overlay(
            RoundedRectangle(cornerRadius: Metric.rScreen, style: .continuous)
                .strokeBorder(Palette.cardStroke, lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    /// AI 绘图输入弹层：写提示词 → 生成 → 图片出现在会话里。
    private var drawPopover: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Icon.sparkles.body(size: 12).foregroundStyle(Palette.accent)
                Text("AI 绘图 · \(aiProfile?.drawModel ?? "")")
                    .font(.system(size: 12, weight: .medium))
            }
            TextField("描述想要的画面，例如：山间日出，水彩风", text: $drawPrompt)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5))
                .frame(width: 280)
                .onSubmit { submitDraw() }
            HStack {
                Spacer()
                Button("生成") { submitDraw() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(drawPrompt.trimmingCharacters(in: .whitespaces).isEmpty || store.isAIStreaming(convId))
            }
        }
        .padding(12)
    }

    private func submitDraw() {
        let prompt = drawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        drawPrompt = ""
        showDraw = false
        Task { @MainActor in
            await store.generateAIImage(prompt: prompt, in: convId)
        }
    }

    private func composerIcon(_ icon: Icon, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon.body(size: 17)
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 24)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sendButton: some View {
        Button(action: send) {
            ZStack {
                Circle().fill(canSend ? Palette.accent : Color.primary.opacity(0.09))
                Icon.send.body(size: 15)
                    .foregroundStyle(canSend ? Color.white : Color.secondary)
                    .offset(x: 0.5, y: -0.5)
            }
            .frame(width: 30, height: 30)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .help("发送（↵）")
    }

    private func isMine(_ m: ChatMessage) -> Bool {
        if let from = m.fromDevice, !from.isEmpty {
            return from == store.device.deviceId
        }
        return m.sender == "我"
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        inputHeight = CGFloat(inputMin)
        if isAI {
            Task { @MainActor in
                await store.sendToAI(text, in: convId)
            }
        } else {
            Task { @MainActor in
                await store.sendMessage(text, in: convId)
            }
        }
        inputController.focus()
    }
}

// MARK: - 群设置

struct GroupSettingsSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                DeviceAvatar(deviceId: "group", name: store.groupName, size: 40, showsStatus: false, isGroup: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("群聊设置").font(.system(size: 15, weight: .semibold))
                    Text("只影响本机显示，群成员各自可改")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("群名称").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                TextField("局域网群", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                    .onSubmit { save() }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("成员").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(store.otherPeers.count + 1) 台（含本机）")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                VStack(spacing: 0) {
                    memberRow(name: store.device.name.isEmpty ? "本机" : store.device.name,
                              deviceId: store.device.deviceId, online: true, isSelf: true)
                    ForEach(store.otherPeers) { peer in
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                        memberRow(name: peer.name, deviceId: peer.deviceId, online: true, isSelf: false)
                    }
                    if store.otherPeers.isEmpty {
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                        Text("暂无其他设备，同网段打开本应用会自动加入")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    }
                }
                .card(padding: 10)
            }

            HStack {
                if store.encryptionEnabled {
                    Label {
                        Text("消息已端到端加密").font(.system(size: 10.5))
                    } icon: {
                        Icon.lock.body(size: 10)
                    }
                    .foregroundStyle(Palette.online)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { name = store.groupName }
    }

    private func memberRow(name: String, deviceId: String, online: Bool, isSelf: Bool) -> some View {
        HStack(spacing: 9) {
            DeviceAvatar(deviceId: deviceId, name: name, size: 26, online: online, showsStatus: true)
            Text(name).font(.system(size: 12.5)).lineLimit(1)
            if isSelf {
                Text("我")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            Spacer()
            Text("在线").font(.system(size: 10)).foregroundStyle(Palette.online)
        }
        .padding(.vertical, 6)
    }

    private func save() {
        store.renameGroup(name)
        dismiss()
    }
}

// MARK: - 消息行

struct MessageRow: View {
    @EnvironmentObject var store: Store
    let msg: ChatMessage
    let isMine: Bool
    var showSender: Bool = false
    var senderName: String = ""

    private var rendered: MessageCodec.Rendered { store.render(msg.body) }

    /// 这条消息所在的会话是不是某个 AI 的（决定要不要按 Markdown 渲染）。
    private var isAIConversation: Bool {
        store.aiProfile(convId: msg.conversationId) != nil
    }

    var body: some View {
        // 头像与气泡顶部对齐：HStack(.top) + 气泡列内部按 sender / bubble / time 排列。
        HStack(alignment: .top, spacing: 9) {
            if isMine {
                Spacer(minLength: 56)
            } else if let ai = store.aiProfile(convId: msg.conversationId) {
                // AI 会话：回复方就是那个 AI 本人（多个 AI 各有各的头像与颜色）。
                AIAvatar(profile: ai, size: 30)
            } else {
                DeviceAvatar(
                    deviceId: msg.fromDevice ?? msg.sender,
                    name: senderName.isEmpty ? msg.sender : senderName,
                    size: 30,
                    showsStatus: false
                )
            }

            VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
                bubbleContent
                    .frame(maxWidth: 420, alignment: isMine ? .trailing : .leading)
                    // 群聊里的发送者名字浮在气泡上方，不占垂直布局，
                    // 这样头像的顶边能和气泡顶边严格对齐。
                    .overlay(alignment: .topLeading) {
                        if showSender {
                            Text(msg.sender)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .offset(x: 2, y: -13)
                        }
                    }

                HStack(spacing: 4) {
                    Text(timeLabel)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                    if case .locked = rendered {
                        Icon.lock.body(size: 8).foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 4)
            }

            if isMine {
                DeviceAvatar(
                    deviceId: store.device.deviceId,
                    name: store.device.name,
                    size: 30,
                    showsStatus: false
                )
            } else {
                Spacer(minLength: 56)
            }
        }
    }

    // MARK: 气泡内容

    @ViewBuilder
    private var bubbleContent: some View {
        // 执行助手的事件卡片：工具调用/计划/审批/压缩提示。
        // 走整宽卡片而不是气泡——diff 与长输出塞进气泡会看不清。
        if let kind = msg.kind, !kind.isEmpty {
            AgentCardView(message: msg)
        } else {
            plainBubble
        }
    }

    @ViewBuilder
    private var plainBubble: some View {
        switch rendered {
        case .locked:
            HStack(spacing: 6) {
                Icon.lock.body(size: 12).foregroundStyle(.secondary)
                Text("加密消息 · 口令不匹配")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(neutralBubble)

        case .body(let body):
            switch body {
            case .text(let s):
                Group {
                    if isAIConversation && !isMine {
                        // AI 回复走 Markdown：代码块、列表、表格都是模型最常吐的结构，
                        // 纯文本气泡会把它们挤成一坨。用户自己说的话保持纯文本。
                        MarkdownText(text: s, foreground: .primary)
                    } else {
                        Text(s)
                            .font(.system(size: 13.5))
                            .foregroundStyle(isMine ? Color.white : Color.primary)
                    }
                }
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(coloredBubble)

            case .image(let data):
                ImageBubble(data: data, isMine: isMine)

            case .file(let name, let data):
                FileBubble(name: name, data: data, isMine: isMine)
            }
        }
    }

    @ViewBuilder
    private var coloredBubble: some View {
        if isMine {
            RoundedRectangle(cornerRadius: Metric.rBubble, style: .continuous)
                .fill(Palette.mineBubble)
        } else {
            RoundedRectangle(cornerRadius: Metric.rBubble, style: .continuous)
                .fill(Palette.peerBubble)
                .overlay(
                    RoundedRectangle(cornerRadius: Metric.rBubble, style: .continuous)
                        .strokeBorder(Palette.cardStroke, lineWidth: 1)
                )
        }
    }

    private var neutralBubble: some View {
        RoundedRectangle(cornerRadius: Metric.rBubble, style: .continuous)
            .fill(Color.primary.opacity(0.06))
    }

    private var timeLabel: String {
        guard let d = Date.fromISO(msg.createdAt) else { return "" }
        return d.shortTime
    }
}

// MARK: - 图片气泡

struct ImageBubble: View {
    let data: Data
    let isMine: Bool

    @EnvironmentObject var store: Store
    @State private var nsImage: NSImage?

    var body: some View {
        Group {
            if let img = nsImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 300, maxHeight: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                    .onTapGesture { openFullSize() }
                    .help("点开看大图")
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("图片解析中…").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
            }
        }
        .task(id: data.count) {
            let decoded = await Task.detached(priority: .userInitiated) {
                NSImage(data: data)
            }.value
            nsImage = decoded
            NotificationCenter.default.post(name: .messageLayoutChanged, object: nil)
        }
    }

    /// 用内置看图器打开：不落到「预览」里，缩放/翻页都在这一个窗口内完成。
    private func openFullSize() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("workbench-img-\(UUID().uuidString).jpg")
        try? data.write(to: tmp)
        store.openImage(urls: [tmp])
    }
}

// MARK: - 文件气泡

struct FileBubble: View {
    let name: String
    let data: Data
    let isMine: Bool

    @EnvironmentObject var store: Store

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isMine ? Color.white.opacity(0.20) : Color.accentColor.opacity(0.14))
                Icon.folder.body(size: 16)
                    .foregroundStyle(isMine ? Color.white : Palette.accent)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isMine ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
                    .font(.system(size: 10))
                    .foregroundStyle(isMine ? Color.white.opacity(0.75) : Color.secondary)
            }

            // 撑开卡片，让下载按钮贴右边，避免内容挤在中间。
            Spacer(minLength: 8)

            Button {
                Attachments.saveData(data, suggestedName: name)
            } label: {
                Icon.download.body(size: 13)
                    .foregroundStyle(isMine ? Color.white : Palette.accent)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("存储到本机")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: 300, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Metric.rBubble, style: .continuous)
                .fill(isMine ? AnyShapeStyle(Palette.mineBubble) : AnyShapeStyle(Palette.peerBubble))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metric.rBubble, style: .continuous)
                .strokeBorder(Color.primary.opacity(isMine ? 0.04 : 0.08), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: Metric.rBubble, style: .continuous))
        .onTapGesture { store.openAttachment(name: name, data: data) }
        .help("点开用内置阅读器查看")
    }
}

// MARK: - 通讯录详情

struct ContactsDetail: View {
    @EnvironmentObject var store: Store

    var body: some View {
        if store.aiEditing != nil {
            // AI 配置面板直接在右侧栏展示（不用悬浮弹窗）。
            AIConfigPanel()
        } else {
            emptyState
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Icon.contacts.body(size: 40).foregroundStyle(.quaternary)
            Text("选择一台设备开始私聊").font(.system(size: 14, weight: .medium))
            Text("同一局域网内打开本应用的设备会自动出现在左侧列表")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            if !store.device.lanAddress.isEmpty {
                HStack(spacing: 6) {
                    Icon.wifi.body(size: 12).foregroundStyle(.tertiary)
                    Text(store.device.lanAddress)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(0.05)))
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 通知

extension Notification.Name {
    static let openMiniPage = Notification.Name("openMiniPage")
    /// 切协作页的段（会话/设备）：AI 设置按钮跳通讯录时用它。
    static let switchCollabSeg = Notification.Name("workbench.collab.seg")
    /// 其他设备改了待办。
    static let todoChangedRemote = Notification.Name("todoChangedRemote")
    /// 收到新文件。
    static let fileReceivedRemote = Notification.Name("fileReceivedRemote")
    /// 消息气泡高度变化（图片解码完成等），需要重新贴底。
    static let messageLayoutChanged = Notification.Name("messageLayoutChanged")
}
