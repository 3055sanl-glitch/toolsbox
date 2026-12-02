import CoreKit
import AVFoundation
import AppKit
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

        // ── 数据层：地址规整 / 时长修复 / 增量合并 / 下载文件名
        check("明文 http 升到 https",
              FeedURL.normalized("http://i1.hdslb.com/bfs/face/a.jpg") == "https://i1.hdslb.com/bfs/face/a.jpg")
        check("协议相对地址补 https",
              FeedURL.normalized("//i0.hdslb.com/x.jpg") == "https://i0.hdslb.com/x.jpg")
        check("小红书头像带 `|` 也能解析",
              FeedURL.url("https://sns-avatar-qc.xhscdn.com/avatar/a.jpg?imageView2/2/w/360|imageMogr2/strip") != nil)
        check("空地址返回 nil", FeedURL.url("   ") == nil)

        check("毫秒误存的时长被修回 30 秒",
              FeedDuration.repaired("500:00", platform: .douyin) == "00:30",
              FeedDuration.repaired("500:00", platform: .douyin) ?? "nil")
        check("正常时长不动", FeedDuration.repaired("12:34", platform: .douyin) == "12:34")
        check("B 站真长视频不被误修", FeedDuration.repaired("100:00", platform: .bilibili) == "100:00")

        // 时长统一格式化：接口原样串（B 站 `length` 实测出现过 `63:7`）
        check("63:7 补零并进位成 1:03:07",
              FeedDuration.display("63:7", platform: .bilibili) == "1:03:07",
              FeedDuration.display("63:7", platform: .bilibili) ?? "nil")
        check("1:3:7 补零成 1:03:07",
              FeedDuration.display("1:3:7", platform: .bilibili) == "1:03:07")
        check("纯秒数 125 → 02:05", FeedDuration.display("125", platform: .bilibili) == "02:05")
        check("15:57 原样保留", FeedDuration.display("15:57", platform: .bilibili) == "15:57")
        check("空时长返回 nil", FeedDuration.display("  ", platform: .bilibili) == nil)
        check("抖音毫秒误存同时被收敛",
              FeedDuration.display("500:00", platform: .douyin) == "00:30")

        // 增量合并：远端删掉的条目保留，同 id 用新数据
        func makeItem(_ id: String, title: String, source: String = "A") -> FeedItem {
            FeedItem(id: id, sourceId: source, platform: .douyin, author: "作者",
                     title: title, link: "https://www.douyin.com/video/\(id)",
                     cover: nil, summary: "", publishedAt: "", media: .video)
        }
        let existing = [makeItem("1", title: "旧一"), makeItem("2", title: "旧二"), makeItem("3", title: "已删")]
        let fetched = [makeItem("1", title: "新一"), makeItem("4", title: "新增")]
        let merged = FeedsStore.merged(existing: existing, fetched: fetched, sourceId: "A")
        check("合并后条数 = 4（旧的保留 + 新的追加）", merged.count == 4, "n=\(merged.count)")
        check("同 id 用新标题", merged.first { $0.id == "1" }?.title == "新一")
        check("远端已删的条目仍在", merged.contains { $0.id == "3" })
        check("新作品被追加", merged.contains { $0.id == "4" })
        let scoped = FeedsStore.merged(existing: [makeItem("9", title: "别家", source: "B")],
                                       fetched: fetched, sourceId: "A")
        check("只合并目标来源（别家不混进来）", scoped.count == 2 && !scoped.contains { $0.sourceId == "B" },
              "n=\(scoped.count)")

        check("下载文件夹名去掉非法字符",
              FeedDownloader.folderName(title: "a/b:c?d*", platform: .douyin) == "抖音-abcd",
              FeedDownloader.folderName(title: "a/b:c?d*", platform: .douyin))
        check("空标题有兜底",
              FeedDownloader.folderName(title: "   ", platform: .bilibili) == "B站-未命名作品")

        // 合并顺序必须确定：列表刷新后条目不能「跳位」，否则点 A 会打开 B
        let once = FeedsStore.merged(existing: existing, fetched: fetched, sourceId: "A").map(\.id)
        let twice = FeedsStore.merged(existing: existing, fetched: fetched, sourceId: "A").map(\.id)
        check("合并顺序确定（两次结果一致）", once == twice, once.joined(separator: ","))
        check("新抓到的排在前面且保序", Array(once.prefix(2)) == ["1", "4"], once.joined(separator: ","))
        check("排序键可比较（同一时间也能定序）",
              FeedsStore.order(makeItem("b", title: "晚"), makeItem("a", title: "早"))
              != FeedsStore.order(makeItem("a", title: "早"), makeItem("b", title: "晚")))

        // 封面：有过界缩放与完整性校验，避免把错误图缓存成「花屏」
        check("过短响应被判定为不完整",
              FeedCache.looksComplete(Data(repeating: 0, count: 100), response: nil) == false)
        let big = NSImage(size: NSSize(width: 2000, height: 1000))
        big.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 2000, height: 1000).fill()
        big.unlockFocus()
        if let jpeg = FeedCache.encodeJPEG(big),
           let back = NSImage(data: jpeg) {
            var rect = CGRect(origin: .zero, size: back.size)
            let cg = back.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            let w = Int(cg?.width ?? 0), h = Int(cg?.height ?? 0)
            check("封面缩到最长边 1080", w == 1080 && h == 540, "\(w)x\(h)")
            check("封面重新编码后体积可控", jpeg.count < 300 * 1024, "\(jpeg.count / 1024) KB")
        } else {
            check("封面缩到最长边 1080", false, "编码失败")
        }

        // 小红书详情必须按 note_id 挑笔记：state 里常同时有几篇，
        // 取第一条会出现「标题是 A、图是 B」——这是用户实测到的问题。
        check("从 /explore/ 取到 note_id",
              XhsWeb.noteId(in: "https://www.xiaohongshu.com/explore/64f0a1b2c3?xsec_token=ABC") == "64f0a1b2c3",
              XhsWeb.noteId(in: "https://www.xiaohongshu.com/explore/64f0a1b2c3?xsec_token=ABC") ?? "nil")
        check("从 /discovery/item/ 取到 note_id",
              XhsWeb.noteId(in: "https://www.xiaohongshu.com/discovery/item/65aa11bb") == "65aa11bb")
        check("主页链接取不到 note_id（应当放弃详情页）",
              XhsWeb.noteId(in: "https://www.xiaohongshu.com/user/profile/5f0c1") == nil)
        check("query 里的 noteId 也能取到",
              XhsWeb.noteId(in: "https://www.xiaohongshu.com/note?noteId=66cc22dd&x=1") == "66cc22dd")
        check("id 会以 JSON 字符串注入脚本",
              XhsWeb.extractScript(noteId: "65aa11bb").contains("\"65aa11bb\""))
        check("没有 id 时脚本退化为 null",
              XhsWeb.extractScript(noteId: nil).contains("var want = null;"))
        check("脚本会回填实际笔记 id（双重校验）",
              XhsWeb.extractScript(noteId: "abc").contains("out.nid = idOf"))

        // 布局里出现「已下架的小组件」时，只跳过那一条，别把整份布局回退默认
        let layoutJSON = #"""
        [{"kind":"todo","size":"wide"},{"kind":"poem","size":"wide"},
         {"kind":"feeds","size":"huge"},{"kind":"todo","size":"square"}]
        """#.data(using: .utf8)!
        let parsed = HubLayoutStore.decode(layoutJSON)
        check("下架的小组件只跳过自己", parsed.map(\.kind) == [.todo, .feeds],
              parsed.map(\.kind.rawValue).joined(separator: ","))
        check("非法尺寸回落默认", parsed.last?.size == HubWidgetKind.feeds.defaultSize,
              parsed.last?.size.rawValue ?? "nil")
        check("重复项只保留第一个", parsed.filter { $0.kind == .todo }.count == 1)

        // v6.27/v6.29：旧尺寸一路迁移到「横向跨度 × 纵向行数」
        let legacySizesJSON = #"""
        [{"kind":"todo","size":"square"},{"kind":"feeds","size":"wide"},{"kind":"memo","size":"tall"}]
        """#.data(using: .utf8)!
        let legacyParsed = HubLayoutStore.decode(legacySizesJSON)
        check("旧尺寸映射：square→2×1", legacyParsed.first?.size == HubWidgetSize(w: 2, h: 1),
              legacyParsed.first?.size.rawValue ?? "nil")
        check("旧尺寸映射：wide→3×1", legacyParsed.dropFirst().first?.size == HubWidgetSize(w: 3, h: 1),
              legacyParsed.dropFirst().first?.size.rawValue ?? "nil")
        check("旧尺寸映射：tall→4×1", legacyParsed.last?.size == HubWidgetSize(w: 4, h: 1),
              legacyParsed.last?.size.rawValue ?? "nil")
        check("v6.27 的 s1~s4 继续认识",
              HubWidgetSize(legacyRaw: "s1") == HubWidgetSize(w: 1, h: 1)
                  && HubWidgetSize(legacyRaw: "s4") == HubWidgetSize(w: 4, h: 1))

        // v6.29：尺寸边界钳制 —— 横向 1~4、纵向 1~2、总格数 ≤4（方形 2×2 封顶）
        let clamped = [HubWidgetSize(w: 9, h: 5), HubWidgetSize(w: 3, h: 2),
                       HubWidgetSize(w: 0, h: 0), HubWidgetSize(w: 2, h: 2), HubWidgetSize(w: 4, h: 2)]
        check("边界钳制：总格数不超过 4", clamped.allSatisfy { $0.cells <= 4 },
              clamped.map { $0.rawValue }.joined(separator: " "))
        check("越界钳到有效档", clamped[0] == HubWidgetSize(w: 4, h: 1) && clamped[2] == HubWidgetSize(w: 1, h: 1),
              clamped[0].rawValue + "/" + clamped[2].rawValue)

        // v6.29：货架式装箱 —— 竖两行的卡要占住下一行，后面的卡能绕开空位
        let tile22 = HubWidgetItem(.memo, HubWidgetSize(w: 2, h: 2))
        let tileTodo = HubWidgetItem(.todo, HubWidgetSize(w: 2, h: 1))
        let tileFeeds = HubWidgetItem(.feeds, HubWidgetSize(w: 2, h: 1))
        let packed = HubGrid.pack([tile22, tileTodo, tileFeeds])
        let memoOK = packed["memo"] == HubGridPos(col: 0, row: 0)
        let todoOK = packed["todo"] == HubGridPos(col: 2, row: 0)
        let packedText = packed
            .map { "\($0.key)@\($0.value.col),\($0.value.row)" }
            .sorted()
            .joined(separator: " ")
        check("装箱：2×2 占左上，右侧顺延", memoOK && todoOK, packedText)
        let feedsPos = packed["feeds"]
        check("装箱：被 2×2 挡住的位置绕到下一行右侧", feedsPos == HubGridPos(col: 2, row: 1),
              feedsPos.map { "\($0.col),\($0.row)" } ?? "nil")
        let tileFull = HubWidgetItem(.todo, HubWidgetSize(w: 4, h: 1))
        let packedFull = HubGrid.pack([tileFull, tile22])
        check("装箱：整行卡占满一行，下一张下移", packedFull["memo"] == HubGridPos(col: 0, row: 1))

        // v6.30：排版内核已下沉 CoreKit（纯逻辑层）。壳层与内核同源，直接断言内核行为。
        let clampedCore = CoreGrid.clampSize(w: 9, h: 5)
        check("CoreKit 钳制：9×5 → 4×1", clampedCore.w == 4 && clampedCore.h == 1,
              "\(clampedCore.w)x\(clampedCore.h)")
        let coreA = CoreGrid.Tile(id: "a", w: 2, h: 2)
        let coreB = CoreGrid.Tile(id: "b", w: 2, h: 1)
        let coreC = CoreGrid.Tile(id: "c", w: 2, h: 1)
        let corePack = CoreGrid.pack([coreA, coreB, coreC])
        let coreAOK = corePack["a"] == HubGridPos(col: 0, row: 0)
        let coreCOK = corePack["c"] == HubGridPos(col: 2, row: 1)
        check("CoreKit 装箱与壳层同源", coreAOK && coreCOK,
              corePack.map { "\($0.key)@\($0.value.col),\($0.value.row)" }.sorted().joined(separator: " "))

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
