import SwiftUI
import AppKit
import WebKit

// MARK: - 登录徽标

/// 平台卡 / 作者行上的登录状态小徽标。深色底上也能看清。
struct LoginBadge: View {
    let state: LoginState
    var compact = false
    /// 早期订阅页是固定深色底，需要白字；现在全线跟随主题，默认走语义色。
    var onDark = false

    private var color: Color {
        switch state {
        case .loggedIn: return Palette.online
        case .limited: return Palette.warn
        case .loggedOut, .unknown: return onDark ? FeedPalette.wash(0.42) : Color.secondary
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(state.label)
                .font(.system(size: compact ? 9 : 9.5, weight: .medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, compact ? 5 : 6)
        .padding(.vertical, compact ? 1.5 : 2)
        .background(Capsule().fill(color.opacity(0.13)))
        .overlay(Capsule().strokeBorder(color.opacity(0.22), lineWidth: 0.5))
    }
}

// MARK: - 登录容器

struct PlatformLoginSheet: View {
    let platform: FeedPlatform
    let onClose: () -> Void

    @State private var web: WebLoginSession?
    @State private var bili: BiliLogin?

    var body: some View {
        ZStack {
            FeedPalette.sheetBg.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Rectangle().fill(FeedPalette.stroke).frame(height: 1)

                if platform == .bilibili {
                    if let bili {
                        BiliLoginPane(login: bili, onDone: onClose)
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if let web {
                    WebLoginPane(session: web, onDone: onClose)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(width: platform == .bilibili ? 520 : 940,
               height: platform == .bilibili ? 560 : 700)
        
        .onAppear {
            if platform == .bilibili {
                if bili == nil {
                    let fresh = BiliLogin()
                    bili = fresh
                    // 面板一出现就把二维码取回来，不用再点一次按钮。
                    if fresh.phase == .idle { fresh.start() }
                }
            } else if web == nil {
                web = WebLoginSession(platform: platform)
            }
        }
        .onDisappear {
            web?.stopObserving()
            bili?.cancel()
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            platform.brandIcon(28)

            VStack(alignment: .leading, spacing: 1) {
                Text("\(platform.label) · 登录")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FeedPalette.primary)
                Text(platform == .bilibili
                     ? "独立扫码流程，不与其他平台共用会话"
                     : (platform == .coolapk ? "独立网页会话，与小红书 / 抖音完全隔离"
                                             : "在应用内网页登录，登录态自动保存供订阅使用"))
                    .font(.system(size: 10))
                    .foregroundStyle(FeedPalette.tertiary)
            }

            Spacer()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FeedPalette.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(FeedPalette.wash(0.08)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - 网页登录

private struct WebLoginPane: View {
    @ObservedObject var session: WebLoginSession
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                WebViewBox(webView: session.webView)
                if session.loading {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("正在加载 \(session.platform.label) 登录页…")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .overlay(alignment: .topTrailing) {
                if session.loading {
                    ProgressView(value: session.progress)
                        .progressViewStyle(.linear)
                        .frame(width: 120)
                        .padding(.trailing, 24)
                        .padding(.top, 16)
                        .tint(.white.opacity(0.6))
                }
            }

            bottomBar
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Circle()
                    .fill(session.detected ? Palette.online : FeedPalette.wash(0.35))
                    .frame(width: 6, height: 6)
                Text(session.lastMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(session.detected ? Palette.online : FeedPalette.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text("cookie \(session.cookieCount)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(FeedPalette.tertiary)

            Button(action: session.reload) {
                HStack(spacing: 4) {
                    Icon.refresh.body(size: 10)
                    Text("重新加载").font(.system(size: 10.5))
                }
                .foregroundStyle(FeedPalette.secondary)
                .padding(.horizontal, 9).padding(.vertical, 4.5)
                .background(Capsule().fill(FeedPalette.wash(0.08)))
            }
            .buttonStyle(.plain)

            Button {
                Task {
                    await session.commit()
                    onDone()
                }
            } label: {
                Text(session.detected ? "完成" : "我已登录，保存会话")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Capsule().fill(session.detected ? Palette.accent
                                                              : FeedPalette.wash(0.14)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

// MARK: - B 站扫码

private struct BiliLoginPane: View {
    @ObservedObject var login: BiliLogin
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.white)
                    .frame(width: 208, height: 208)
                if let qr = login.qrImage {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 184, height: 184)
                        .opacity(login.phase == .expired ? 0.25 : 1)
                } else if login.phase == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    VStack(spacing: 6) {
                        Text("哔哩哔哩").font(.system(size: 11, weight: .medium))
                        BoldPlaceholder(size: 20).frame(width: 120, height: 120)
                    }
                }
                if login.phase == .expired {
                    VStack(spacing: 8) {
                        Text("二维码已过期").font(.system(size: 11, weight: .medium))
                        Button("重新生成") { login.start() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }
                if login.phase == .success {
                    VStack(spacing: 6) {
                        Icon.check.body(size: 26).foregroundStyle(Palette.online)
                        Text("登录成功").font(.system(size: 12, weight: .semibold))
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
                }
            }
            .frame(width: 208, height: 208)

            Text(login.phase.text)
                .font(.system(size: 11.5))
                .foregroundStyle(login.phase == .success ? Palette.online : FeedPalette.secondary)

            if let account = login.account {
                Text("账号：\(account)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(FeedPalette.tertiary)
            }

            HStack(spacing: 8) {
                if login.phase == .idle || login.phase == .failed {
                    Button("生成二维码") { login.start() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                if login.phase == .success {
                    Button("完成") { onDone() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                if login.phase == .waiting || login.phase == .scanned {
                    Button("取消") { login.cancel() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            Text("扫码登录只换取 SESSDATA 等票据，存进本机；不会代填密码，也不复用其他平台的会话。")
                .font(.system(size: 9.5))
                .foregroundStyle(FeedPalette.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(.top, 4)
        }
    }
}

// MARK: - 占位

/// B 站二维码还没出图时的占位方块，避免布局跳动。
private struct BoldPlaceholder: View {
    var size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.black.opacity(0.06))
            .overlay(
                Image(systemName: "qrcode")
                    .font(.system(size: size))
                    .foregroundStyle(.black.opacity(0.18))
            )
    }
}

// MARK: - WKWebView 承载

struct WebViewBox: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        webView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            webView.topAnchor.constraint(equalTo: host.topAnchor),
            webView.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
