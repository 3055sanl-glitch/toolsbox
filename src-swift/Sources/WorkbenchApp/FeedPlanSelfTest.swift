import AVFoundation
import Foundation

/// 阅读器分流自测（`--feed-selftest`）。
///
/// 只盯一类真实踩过的坑：**图集 / 实况被当成视频播**。
/// 抖音把图集的背景音乐放在 `video.play_addr`，抓取时若原样塞进 `mediaURL`，
/// 阅读器先命中「直链」分支，就会拿 AVPlayer 去放一首 mp3：黑屏、只有声音，
/// 用户看到的就是「实况图片打不开」。
///
/// 这里用离线数据把分流规则钉死，不联网、不碰用户库。
/// 需要验证真机下载链路时，给环境变量 `WB_LIVE_URL=<片段直链>` 再跑一次。
@MainActor
enum FeedPlanSelfTest {
    private static var pass = 0
    private static var fail = 0

    static func runAndExit() {
        Task { @MainActor in
            await run()
            print("")
            print(fail == 0 ? "✅ 全通过：\(pass) 项" : "❌ 失败 \(fail) 项 / 通过 \(pass) 项")
            exit(fail == 0 ? 0 : 1)
        }
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if ok { pass += 1; print("PASS \(name) \(detail)") }
        else { fail += 1; print("FAIL \(name) \(detail)") }
    }

    private static func run() async {
        let gallery = [
            "https://p3-pic.example.com/a.jpeg",
            "https://p3-pic.example.com/b.jpeg",
            "https://p3-pic.example.com/c.jpeg"
        ]
        // 第二张是真实况，第一、三张是普通图（空串）。
        let live = [
            "",
            "https://www.douyin.com/aweme/v1/play/?video_id=live-sample",
            ""
        ]
        // 最容易出事的老缓存形态：图集 + 音乐直链（mp3）。
        let item = FeedItem(
            id: "author::7714167682991494514",
            sourceId: "author",
            platform: .douyin,
            author: "作者",
            title: "稍纵即逝才显得弥足珍贵",
            link: "https://www.douyin.com/note/7714167682991494514",
            cover: gallery[0],
            summary: "",
            publishedAt: "",
            media: .images,
            mediaURL: "https://sf11-cdn-tos.douyinstatic.com/obj/ies-music/1621015860318349.mp3",
            gallery: gallery,
            live: live
        )

        check("图集条目标为 images", item.media == .images)
        check("标签识别出实况", item.kindText == "实况 · 3 图", item.kindText)

        let model = FeedReaderModel()
        await model.resolve(item)

        var imageCount = 0
        var liveSlots = 0
        var liveHits = 0
        var wrongPlan = ""
        switch model.plan {
        case .images(let urls, let lv):
            imageCount = urls.count
            liveSlots = lv.count
            liveHits = lv.compactMap { $0 }.count
        case .video:
            wrongPlan = "被当成了视频（音乐直链抢在前面）"
        case .bilibili:
            wrongPlan = "被当成了 B 站视频"
        case .text:
            wrongPlan = "被当成了纯文字"
        case .article:
            wrongPlan = "被当成了图文帖"
        case .web:
            wrongPlan = "退回了网页"
        case .external:
            wrongPlan = "退回了外链"
        case .none:
            wrongPlan = "没有产出任何方案"
        }

        check("图集走本地看图（不被音乐直链劫持）", wrongPlan.isEmpty, wrongPlan)
        check("三张图全部进入图集", imageCount == 3, "n=\(imageCount)")
        check("实况槽位与图片对齐", liveSlots == 3, "slots=\(liveSlots)")
        check("只有第二张带动态片段", liveHits == 1, "hits=\(liveHits)")

        // 老缓存里的图集条目（media 还是 .video 但带 gallery）也不能再被音乐骗走。
        var legacy = item
        legacy.media = .video
        let legacyModel = FeedReaderModel()
        await legacyModel.resolve(legacy)
        var legacyOK = false
        if case .images? = legacyModel.plan { legacyOK = true }
        check("老缓存图集仍能进看图模式", legacyOK)

        // 实况片段下载链路（可选，需要真实直链）
        if let raw = ProcessInfo.processInfo.environment["WB_LIVE_URL"], let url = URL(string: raw) {
            let local = await LiveClipCache.shared.local(for: url)
            let size = local
                .flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
            check("实况片段可落盘播放", (local != nil) && size > 4096, "bytes=\(size)")
            if let local {
                // 落盘只是第一步，还得确认 AVPlayer 真能解：有视频轨才算能播。
                let tracks = (try? await AVURLAsset(url: local).loadTracks(withMediaType: .video)) ?? []
                check("片段含视频轨（能被 AVPlayer 解码）", !tracks.isEmpty, "tracks=\(tracks.count)")
            }
        } else {
            print("SKIP 实况片段下载（未设置 WB_LIVE_URL）")
        }
    }
}
