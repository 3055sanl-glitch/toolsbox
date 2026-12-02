import AppKit
import WebKit
import CryptoKit

// MARK: - 通用串行闸门

/// 一个离屏 WebView 一次只能跑一页，多个作者/多个平台要排队。
/// 抓取期间页面在跑 JS 挑战，并发加载只会互相抢资源、都变慢。
actor WebGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func unlock() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

// MARK: - 小红书

struct XhsNote: Hashable {
    var id: String
    var isVideo: Bool
    var title: String
    var cover: String
    var likes: String
    /// 匿名态拿不到笔记页（会跳验证码），有 note_id + token 才拼得出可打开的链接。
    var openURL: String?
}

struct XhsSnapshot {
    var uid: String
    var name: String
    var avatar: String?
    var fans: String?
    var bio: String?
    var ip: String?
    var notes: [XhsNote]
}

/// 小红书主页。
///
/// 匿名访问时笔记列表由页面自己发 `/api/sns/web/v1/user_posted` 拉取，
/// 作者资料来自 `/api/sns/web/v1/user/otherinfo`。两个接口都带 `x-s` 签名，
/// 纯 HTTP 拼不出来 —— 和抖音同一套思路：开离屏 WebView 让页面自己请求，
/// 注入钩子把它发出去的响应录下来，再在页面内解析成精简结构回传。
///
/// 已知边界：**笔记详情页**匿名会被 `website-login/captcha` 拦下，
/// 且列表里的 `data-note-id` 是空的，所以只做「作者 + 作品列表」，
/// 卡片点开走「封面 + 说明 + 去 App/网页看」这种降级阅读态。
@MainActor
final class XhsWeb: NSObject {
    static let shared = XhsWeb()

    enum Failure: Error {
        case badLink
        case timeout
        case empty

        var message: String {
            switch self {
            case .badLink: return "没认出这个小红书链接：请粘作者主页或 xhslink.cn 分享链接"
            case .timeout: return "小红书主页加载超时：网络慢或被风控，稍后再试"
            case .empty: return "这位作者暂时没有公开笔记"
            }
        }
    }

    private static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"

