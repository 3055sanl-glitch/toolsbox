import SwiftUI
import AppKit
import AVFoundation

@main
struct WorkbenchApp: App {
    @StateObject private var store = Store()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onAppear {
                    store.bootstrap()
                    JianguoyunBackupService.shared.startScheduler()
                }
                .onDisappear { store.stop() }
        }
        // macOS 26 风格：隐藏标题栏，内容延伸到窗口顶部，侧边栏全高。
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于个人工作台") {
                    NSApp.orderFrontStandardAboutPanel(nil)
                }
            }
            CommandGroup(after: .toolbar) {
                Divider()
                Button("中枢") {
                    NotificationCenter.default.post(name: .switchTab, object: RailTab.home)
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("协作") {
                    NotificationCenter.default.post(name: .switchTab, object: RailTab.collaborate)
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("娱乐") {
                    NotificationCenter.default.post(name: .switchTab, object: RailTab.entertainment)
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("工具") {
                    NotificationCenter.default.post(name: .switchTab, object: RailTab.tools)
                }
                .keyboardShortcut("4", modifiers: .command)

                Button("设置") {
                    NotificationCenter.default.post(name: .switchTab, object: RailTab.settings)
                }
                .keyboardShortcut("5", modifiers: .command)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("插入表情与符号…") {
                    NSApp.orderFrontCharacterPalette(nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .control])
            }
        }
    }
}