    private static let hook = #"""
    (function(){
      if (window.__wbXhs) { return; }
      window.__wbXhs = { posted: '', info: '', feed: '' };
      function note(u, t){
        try {
          var s = String(u || '');
          if (s.indexOf('user_posted') >= 0) window.__wbXhs.posted = t;
          else if (s.indexOf('otherinfo') >= 0) window.__wbXhs.info = t;
          else if (s.indexOf('/feed') >= 0 || s.indexOf('note_detail') >= 0) window.__wbXhs.feed = t;
        } catch (e) {}
      }
      var oo = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(m, u){ this.__u = u; return oo.apply(this, arguments); };
      var os = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(){
        var x = this;
        x.addEventListener('load', function(){ note(x.__u || '', x.responseText || ''); });
        return os.apply(this, arguments);
      };
      if (window.fetch) {
        var of = window.fetch;
        window.fetch = function(input){
          var u = (typeof input === 'string') ? input : ((input && input.url) || '');
          return of.apply(this, arguments).then(function(r){
            try { r.clone().text().then(function(t){ note(u, t); }).catch(function(){}); } catch (e) {}
            return r;
          });
        };
      }
    })();
    """#

    /// 页面内解析：资料走接口，卡片走 DOM（DOM 里的封面已经带好了 CDN 参数）。
    private static let extract = #"""
    (function(){
      var out = { name: '', avatar: '', fans: '', bio: '', ip: '', uid: '', notes: [], dom: 0, api: 0 };
      // 首选：首屏 SSR 里的 profile.userInfo（不用等 XHR，最稳）
      try {
        var st = window.__INITIAL_STATE__ || {};
        var ui = (st.profile || {}).userInfo || {};
        if (ui.nickname) {
          out.name = ui.nickname;
          out.fans = ui.fans || '';
          // 头像：资料页大图是 imageb，images 是小图，两个都试；
          // 访客态下两个字段都可能为空，后面还有 DOM 兜底。
          out.avatar = ui.imageb || ui.images || '';
          out.bio = ui.desc || '';
        }
      } catch (e) {}
      try {
        var info = window.__wbXhs && window.__wbXhs.info;
        if (info) {
          var d = (JSON.parse(info).data) || {};
          var b = d.basic_info || {};
          if (!out.name) out.name = b.nickname || '';
          if (!out.avatar) out.avatar = b.imageb || b.images || '';
          if (!out.bio) out.bio = b.desc || '';
          out.ip = b.ip_location || '';
          (d.interactions || []).forEach(function(x){
            if (x.type === 'fans') out.fans = x.count || '';
          });
        }
      } catch (e) {}
      try {
        var parts = location.pathname.split('/');
        out.uid = parts[parts.length - 1] || '';
      } catch (e) {}

      // 列表接口：补齐 type / 点赞 / 封面（DOM 没有点赞数）
      var apiNotes = [];
      try {
        var posted = window.__wbXhs && window.__wbXhs.posted;
        if (posted) {
          var j = JSON.parse(posted);
          apiNotes = ((j.data || {}).notes) || [];
        }
      } catch (e) {}
      out.api = apiNotes.length;

      var secs = document.querySelectorAll('section.note-item, .note-item');
      out.dom = secs.length;
      for (var i = 0; i < secs.length; i++) {
        var sec = secs[i];
        var img = sec.querySelector('img');
        var domCover = img ? (img.currentSrc || img.getAttribute('src') || '') : '';
        var isVideo = !!sec.querySelector('.play-icon, .video-icon');
        var a = sec.querySelector('a.cover') || sec.querySelector('a[href*="/explore/"]');
        var href = a ? (a.getAttribute('href') || '') : '';
        var nid = sec.getAttribute('data-note-id') || '';
        var tok = '';
        var ti = href.indexOf('xsec_token=');
        if (ti >= 0) {
          tok = href.slice(ti + 11).split('&')[0];
        }
        var title = '';
        var cap = sec.querySelector('.footer .title, .title');
        if (cap) title = (cap.textContent || '').trim();
        var likes = '';
        var lk = sec.querySelector('.like-wrapper .count, .count');
        if (lk) likes = (lk.textContent || '').trim();

        // 接口里按顺序对齐，title / likes / 封面都能补上
        var api = apiNotes[i] || {};
        if (!title) title = api.display_title || '';
        if (!likes) likes = ((api.interact_info || {}).liked_count) || '';
        if (!isVideo) isVideo = (api.type === 'video');

        // 封面清晰度：列表 API 的 info_list 里 WB_DFT 才是正文清晰度，
        // 首页卡片上的 <img> 有时只是 prv 预览图（几 KB，放大就是马赛克）。
        var apiCover = '';
        try {
          var il = ((api.cover || {}).info_list) || [];
          for (var k = 0; k < il.length; k++) {
            if (il[k].image_scene === 'WB_DFT') { apiCover = il[k].url; break; }
          }
          if (!apiCover && il.length) apiCover = il[il.length - 1].url;
        } catch (e) {}
        var cover = apiCover || domCover;
        if (cover.indexOf('_prv_') >= 0 && apiCover) cover = apiCover;
        // 接口给的是 http 绝对地址，App 里 ATS 不许明文 http，统一升成 https。
        cover = cover.replace(/^http:\/\//, 'https://');
        if (!cover) continue;

        var open = '';
        if (nid) {
          open = 'https://www.xiaohongshu.com/explore/' + nid + (tok ? ('?xsec_token=' + tok) : '');
        }
        out.notes.push({ id: nid, v: isVideo, t: title, c: cover, l: likes, o: open });
      }

      // 兜底：WKWebView 里 __INITIAL_STATE__ 会被 hydration 清掉，用标题与可见文本捞昵称/粉丝。
      try {
        if (!out.name && document.title) {
          var t0 = document.title;
          var sep = t0.indexOf(' - ');
          out.name = (sep > 0 ? t0.slice(0, sep) : t0).trim();
        }
        if (!out.fans) {
          var txt = (document.body.innerText || '').replace(/\s+/g, ' ');
          var fm = txt.match(/粉丝\s*([0-9]+(?:\.[0-9]+)?[万千]?)/);
          if (fm) out.fans = fm[1];
        }
        // 头像 DOM 兜底：资料页头像必然从小红书头像 CDN 出（src 含 sns-avatar）。
        // 懒加载时 src 还是占位图，真实地址在 data-src / srcset 里，这里一并取。
        if (!out.avatar) {
          var av = document.querySelector('.user-avatar img, .avatar-item img, .info-detail img, img[src*="sns-avatar"], img[data-src*="sns-avatar"]');
          if (av) {
            var cand = [av.currentSrc, av.getAttribute('src'), av.getAttribute('data-src'), av.getAttribute('srcset')];
            for (var ci = 0; ci < cand.length; ci++) {
              var v = String(cand[ci] || '').split(' ')[0];
              if (v.indexOf('sns-avatar') >= 0) { out.avatar = v; break; }
            }
          }
        }
        if (out.avatar) out.avatar = out.avatar.replace(/^http:\/\//, 'https://');
      } catch (e) {}
      return JSON.stringify(out);
    })();
    """#

    private static let extractWithToken = #"""
    (function(){
      var out = { name: '', avatar: '', fans: '', bio: '', ip: '', uid: '', notes: [] };
      try {
        var info = window.__wbXhs && window.__wbXhs.info;
        if (info) {
          var d = (JSON.parse(info).data) || {};
          var b = d.basic_info || {};
          out.name = b.nickname || '';
          out.avatar = b.imageb || b.images || '';
          out.bio = b.desc || '';
          out.ip = b.ip_location || '';
          (d.interactions || []).forEach(function(x){
            if (x.type === 'fans') out.fans = x.count || '';
          });
        }
      } catch (e) {}
      try {
        var parts = location.pathname.split('/');
        out.uid = parts[parts.length - 1] || '';
      } catch (e) {}
      try {
        var posted = window.__wbXhs && window.__wbXhs.posted;
        if (posted) {
          var j = JSON.parse(posted);
          var list = ((j.data || {}).notes) || [];
          var tq = '';
          var q = location.search;
          var ti = q.indexOf('xsec_token=');
          if (ti >= 0) tq = q.slice(ti + 11).split('&')[0];
          for (var i = 0; i < list.length; i++) {
            var n = list[i];
            var cover = '';
            var il = ((n.cover || {}).info_list) || [];
            for (var k = 0; k < il.length; k++) {
              if (il[k].image_scene === 'WB_DFT') { cover = il[k].url; break; }
            }
            if (!cover && il.length) cover = il[0].url;
            if (!cover) continue;
            var nid = n.note_id || '';
            var tok = n.xsec_token || tq;
            var open = nid ? ('https://www.xiaohongshu.com/explore/' + nid + (tok ? ('?xsec_token=' + tok) : '')) : '';
            out.notes.push({ id: nid, v: n.type === 'video', t: n.display_title || '',
                             c: cover, l: ((n.interact_info || {}).liked_count) || '', o: open });
          }
        }
      } catch (e) {}
      return JSON.stringify(out);
    })();
    """#

    private var webView: WKWebView?
    /// 小红书页面也会往 App scheme 跳，拦掉免得弹系统框。
    private let schemeGuard = SchemeGuard()
    private var host: NSWindow?
    private var usingLoginStore = false
    private let gate = WebGate()
    /// 笔记详情专用 WebView / 闸门：和主页列表彻底分开，
    /// 否则「后台刷作者主页」会把「点开一篇笔记」堵在同一把锁后面，等十几秒是常态。
    private var detailView: WKWebView?
    private let detailGuard = SchemeGuard()
    private var detailHost: NSWindow?
    private var detailPersistent: Bool?
    private let detailGate = WebGate()
    private var cache: [String: (snap: XhsSnapshot, at: Date)] = [:]

    /// 分享短链 → 带 `xsec_token` 的主页地址。匿名访问全靠这个 token，丢了就是空白页。
    func resolveProfileURL(from raw: String) async -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if text.contains("xiaohongshu.com/user/profile/") {
            return text.hasPrefix("http") ? text : "https://" + text
        }

        guard let url = Self.firstURL(in: text) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let final = resp.url?.absoluteString,
              final.contains("/user/profile/") else { return nil }
        return final
    }

    func snapshot(profileURL: String) async throws -> XhsSnapshot {
        if let hit = cache[profileURL], Date().timeIntervalSince(hit.at) < 180 { return hit.snap }

        await gate.lock()
        do {
            let snap = try await load(profileURL)
            cache[profileURL] = (snap, Date())
            await gate.unlock()
            return snap
        } catch {
            await gate.unlock()
            throw error
        }
    }

    /// 诊断用：把列表接口原文吐出来，看封面的字段结构。
    func dumpPosted(profileURL: String) async -> String {
        guard let url = URL(string: profileURL) else { return "{}" }
        let view = ensureWebView()
        view.evaluateJavaScript("window.__wbXhs = { posted: '', info: '', feed: '' };") { _, _ in }
        view.load(URLRequest(url: url))
        for _ in 0..<24 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let raw = await view.evaluateJavaScriptAsync("(window.__wbXhs||{}).posted||''"),
               raw.count > 100 { return raw }
        }
        return "{}"
    }

    // MARK: 笔记详情（本地震读器用）

    struct NoteDetail {
        var images: [String]
        /// 与 `images` 一一对应的动图 / 实况片段（空串 = 这张是静态图）。
        var live: [String?]
        var videoURL: String?
        var title: String
        var desc: String
    }

    /// 从笔记链接里取 note_id：`/explore/<id>`、`/discovery/item/<id>`、`/item/<id>`。
    /// 取不到返回 nil —— 这时宁可不开详情页，也不要靠「state 里第一条」瞎猜。
    static func noteId(in url: String) -> String? {
        let patterns = ["/explore/([0-9a-zA-Z]+)", "/discovery/item/([0-9a-zA-Z]+)", "/item/([0-9a-zA-Z]+)"]
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p),
               let m = re.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
               let r = Range(m.range(at: 1), in: url) {
                return String(url[r])
            }
        }
        // 少数分享链接把 id 放在 query 里：?noteId=xxx / ?note_id=xxx
        if let comps = URLComponents(string: url) {
            for key in ["noteId", "note_id", "noteid"] {
                if let v = comps.queryItems?.first(where: { $0.name == key })?.value, !v.isEmpty {
                    return v
                }
            }
        }
        return nil
    }

    /// 页面内解析：三路兜底，从快到慢 ——
    /// 1. `__INITIAL_STATE__.note.noteDetailMap`：SSR 首屏就带全套图，不用等 XHR，最快；
    /// 2. 拦到的 `/api/sns/web/v1/feed` 响应（带签名，字段最全）；
    /// 3. DOM 轮播图 + `<video>`（接口被风控时最后的活路）。
    ///
    /// **必须按 note_id 精确匹配**：详情页的 state 里经常同时躺着好几篇笔记
    /// （当前这篇 + 推荐 / 上一次浏览的缓存），旧实现直接取 `Object.keys(map)[0]`，
    /// 于是「标题是 A、图是 B」—— 小红书最常见的串帖现象就是这么来的。
    private static let extractNote = #"""
    (function(){
      var out = { imgs: [], live: [], v: '', t: '', d: '', nid: '' };
      var want = __WANT__;
      function best(u){ return String(u || '').replace(/^http:\/\//, 'https://'); }
      function idOf(v){
        v = v || {};
        var n = v.note || v.note_card || v.noteCard || v;
        return String(n.note_id || n.noteId || n.id || v.note_id || '');
      }
      function pickInfo(list){
        var u = '';
        for (var i = 0; i < (list || []).length; i++) {
          var it = list[i] || {};
          var scene = it.image_scene || it.imageScene;
          if (scene === 'WB_DFT') { u = it.url || ''; break; }
        }
        if (!u && list && list.length) u = (list[list.length - 1] || {}).url || '';
        return u;
      }
      function liveOf(item){
        // 小红书动图：image_list[i].live_photo 为 true，动态流在 stream / video 里。
        var lp = item.live_photo || item.livePhoto;
        if (!lp) return '';
        var src = item.stream || item.video || {};
        var media = src.media || src;
        var st = media.stream || media;
        var all = (st.h264 || []).concat(st.avc || [], st.h265 || [], st.hevc || []);
        for (var i = 0; i < all.length; i++) {
          var m = all[i].master_url || (all[i].masterUrl) || ((all[i].backup_urls || [])[0]) || '';
          if (m) return best(m);
        }
        return best(src.master_url || src.url || '');
      }
      function absorb(n){
        if (!n) return;
        if (!out.t) out.t = n.title || '';
        if (!out.d) out.d = n.desc || n.description || '';
        var il = n.image_list || n.imageList || [];
        if (!out.imgs.length && il.length) {
          for (var i = 0; i < il.length; i++) {
            var it = il[i] || {};
            var u = it.url_default || it.urlDefault || pickInfo(it.info_list || it.infoList);
            if (u) { out.imgs.push(best(u)); out.live.push(liveOf(it)); }
          }
        }
        if (!out.v) {
          var v = n.video || {};
          var media = v.media || {};
          var st = media.stream || {};
          var all = (st.h264 || []).concat(st.avc || [], st.h265 || [], st.hevc || []);
          for (var s = 0; s < all.length; s++) {
            var mu = all[s].master_url || all[s].masterUrl || ((all[s].backup_urls || [])[0]) || '';
            if (mu) { out.v = best(mu); break; }
          }
        }
      }
      // ① SSR —— 只认 note_id 对得上的那条
      try {
        var nt = (window.__INITIAL_STATE__ || {}).note || {};
        var map = nt.noteDetailMap || nt.note_detail_map || {};
        var keys = Object.keys(map);
        var picked = null;
        for (var k = 0; k < keys.length; k++) {
          var v = map[keys[k]] || {};
          if (want) {
            if (idOf(v) === want || keys[k] === want) { picked = v; break; }
          } else if (keys.length === 1) {
            // 拿不到 note_id 时才允许「只有一条就用它」这种保守退化
            picked = v;
          }
        }
        if (picked) { out.nid = idOf(picked); absorb(picked.note || picked.note_card || picked.noteCard); }
      } catch (e) {}
      // ② 拦截到的详情接口 —— 同样按 id 过滤（items 里常混着推荐位）
      try {
        var raw = window.__wbXhs && window.__wbXhs.feed;
        if (raw && !out.imgs.length) {
          var items = ((JSON.parse(raw).data || {}).items) || [];
          for (var j = 0; j < items.length; j++) {
            var it = items[j] || {};
            if (want) {
              var iid = String(it.id || idOf(it.note_card || it.noteCard || {}) || '');
              if (iid !== want) continue;
            }
            out.nid = String(it.id || idOf(it.note_card || it.noteCard || {}) || '');
            absorb(it.note_card || it.noteCard || it);
            if (out.imgs.length) break;
          }
        }
      } catch (e) {}
      // ③ DOM —— 只有当前页确实在展示**这一篇**时才用
      //    （地址栏里还带着这个 note_id，说明没被重定向去首页 / 别的笔记）
      if (!out.imgs.length && (!want || location.href.indexOf(want) >= 0)) {
        try {
          var list = document.querySelectorAll('.note-slider img, .media-container img, .note-detail img, .swiper-slide img');
          for (var q = 0; q < list.length; q++) {
            var src = list[q].currentSrc || list[q].getAttribute('src') || '';
            if (src.indexOf('http') === 0 && src.indexOf('avatar') < 0 && src.indexOf('logo') < 0) {
              out.imgs.push(best(src));
            }
          }
        } catch (e) {}
      }
      if (!out.v && (!want || location.href.indexOf(want) >= 0)) {
        try {
          var vd = document.querySelector('video');
          var vs = vd ? (vd.getAttribute('src') || (vd.querySelector('source') || {}).src || '') : '';
          if (vs.indexOf('http') === 0) out.v = vs;
        } catch (e) {}
      }
      // 没有动图的位置补空串，保证与 imgs 一一对齐
      while (out.live.length < out.imgs.length) out.live.push('');
      return JSON.stringify(out);
    })()
    """#

    private struct RawNoteDetail: Decodable {
        let imgs: [String]
        let live: [String]?
        let v: String
        let t: String
        let d: String
        /// 页面实际给出的是哪一篇（用于最后一道「不是这篇就丢弃」的闸门）。
        let nid: String?
    }

    /// 把 note_id 以 JS 字面量形式塞进解析脚本；取不到 id 时给 `null`（退化为保守模式）。
    static func extractScript(noteId: String?) -> String {
        var literal = "null"
        if let noteId, !noteId.isEmpty,
           let data = try? JSONEncoder().encode(noteId),
           let quoted = String(data: data, encoding: .utf8) {
            literal = quoted
        }
        return extractNote.replacingOccurrences(of: "__WANT__", with: literal)
    }

    /// 读一篇笔记的完整内容（整组图片 / 动图 / 视频直链 / 标题正文）。
    ///
    /// 以前是「一个 WebView 串行 + 每 1 秒轮询 + 20 秒上限」：详情页要跟主页刷新抢同一把锁，
    /// 用户点开一篇笔记经常要等十几秒，超时就退回网页 —— 看起来就像「没走本地阅读器」。
    /// 现在：详情用**独立 WebView**（不再和主页刷新互斥）、优先读 SSR、350ms 轮询、12 秒封顶，
    /// 失败也记 45 秒，避免同一条反复卡。
    func noteDetail(url raw: String) async -> NoteDetail? {
        if let hit = noteCache[raw], Date().timeIntervalSince(hit.at) < 600 {
            return hit.detail
        }
        if let miss = noteMiss[raw], Date().timeIntervalSince(miss) < 45 {
            return nil
        }
        guard let url = URL(string: raw) else { return nil }

        // 期望的 note_id：解析脚本按它挑，挑不到就宁可不返回（绝不张冠李戴）。
        let want = Self.noteId(in: raw)
        let script = Self.extractScript(noteId: want)

        await detailGate.lock()
        defer { Task { await detailGate.unlock() } }

        let view = ensureDetailView()
        view.evaluateJavaScript("window.__wbXhs = { posted: '', info: '', feed: '' };") { _, _ in }
        view.load(URLRequest(url: url))

        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 350_000_000)
            // 撞验证码 / 登录墙：再等也不会出内容，直接认输，让人看兜底。
            if let now = view.url?.absoluteString,
               now.contains("captcha") || now.contains("website-login") {
                break
            }
            guard let json = await view.evaluateJavaScriptAsync(script),
                  let data = json.data(using: .utf8),
                  let d = try? JSONDecoder().decode(RawNoteDetail.self, from: data) else { continue }
            // 地址栏已经飘走（被重定向去首页/别的笔记）→ 这一轮的数据不可信。
            if let want, let now = view.url?.absoluteString, !now.contains(want) { continue }
            // 解析脚本认领的 note_id 也必须对得上：双重校验，宁可返回空也不张冠李戴。
            if let want, let got = d.nid, !got.isEmpty, got != want { continue }
            if !d.imgs.isEmpty || !d.v.isEmpty {
                let imgs = d.imgs.compactMap { FeedURL.normalized($0) }
                let rawLive = d.live ?? []
                let live: [String?] = imgs.indices.map { i in
                    guard i < rawLive.count, !rawLive[i].isEmpty else { return nil }
                    return FeedURL.normalized(rawLive[i])
                }
                guard !imgs.isEmpty || !d.v.isEmpty else { continue }
                let detail = NoteDetail(images: imgs,
                                        live: live,
                                        videoURL: FeedURL.normalized(d.v.isEmpty ? nil : d.v),
                                        title: d.t,
                                        desc: d.d)
                noteCache[raw] = (detail, Date())
                noteMiss[raw] = nil
                return detail
            }
        }
        noteMiss[raw] = Date()
        return nil
    }

    private var noteCache: [String: (detail: NoteDetail, at: Date)] = [:]
    /// 失败短缓存：同一条笔记 45 秒内不重复开页面。
    private var noteMiss: [String: Date] = [:]

    private func load(_ profileURL: String) async throws -> XhsSnapshot {
        guard let url = URL(string: profileURL) else { throw Failure.badLink }
        let view = ensureWebView()
        view.evaluateJavaScript("window.__wbXhs = { posted: '', info: '', feed: '' };") { _, _ in }
        view.load(URLRequest(url: url))

        // 首屏要跑完签名脚本 + 两次 XHR，实测 8~14 秒；给 30 秒兜住慢网络。
        let deadline = Date().addingTimeInterval(30)
        var best: XhsSnapshot?
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let json = await view.evaluateJavaScriptAsync(Self.extract),
                  let data = json.data(using: .utf8),
                  let raw = try? JSONDecoder().decode(Raw.self, from: data) else { continue }

            let snap = XhsSnapshot(uid: raw.uid,
                                   name: raw.name,
                                   avatar: raw.avatar.isEmpty ? nil : raw.avatar,
                                   fans: raw.fans.isEmpty ? nil : raw.fans,
                                   bio: raw.bio.isEmpty ? nil : raw.bio,
                                   ip: raw.ip.isEmpty ? nil : raw.ip,
                                   notes: raw.notes.compactMap { n in
                                       guard !n.c.isEmpty else { return nil }
                                       return XhsNote(id: n.id,
                                                      isVideo: n.v,
                                                      title: n.t,
                                                      cover: n.c,
                                                      likes: n.l,
                                                      openURL: n.o.isEmpty ? nil : n.o)
                                   })
            // DOM 首屏比列表接口早到，此时封面还是 `!prv_1` 预览图（几 KB，放大就是马赛克）。
            // 所以接口没回来时先记成兜底，继续等真正的 WB_DFT 封面。
            if !snap.notes.isEmpty, raw.api > 0 { return snap }
            if best == nil, !snap.notes.isEmpty { best = snap }
            else if best == nil, !snap.name.isEmpty { best = snap }
        }
        if let best, !best.name.isEmpty { return best }
        throw Failure.timeout
    }

    private func ensureWebView() -> WKWebView {
        // 登录后换成平台专属持久存储：页面看到真人会话，笔记列表与详情都能读；
        // 未登录仍用一次性存储（每次都是「第一次访问」，页面才会重新发请求）。
        let logged = LoginStore.shared.isLoggedIn(.xiaohongshu)
        if let wv = webView, logged == usingLoginStore { return wv }
        if webView != nil {
            webView = nil
            host?.orderOut(nil)
            host = nil
        }
        usingLoginStore = logged
        let pair = Self.makeWebView(persistent: logged, guardObject: schemeGuard)
        webView = pair.view
        host = pair.window
        return pair.view
    }

    /// 笔记详情专用：独立存储态、独立闸门，不占主页列表那把锁。
    private func ensureDetailView() -> WKWebView {
        let logged = LoginStore.shared.isLoggedIn(.xiaohongshu)
        if let wv = detailView, detailPersistent == logged { return wv }
        if detailView != nil {
            detailView = nil
            detailHost?.orderOut(nil)
            detailHost = nil
        }
        detailPersistent = logged
        let pair = Self.makeWebView(persistent: logged, guardObject: detailGuard)
        detailView = pair.view
        detailHost = pair.window
        return pair.view
    }

    /// 离屏 WebView + 宿主窗口（两处共用同一套配置，UA / 存储态必须一致）。
    private static func makeWebView(persistent: Bool,
                                    guardObject: SchemeGuard) -> (view: WKWebView, window: NSWindow) {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = persistent ? LoginStore.shared.dataStore(for: .xiaohongshu) : .nonPersistent()
        cfg.applicationNameForUserAgent =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15"
        cfg.userContentController.addUserScript(
            WKUserScript(source: hook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 1400), configuration: cfg)
        wv.navigationDelegate = guardObject
        wv.setValue(false, forKey: "drawsBackground")

        let win = NSWindow(contentRect: NSRect(x: OffscreenPin.anchor.x, y: OffscreenPin.anchor.y,
                                               width: 1200, height: 1400),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = wv
        win.ignoresMouseEvents = true
        win.isReleasedWhenClosed = false
        // 离屏渲染窗口：藏掉，不进窗口菜单 / 调度中心。
        win.isExcludedFromWindowsMenu = true
        // fullScreenAuxiliary：进出全屏时不被当作主窗口的附属拖进空格；
        // 主窗口全屏切换会把负坐标窗口钳回屏幕，钉子负责把它送回去（桌面弹网页就是那个坑）。
        win.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .transient, .fullScreenAuxiliary]
        win.animationBehavior = .none
        win.orderFrontRegardless()
        OffscreenPin.attach(win)
        return (wv, win)
    }

    private struct Raw: Decodable {
        let name: String
        let avatar: String
        let fans: String
        let bio: String
        let ip: String
        let uid: String
        let notes: [RawNote]
        /// 列表接口这次拿到了几条：0 表示还在等 XHR，此时封面只有 DOM 的预览图。
        let api: Int
    }

    private struct RawNote: Decodable {
        let id: String
        let v: Bool
        let t: String
        let c: String
        let l: String
        let o: String
    }

    static func firstURL(in text: String) -> URL? {
        guard let re = try? NSRegularExpression(pattern: "https?://[^\\s，。、）)]+"),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else { return nil }
        return URL(string: String(text[r]))
    }
}


// MARK: - 酷安编辑精选

/// 一条「编辑精选」文章。
struct EditorChoicePost: Hashable {
    var id: String
    var title: String
    var author: String
    var avatar: String?
    var date: String
    var device: String
    var text: String
    var images: [String]
    var likes: String
}

/// 酷安帖子正文里的一个块（段落 / 图 / 图注）。顺序按网页原样保留。
enum CoolapkBlock: Hashable {
    case text(String)
    case image(String)
    case caption(String)
}

/// 帖子详情页解析出来的完整内容（标题、作者、正文块、互动数）。
struct CoolapkPost: Hashable {
    var id: String
    var title: String
    var author: String
    var avatar: String?
    var date: String
    var device: String
    var likes: String
    var replies: String
    var favorites: String
    var blocks: [CoolapkBlock]

    var imageCount: Int { blocks.filter { if case .image = $0 { return true }; return false }.count }
}

/// 酷安。
///
/// 结论（评估过 <https://github.com/Coolapk-UWP/Coolapk-API-Collect>）：
/// 官方 `api.coolapk.com` 的 `X-App-Token` v1 可以按文档算出来，但本机 IP 一律被 WAF
/// 拦成 HTTP 567；网页端 `coolapk.com/u/<uid>` 只给「请用手机 APP 扫码查看」。
/// 唯一稳定可读的是**服务端渲染**的编辑精选页 `coolapk.com/editorChoice`，
/// 所以酷安这一路改成「只读编辑精选」，不再有登录、也不再有作者作品。
enum CoolapkEditor {
    enum Failure: Error, Equatable {
        case blocked(Int)
        case empty
        case decode

        var message: String {
            switch self {
            case .blocked(let code): return "酷安返回 HTTP \(code)，可能被风控拦截，稍后再试"
            case .empty: return "编辑精选页暂时没有内容"
            case .decode: return "编辑精选页结构变了，解析不出条目"
            }
        }
    }

    static let pageURL = "https://www.coolapk.com/editorChoice"

    /// 保留旧调用点的 UID 提取（关注作者时仍要判断「这是不是酷安链接」）。
    nonisolated static func uid(in raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, text.allSatisfy({ $0.isNumber }) { return text }
        if let re = try? NSRegularExpression(pattern: "coolapk\\.com/u/(\\d+)"),
           let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           m.numberOfRanges > 1,
           let r = Range(m.range(at: 1), in: text) {
            return String(text[r])
        }
        return text
    }

    /// 抓编辑精选首页。纯 HTTP + 正则解析 —— 页面是服务端渲染的，不需要 WebView。
    static func fetch() async throws -> [EditorChoicePost] {
        guard let url = URL(string: pageURL) else { throw Failure.decode }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                     + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        req.setValue(pageURL, forHTTPHeaderField: "Referer")
        req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure.blocked(http.statusCode)
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw Failure.decode
        }
        let posts = parse(html)
        if posts.isEmpty { throw Failure.empty }
        return posts
    }

    /// 抓帖子详情页：`coolapk.com/feed/<id>` 也是服务端渲染的，正文全文 + 插图 + 图注都在里面。
    /// 编辑精选页只给摘要（结尾「查看更多」），点开看全文必须再取一次这一页。
    static func article(id: String) async throws -> CoolapkPost {
        guard let url = URL(string: "https://www.coolapk.com/feed/\(id)") else { throw Failure.decode }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                     + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        req.setValue(pageURL, forHTTPHeaderField: "Referer")
        req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure.blocked(http.statusCode)
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let post = parseArticle(html, id: id) else {
            throw Failure.decode
        }
        return post
    }

    /// 详情页 → CoolapkPost。标题/作者/设备在正文之前，正文块按网页顺序切。
    static func parseArticle(_ html: String, id: String) -> CoolapkPost? {
        let bodyStart = html.range(of: "class=\"feed-article-message\"")?.lowerBound ?? html.startIndex
        let bodyEnd = html.range(of: "class=\"feed-status\"", range: bodyStart..<html.endIndex)?.lowerBound
            ?? html.endIndex
        let head = String(html[html.startIndex..<bodyStart])
        let body = String(html[bodyStart..<bodyEnd])

        let title = clean(first(#"class="message-title"[\s\S]*?<p[^>]*>([\s\S]*?)</p>"#, in: head) ?? "")
        let author = clean(first(#"class="username-item"[\s\S]*?<p[^>]*>([\s\S]*?)</p>"#, in: head) ?? "")
        let meta = first(#"class="username-item"[\s\S]*?</p>\s*<p[^>]*>([\s\S]*?)</p>"#, in: head) ?? ""
        let date = firstMatch(#"(\d{4}-\d{2}-\d{2})"#, in: meta) ?? ""
        let device = clean(first(#"class="username-item"[\s\S]*?<span[^>]*>([\s\S]*?)</span>"#, in: head) ?? "")
        let avatar = first(#"<img[^>]+src="(https?://avatar\.coolapk\.com/[^"]+)""#, in: head)?
            .replacingOccurrences(of: "http://", with: "https://")
        let likes = clean(first(#"class="feed-like"[\s\S]*?<a[^>]*>([\s\S]*?)</a>"#, in: html) ?? "")
        let replies = clean(first(#"class="feed-reply"[\s\S]*?<a[^>]*>([\s\S]*?)</a>"#, in: html) ?? "")
        let favorites = clean(first(#"class="feed-favorite"[\s\S]*?<a[^>]*>([\s\S]*?)</a>"#, in: html) ?? "")

        let blocks = parseBlocks(body)
        guard !title.isEmpty || !blocks.isEmpty else { return nil }
        return CoolapkPost(id: id,
                           title: title,
                           author: author.isEmpty ? "酷安" : author,
                           avatar: avatar,
                           date: date,
                           device: device,
                           likes: likes,
                           replies: replies,
                           favorites: favorites,
                           blocks: blocks)
    }

    /// 正文块解析：按文档顺序抓 `<p …>…</p>` 与 `<img …>`。
    /// `<p>` 里带居中 + 灰色的是图注，其余当正文段落。
    static func parseBlocks(_ body: String) -> [CoolapkBlock] {
        let pattern = #"<p\b([^>]*)>([\s\S]*?)</p>|<img\b([^>]*)>"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [CoolapkBlock] = []
        let ns = body as NSString
        for m in re.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            let pAttrs = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : nil
            let pInner = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
            let imgAttrs = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : nil

            if let pAttrs, let pInner {
                var text = inline(pInner)
                text = text.replacingOccurrences(of: "查看更多", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let flatAttrs = pAttrs.replacingOccurrences(of: " ", with: "")
                let isCaption = flatAttrs.contains("text-align:center")
                    && (flatAttrs.contains("BDBDBD") || flatAttrs.contains("999999"))
                out.append(isCaption ? .caption(text) : .text(text))
            } else if let imgAttrs {
                // 表情图（feed-emoji）已经在正文里换成 [表情] 文字了，这里跳过。
                guard !imgAttrs.contains("feed-emoji") else { continue }
                guard let src = first(#"src="([^"]+)""#, in: imgAttrs) else { continue }
                var url = src.replacingOccurrences(of: "&amp;", with: "&")
                if url.hasPrefix("//") { url = "https:" + url }
                url = url.replacingOccurrences(of: "http://", with: "https://")
                guard !url.isEmpty else { continue }
                out.append(.image(url))
            }
        }
        return out
    }

    /// 段落内联内容：表情图 → `[笑哭]`，`<br>` → 换行，其余标签清掉。
    private static func inline(_ raw: String) -> String {
        var s = raw
        // 酷安表情是 <img class="feed-emoji" src="…" alt="笑哭"/>，alt 就是表情名。
        if let re = try? NSRegularExpression(pattern: #"<img\b[^>]*feed-emoji[^>]*>"#) {
            let ns = s as NSString
            var result = ""
            var cursor = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                let tag = ns.substring(with: m.range)
                let alt = first(#"alt="([^"]*)""#, in: tag) ?? ""
                result += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                result += alt.isEmpty ? "" : " [\(alt)] "
                cursor = m.range.location + m.range.length
            }
            result += ns.substring(from: cursor)
            s = result
        }
        s = s.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
        return clean(s)
    }

    /// 按 `id="feed-<数字>"` 切块，每块正好是一篇文章。
    static func parse(_ html: String) -> [EditorChoicePost] {
        let starts = matches(#"<div id="feed-(\d+)""#, in: html, group: 1, ranges: true)
        guard !starts.isEmpty else { return [] }

        var out: [EditorChoicePost] = []
        for (idx, hit) in starts.enumerated() {
            let begin = hit.location
            let end = idx + 1 < starts.count ? starts[idx + 1].location : html.count
            guard end > begin, let range = Range(NSRange(location: begin, length: end - begin), in: html) else { continue }
            let block = String(html[range])

            let title = clean(first(#"class="message-title"[\s\S]*?<p[^>]*>([\s\S]*?)</p>"#, in: block) ?? "")
            let author = clean(first(#"class="username-item"[\s\S]*?<p[^>]*>([\s\S]*?)</p>"#, in: block) ?? "")
            let meta = first(#"class="username-item"[\s\S]*?</p>\s*<p[^>]*>([\s\S]*?)</p>"#, in: block) ?? ""
            let date = firstMatch(#"(\d{4}-\d{2}-\d{2})"#, in: meta) ?? ""
            let device = clean(first(#"class="username-item"[\s\S]*?<span[^>]*>([\s\S]*?)</span>"#, in: block) ?? "")
            let avatar = first(#"<img[^>]+src="(https?://avatar\.coolapk\.com/[^"]+)""#, in: block)
            let text = clean(first(#"class="feed-article-message"[\s\S]*?<p[^>]*>([\s\S]*?)</p>"#, in: block) ?? "")
                .replacingOccurrences(of: "查看更多", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let likes = clean(first(#"class="feed-like"[\s\S]*?<a[^>]*>([\s\S]*?)</a>"#, in: block) ?? "")
            let images = allMatches(#"<img[^>]+class="message-image-\d+"[^>]+src="([^"]+)""#, in: block)
                .map { $0.replacingOccurrences(of: "http://", with: "https://") }

            guard !title.isEmpty || !text.isEmpty else { continue }
            out.append(EditorChoicePost(id: hit.value,
                                        title: title.isEmpty ? "酷安精选" : title,
                                        author: author.isEmpty ? "酷安" : author,
                                        avatar: avatar,
                                        date: date,
                                        device: device,
                                        text: text,
                                        images: images,
                                        likes: likes))
        }
        return out
    }

    // MARK: 正则小工具

    private struct Hit {
        let value: String
        let location: Int
    }

    private static func matches(_ pattern: String, in text: String,
                               group: Int, ranges: Bool) -> [Hit] {
        guard ranges, let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard m.numberOfRanges > group, let r = Range(m.range(at: group), in: text) else { return nil }
            return Hit(value: String(text[r]), location: m.range.location)
        }
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }

    /// 去标签 + 解实体 + 压空白。
    private static func clean(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
                        ("&#39;", "'"), ("&amp;", "&"), ("&mdash;", "—"), ("&hellip;", "…")]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