/// 关闭最后一个窗口不退出 App（聊天工具常驻），⌘Q 才退出。
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 验收钩子：执行助手的进程内自测（不联网，跑完直接退出）。
        if LaunchConfig.flag("agent-selftest") {
            AgentSelfTest.runAndExit()
            return
        }
        // 备份/恢复的加密往返自测（不联网、不写用户数据）。
        if LaunchConfig.flag("backup-selftest") {
            BackupSelfTest.runAndExit()
            return
        }
        // 阅读器分流自测：图集 / 实况不能被背景音乐直链劫持（`--feed-selftest`）。
        if LaunchConfig.flag("feed-selftest") {
            FeedPlanSelfTest.runAndExit()
            return
        }

        // 单实例：双击两次 / 重复 open 时不再叠出第二个窗口，直接把已有窗口叫到前面。
        // （命令行带测试参数的场景除外，那些是一次性任务，不参与窗口管理。）
        if !LaunchConfig.anyFlag {
            let others = NSRunningApplication.runningApplications(
                withBundleIdentifier: Bundle.main.bundleIdentifier ?? "cn.workbench.swift"
            ).filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if let existing = others.first {
                existing.activate(options: [.activateAllWindows])
                NSApp.terminate(nil)
                return
            }
        }

        // 恢复上次的主题选择（跟随系统 / 白天 / 黑夜），要在窗口显示前生效。
        AppearanceMode.applyStored()

        // 固定本 App 的语言为简体中文，让 AppKit 自带的面板（打开/存储/权限提示/菜单项）
        // 一律显示中文，不随系统语言漂移。只写一次，避免每次启动覆盖用户偏好。
        if !UserDefaults.standard.bool(forKey: "wb.lang.pinned") {
            UserDefaults.standard.set(["zh-Hans"], forKey: "AppleLanguages")
            UserDefaults.standard.set(true, forKey: "wb.lang.pinned")
        }

        // 开发/验收用：--open-text=/path、--open-image=/path 直接打开内置查看器（截图验收用）。
        if let path = LaunchConfig.value("open-text") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                NotificationCenter.default.post(name: .openViewer,
                                                object: ViewerRequest.text(url: URL(fileURLWithPath: path)))
            }
        }
        if let path = LaunchConfig.value("open-image") {
            let url = URL(fileURLWithPath: path)
            let urls = FileRead.images(in: url.deletingLastPathComponent())
            let start = urls.firstIndex(of: url) ?? 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                NotificationCenter.default.post(name: .openViewer,
                                                object: ViewerRequest.image(urls: urls.isEmpty ? [url] : urls, start: start))
            }
        }

        // 开发/验收用：--win=1200x860 指定初始窗口尺寸，便于核对不同屏幕/尺寸下的布局。
        if let spec = LaunchConfig.value("win") {
            let parts = spec.lowercased().split(separator: "x")
            if parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    NSApp.windows.first?.setContentSize(NSSize(width: w, height: h))
                    NSApp.windows.first?.center()
                }
            }
        }

        // 验收用：--watch-export 把一起看的服务端部署包导出到下载目录（核对打包是否完整）。
        if LaunchConfig.flag("watch-export") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                do {
                    let url = try WatchDeploy.export()
                    let n = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
                    print("WATCH_EXPORT \(url.path) files=\(n)")
                } catch {
                    print("WATCH_EXPORT failed \(error.localizedDescription)")
                }
                exit(0)
            }
        }

        // 验收用：--watch-export 把一起看的服务端部署包导出到下载目录（核对打包是否完整）。
        if LaunchConfig.flag("watch-export") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                do {
                    let url = try WatchDeploy.export()
                    let n = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
                    print("WATCH_EXPORT \(url.path) files=\(n)")
                } catch {
                    print("WATCH_EXPORT failed \(error.localizedDescription)")
                }
                exit(0)
            }
        }

        // 验收用：--xhs-note=<笔记链接> 直接跑一次详情解析，把结果打到 stdout 后退出。
        // 用来确认「标题是 A、图是 B」的串帖问题真的修好了（不需要手点 UI）。
        if let link = LaunchConfig.value("xhs-note"), !link.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                Task { @MainActor in
                    let detail = await XhsWeb.shared.noteDetail(url: link)
                    let fromLink = XhsWeb.noteId(in: link) ?? "-"
                    if let d = detail {
                        print("XHS_NOTE id=\(fromLink) title=\(d.title) imgs=\(d.images.count) live=\(d.live.compactMap { $0 }.count) video=\(d.videoURL ?? "-")")
                    } else {
                        print("XHS_NOTE id=\(fromLink) nil（没取到，或页面不是这一篇）")
                    }
                    exit(0)
                }
            }
        }

        // 验收用：--watch-test=房间码 --watch-host=127.0.0.1:8787 [--watch-video=URL]
        // 无 UI 地跑一遍客户端加入房间链路，把状态打到 stderr，便于脚本核对。
        if let code = LaunchConfig.value("watch-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                let session = WatchSession.shared
                session.mode = .server
                session.serverAddress = LaunchConfig.value("watch-host") ?? "127.0.0.1:8787"
                session.codeInput = code
                Task { @MainActor in
                    await session.joinRoom()
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    // 可选：顺手切一个片源并播起来，截图能同时验证进度条/倍速/画质。
                    if let video = LaunchConfig.value("watch-video"), session.connected {
                        session.setVideo(video, title: "验收片源")
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        session.report(playing: true, time: 4)
                        try? await Task.sleep(nanoseconds: 800_000_000)
                    }
                    NSLog("WORKBENCH_WATCH connected=\(session.connected) code=\(session.roomCode) "
                          + "users=\(session.users.joined(separator: ",")) video=\(session.videoURL) "
                          + "playing=\(session.playing) pos=\(session.position) speed=\(session.speed) "
                          + "err=\(session.errorText)")
                }
            }
        }

        // 开发/验收用：--place-test=西湖区 打印本地索引命中的前几条，确认「精确到区县」。
        if let q = LaunchConfig.value("place-test") {
            let hits = PlaceIndex.shared.search(q)
            let desc = hits.prefix(3).map { "\($0.display)@\($0.latitude),\($0.longitude)" }.joined(separator: " | ")
            NSLog("WORKBENCH_PLACE_TEST n=\(PlaceIndex.shared.count) q=\(q) hits=\(hits.count) top=\(desc)")
        }

        // 开发/验收用：--reader-follow=<平台>:<链接或 UID>，关注一位作者并落到作品网格。
        //   bilibili:2267573 / douyin:https://v.douyin.com/xxx / xiaohongshu:https://xhslink.cn/xxx / coolapk:2274701
        if let arg = LaunchConfig.value("reader-follow") {
            Task { @MainActor in
                let parts = arg.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let key = parts.count > 1 ? String(parts[0]) : "bilibili"
                let raw = parts.count > 1 ? String(parts[1]) : arg
                let platform = FeedPlatform(rawValue: key) ?? .bilibili
                let author = await FeedsStore.shared.followResolved(platform: platform,
                                                                    rawInput: raw, name: "")
                NSLog("WORKBENCH_READER_FOLLOW platform=\(platform.rawValue) ok=\(author != nil) "
                      + "name=\(author?.name ?? "-") items=\(FeedsStore.shared.items.count)")
            }
        }

        // 开发/验收用：--dump-douyin=<awemeID> 走完整取链（含登录 cookie），打印
        // AVFoundation 对视频的解读（尺寸 / 变换 / 编码 / SAR），并落一帧到 /tmp/dy_frame.png。
        if let id = LaunchConfig.value("dump-douyin") {
            Task { @MainActor in
                NSLog("WORKBENCH_DY dump start id=\(id)")
                guard let raw = await DouyinWeb.shared.playURL(awemeID: id) else {
                    NSLog("WORKBENCH_DY playURL=nil"); exit(3)
                }
                NSLog("WORKBENCH_DY url=\(raw)")
                guard let url = URL(string: raw) else { exit(3) }
                let headers = ["User-Agent": DouyinWeb.mobileUA,
                               "Referer": "https://www.iesdouyin.com/"]
                let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                do {
                    let vTrack = try await asset.loadTracks(withMediaType: .video).first
                    let aCount = (try? await asset.loadTracks(withMediaType: .audio))?.count ?? -1
                    if let t = vTrack {
                        let size = (try? await t.load(.naturalSize)) ?? .zero
                        let transform = (try? await t.load(.preferredTransform)) ?? .identity
                        // SAR 从格式描述扩展里读（像素宽高比），错 SAR 会导致画面被错位拉伸。
                        var sar = "1:1"
                        if let descs = try? await t.load(.formatDescriptions), let d = descs.first,
                           let ext = CMFormatDescriptionGetExtensions(d) as? [String: Any],
                           let dict = ext["SampleDescriptionExtensionAtoms"] as? [String: Any] {
                            sar = "has-ext=\(dict.keys.sorted().joined(separator: ","))"
                        }
                        NSLog("WORKBENCH_DY natural=\(size) transform=\(transform) sar=\(sar) audioTracks=\(aCount)")
                    } else {
                        NSLog("WORKBENCH_DY no video track; audio=\(aCount)")
                    }
                    let gen = AVAssetImageGenerator(asset: asset)
                    gen.appliesPreferredTrackTransform = true
                    gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
                    gen.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
                    gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: CMTime(seconds: 1.5, preferredTimescale: 600))]) { _, cg, _, result, err in
                        if let cg, result == .succeeded {
                            let rep = NSBitmapImageRep(cgImage: cg)
                            if let data = rep.representation(using: .png, properties: [:]) {
                                try? data.write(to: URL(fileURLWithPath: "/tmp/dy_frame.png"))
                                NSLog("WORKBENCH_DY frame saved /tmp/dy_frame.png \(cg.width)x\(cg.height)")
                            }
                        } else {
                            NSLog("WORKBENCH_DY frame err=\(err?.localizedDescription ?? "?") result=\(result.rawValue)")
                        }
                        exit(0)
                    }
                } catch {
                    NSLog("WORKBENCH_DY asset err=\(error)"); exit(4)
                }
            }
        }

        // 开发/验收用：--feeds-refresh 直接跑一遍「抓取全部」，逐作者打印结果，
        // 不依赖 UI 点击（截图验收时点按钮容易点空，查抓取链路用这个更可靠）。
        if LaunchConfig.flag("feeds-refresh") {
            Task { @MainActor in
                await FeedsStore.shared.refreshAll()
                for a in FeedsStore.shared.authors {
                    let s = FeedsStore.shared.state(for: a.id)
                    NSLog("WORKBENCH_FEEDS author=\(a.platform.rawValue)/\(a.name) "
                          + "n=\(FeedsStore.shared.count(for: a.id)) ok=\(s?.ok == true) msg=\(s?.message ?? "-")")
                }
                NSLog("WORKBENCH_FEEDS total=\(FeedsStore.shared.items.count)")
            }
        }

        // 开发/验收用：--douyin-test=<sec_uid 或链接> 只跑一次抖音作者解析，打印作品条数与首条。
        // 加 `--douyin-trace` 会逐轮打印分页状态，排查「抓到一半就停」用。
        if LaunchConfig.value("douyin-trace") != nil { DouyinWeb.trace = true }
        if let raw = LaunchConfig.value("douyin-test") {
            Task { @MainActor in
                do {
                    let sec = await DouyinWeb.shared.resolveSecUID(from: raw) ?? raw
                    let snap = try await DouyinWeb.shared.load(secUID: sec)
                    let first = snap.posts.first.map { "id=\($0.id) cover=\($0.cover != nil) img=\($0.images.count)" } ?? "-"
                    NSLog("WORKBENCH_DOUYIN ok name=\(snap.name) n=\(snap.posts.count) first=\(first)")
                } catch {
                    NSLog("WORKBENCH_DOUYIN fail \(error)")
                }
            }
        }

        // 开发/验收用：--douyin-verify=<sec_uid> 直接打开人工验证窗口。
        if let raw = LaunchConfig.value("douyin-verify") {
            Task { @MainActor in
                let sec = await DouyinWeb.shared.resolveSecUID(from: raw) ?? raw
                DouyinWeb.shared.showVerification(secUID: sec) {
                    NSLog("WORKBENCH_VERIFY done")
                }
            }
        }

        // 开发/验收用：--reader-test=<平台> 打开该平台第一条作品的阅读器，核对布局与控件。
        //   bilibili / douyin / xiaohongshu / coolapk
        if let raw = LaunchConfig.value("reader-test") {
            Task { @MainActor in
                NotificationCenter.default.post(name: .switchTab, object: RailTab.entertainment)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let platform = FeedPlatform(rawValue: raw)
                guard let platform,
                      let item = FeedsStore.shared.items.first(where: { $0.platform == platform }) else {
                    NSLog("WORKBENCH_READER_TEST none platform=\(raw) items=\(FeedsStore.shared.items.count)")
                    return
                }
                NotificationCenter.default.post(name: .openFeedReader, object: item)
                NSLog("WORKBENCH_READER_TEST open platform=\(raw) id=\(item.id) media=\(item.media.rawValue) "
                      + "gallery=\(item.gallery.count) cover=\(item.cover != nil)")
            }
        }

        // 开发/验收用：--ai-test=<问题> 打开 AI 会话并发一句，验证配置与流式回复链路。
        // AI 配置（地址/Key/模型）从 UserDefaults 读；Store 在视图树里，经通知转交。
        if let q = LaunchConfig.value("ai-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                NotificationCenter.default.post(name: .aiTestRequested, object: q)
            }
        }

        // 开发/验收用：--import-source=<json 路径> 导入外部订阅源，验证导入与阅读链路。
        if let path = LaunchConfig.value("import-source") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                let items = FeedsStore.shared.items.filter { $0.platform == .external }.count
                NSLog("WORKBENCH_IMPORT_BEFORE items=\(items)")
                do {
                    let raw = try String(contentsOfFile: path, encoding: .utf8)
                    let r = try FeedsStore.shared.importExternalSource(json: raw)
                    NSLog("WORKBENCH_IMPORT_OK source=\(r.author.name) count=\(r.count) id=\(r.author.id)")
                } catch {
                    NSLog("WORKBENCH_IMPORT_FAIL \(error.localizedDescription)")
                }
            }
        }

        // 开发/验收用：--backup-now 启动后立即执行一次坚果云备份（凭据读设置里的保存值）。
        if LaunchConfig.flag("backup-now") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                NSLog("WORKBENCH_BACKUP_START items=\(BackupPrefs.enabledItems.map(\.rawValue))")
                let ok = await JianguoyunBackupService.shared.runBackup(manual: true)
                NSLog("WORKBENCH_BACKUP_RESULT ok=\(ok) msg=\(JianguoyunBackupService.shared.message)")
            }
        }

        // 开发/验收用：--import-authors=<json 路径> 批量导入关注作者，验证解析与逐条关注链路。
        if let path = LaunchConfig.value("import-authors") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else {
                    NSLog("WORKBENCH_IMPORT_AUTHORS_FAIL 读不到文件 \(path)")
                    return
                }
                let parsed = FeedsStore.parseBatchAuthors(raw)
                NSLog("WORKBENCH_IMPORT_AUTHORS_PARSED entries=\(parsed.entries.count) problems=\(parsed.problems.count)")
                parsed.problems.forEach { NSLog("  ⚠ \($0)") }
                parsed.entries.forEach { NSLog("  → \($0.platform.rawValue) \($0.link) name=\($0.name.isEmpty ? "-" : $0.name)") }
                let r = await FeedsStore.shared.importBatchAuthors(parsed.entries)
                NSLog("WORKBENCH_IMPORT_AUTHORS_DONE added=\(r.added) dup=\(r.duplicated) fail=\(r.failures.count)")
                r.failures.forEach { NSLog("  ✗ \($0)") }
                NSLog("WORKBENCH_IMPORT_AUTHORS authors=\(FeedsStore.shared.authors.count)")
            }
        }

        // 开发/诊断用：--xhs-dump=<uid> 把小红书列表接口原文写盘。
        if let uid = LaunchConfig.value("xhs-dump") {
            Task { @MainActor in
                let url = "https://www.xiaohongshu.com/user/profile/\(uid)"
                let json = await XhsWeb.shared.dumpPosted(profileURL: url)
                try? json.write(toFile: "/tmp/wb_xhs_posted.json", atomically: true, encoding: .utf8)
                NSLog("WORKBENCH_XHS_DUMP bytes=\(json.count)")
            }
        }

        // 开发/诊断用：--douyin-probe=<sec_uid> 在页面内试接口的三种变体，确认抓取上限。
        if let raw = LaunchConfig.value("douyin-probe") {
            Task { @MainActor in
                let sec = await DouyinWeb.shared.resolveSecUID(from: raw) ?? raw
                let json = await DouyinWeb.shared.probeDesktop(secUID: sec)
                try? json.write(toFile: "/tmp/wb_douyin_probe.json", atomically: true, encoding: .utf8)
                NSLog("WORKBENCH_DOUYIN_PROBE bytes=\(json.count) path=/tmp/wb_douyin_probe.json")
            }
        }

        // 开发/诊断用：--douyin-dump=<sec_uid 或链接> 把页面拦到的原始响应写盘，排查字段变化。
        if let raw = LaunchConfig.value("douyin-dump") {
            Task { @MainActor in
                let sec = await DouyinWeb.shared.resolveSecUID(from: raw) ?? raw
                let json = await DouyinWeb.shared.debugCatch(secUID: sec)
                try? json.write(toFile: "/tmp/wb_douyin_catch.json", atomically: true, encoding: .utf8)
                NSLog("WORKBENCH_DOUYIN_DUMP bytes=\(json.count) path=/tmp/wb_douyin_catch.json")
            }
        }

        // 开发/诊断用：--douyin-dump-url=<url> 打开任意页面并吐出拦到的请求。
        if let raw = LaunchConfig.value("douyin-dump-url") {
            Task { @MainActor in
                let json = await DouyinWeb.shared.debugCatch(url: raw)
                try? json.write(toFile: "/tmp/wb_douyin_catch.json", atomically: true, encoding: .utf8)
                NSLog("WORKBENCH_DOUYIN_DUMP_URL bytes=\(json.count)")
            }
        }

        // 开发/诊断用：--douyin-dump-url=<url> 打开任意页面并吐出拦到的请求。
        if let raw = LaunchConfig.value("douyin-dump-url") {
            Task { @MainActor in
                let json = await DouyinWeb.shared.debugCatch(url: raw)
                try? json.write(toFile: "/tmp/wb_douyin_catch.json", atomically: true, encoding: .utf8)
                NSLog("WORKBENCH_DOUYIN_DUMP_URL bytes=\(json.count)")
            }
        }

        // 开发/验收用：--douyin-video=<aweme_id> 单独解析一条视频的直链。
        if let id = LaunchConfig.value("douyin-video") {
            Task { @MainActor in
                let url = await DouyinWeb.shared.playURL(awemeID: id)
                NSLog("WORKBENCH_DOUYIN_VIDEO id=\(id) url=\(url ?? "-")")
            }
        }

        // 开发/验收用：--douyin-test=<链接> 走完「短链解析 → 主页作品」链路并打日志。
        if let raw = LaunchConfig.value("douyin-test") {
            Task { @MainActor in
                guard let sec = await DouyinWeb.shared.resolveSecUID(from: raw) else {
                    NSLog("WORKBENCH_DOUYIN fail resolve raw=\(raw)")
                    return
                }
                NSLog("WORKBENCH_DOUYIN sec=\(sec)")
                do {
                    let snap = try await DouyinWeb.shared.snapshot(secUID: sec)
                NSLog("WORKBENCH_DOUYIN ok name=\(snap.name) fans=\(snap.fans ?? -1) "
                      + "n=\(snap.posts.count) total=\(snap.totalPosts) "
                      + "play=\(snap.posts.first?.playURL?.isEmpty == false) "
                      + "first=\(snap.posts.first?.desc ?? "-")")
                } catch {
                    NSLog("WORKBENCH_DOUYIN fail \(error)")
                }
            }
        }

        // 开发/验收用：--xhs-test=<主页或分享链接> 打印作者资料与笔记条数。
        if let raw = LaunchConfig.value("xhs-test") {
            Task { @MainActor in
                guard let profile = await XhsWeb.shared.resolveProfileURL(from: raw) else {
                    NSLog("WORKBENCH_XHS fail resolve raw=\(raw)")
                    return
                }
                NSLog("WORKBENCH_XHS profile=\(profile.prefix(120))")
                do {
                    let snap = try await XhsWeb.shared.snapshot(profileURL: profile)
                    NSLog("WORKBENCH_XHS ok uid=\(snap.uid) name=\(snap.name) fans=\(snap.fans ?? "-") "
                          + "n=\(snap.notes.count) first=\(snap.notes.first?.title ?? "-")")
                } catch {
                    NSLog("WORKBENCH_XHS fail \(error)")
                }
            }
        }

        // 开发/验收用：--coolapk-test 抓一次编辑精选并打印条数。
        if LaunchConfig.flag("coolapk-test") {
            Task { @MainActor in
                do {
                    let posts = try await CoolapkEditor.fetch()
                    let head = posts.first.map { "\($0.title)｜\($0.author)｜\($0.images.count)图" } ?? "-"
                    NSLog("WORKBENCH_COOLAPK ok n=\(posts.count) first=\(head)")
                } catch {
                    NSLog("WORKBENCH_COOLAPK fail \(error)")
                }
            }
        }

        // 开发/验收用：--bili-test 解析一个 B 站视频的画质列表，确认 DASH 拿到多档。
        if LaunchConfig.flag("bili-test") {
            Task { @MainActor in
                let bvid = ProcessInfo.processInfo.environment["WB_BVID"]
                    ?? FeedsStore.shared.items.first(where: { $0.platform == .bilibili })
                        .flatMap { BilibiliPlay.bvid(in: $0.link) }
                    ?? "BV1GJ411x7h7"
                do {
                    let src = try await BilibiliPlay.resolve(bvid: bvid)
                    let qs = src.qualities.map { "\($0.qn):\($0.label)" }.joined(separator: ",")
                    NSLog("WORKBENCH_BILI ok bvid=\(bvid) n=\(src.qualities.count) def=\(src.defaultQN) "
                          + "audio=\(src.qualities.contains { $0.audio != nil }) mp4=\(src.mp4Fallback != nil) qs=\(qs)")
                } catch {
                    NSLog("WORKBENCH_BILI fail bvid=\(bvid) \(error)")
                }
            }
        }

        // 开发/运维用：--clear-cache 启动即清空本地缓存，并在日志里报告释放体积。
        if LaunchConfig.flag("clear-cache") {
            let freed = DiskCache.shared.clear()
            NSLog("WORKBENCH_CACHE_CLEARED bytes=\(freed)")
        }

        // 保证以普通前台 App 出现（含 Dock 图标与菜单栏）。
        NSApp.setActivationPolicy(.regular)
        // 从终端/脚本直接拉起二进制时不会自动到前台，这里主动激活一次。
        NSApp.activate(ignoringOtherApps: true)

        // 硬件加速：界面走 Core Animation + Metal 合成，
        // 避免滚动长列表时反复在 CPU 上做离屏位图拷贝。
        enableHardwareAcceleration()
    }

    /// 窗口层开启 layer-backed，并让图层异步绘制。
    ///
    /// SwiftUI 自身已用 Metal 渲染，这里的显式设置主要收益是：
    /// NSVisualEffectView / NSGlassEffectView（Liquid Glass）走 GPU 合成，
    /// 滚动长消息列表时命中 `displayLayer:` 快路径，掉帧明显更少。
    private func enableHardwareAcceleration() {
        for window in NSApp.windows {
            guard let content = window.contentView else { continue }
            content.wantsLayer = true
            content.layer?.drawsAsynchronously = true
            content.layer?.allowsGroupOpacity = true
            content.layer?.allowsEdgeAntialiasing = true
            content.layerContentsRedrawPolicy = .onSetNeedsDisplay
        }
    }
}

extension Notification.Name {
    static let switchTab = Notification.Name("switchTab")
    static let openViewer = Notification.Name("openViewer")
    /// 直接打开某条作品的阅读器（验收脚本用，object 为 FeedItem）。
    static let openFeedReader = Notification.Name("openFeedReader")
}
