import SwiftUI
import AppKit
import WebKit

// MARK: - 抖音抓取（离屏 WKWebView）

/// 抖音的作品接口要 `a_bogus` 与 `reflow_id` 两个由页面 JS 现算的签名，
/// 纯 HTTP 请求拿不到（返回 403 `Blocked by ArgusSecurityPlugin`）。
///
/// 做法：把作者页放进一个**离屏 WKWebView**，让抖音自己的脚本跑完、完成签名与 cookie，
/// 然后注入钩子把它**自己发出的**作品接口响应录下来解析。等于借页面的手算签名，
/// 不自己实现算法，也不内置任何账号凭据。
///
/// 两条通道，按登录态选：
/// - **已登录** → 桌面版 `www.douyin.com/user/<sec_uid>`：`/aweme/v1/web/aweme/post/` 返回完整字段
///   （`play_addr` 直链、`create_time`、播放量）。登录态与登录面板共用一份存储。
/// - **未登录 / 桌面版拿不到** → 移动分享版 `iesdouyin.com/share/user/<sec_uid>`：SSR + 一次 XHR，
///   缺点是匿名态的视频字段被削（只有封面/时长，没有 `play_addr`），所以只做兜底。
@MainActor
final class DouyinWeb: NSObject {
    static let shared = DouyinWeb()

    /// 诊断开关：`--douyin-trace` 打开后，每轮抓取都打一行状态（条目数 / has_more / 主页总数 / 翻页数）。
    /// 正常使用保持关闭，避免刷日志。
    static var trace = false

    struct Post {
        let id: String
        let desc: String
        let cover: String?
        let createdAt: Date?
        /// 视频直链（图文作品为空）。
        let playURL: String?
        /// 图文作品的图片地址。
        let images: [String]
        /// 实况照片对应的短视频（与 `images` 一一对应，没有实况的位置是空串）。
        let live: [String]
        /// 视频时长（秒）；图文或接口没给时为 0。
        let duration: Int
        let digg: Int
        let play: Int
        /// 平台的内容类型码：68/150 = 图集（含实况），2 = 单图，0/其它 = 视频。
        /// 列表页有时把图集的 images 削掉，靠这个码兜底识别，避免当成播不动的视频。
        let awemeType: Int
    }

    struct Snapshot {
        var name: String
        var avatar: String?
        var fans: Int?
        var bio: String?
        /// 主页标注的作品总数；页面没给就是 0。
        var totalPosts: Int = 0
        var posts: [Post]
    }

    enum Failure: Error {
        case badLink
        case blocked(String)
        case timeout
        case empty

        var message: String {
            switch self {
            case .badLink: return "没认出这个抖音链接：请粘完整分享链接（v.douyin.com/…）或主页链接"
            case .blocked(let m): return m
            case .timeout: return "抖音页面加载超时：网络慢或被风控，稍后再试"
            case .empty: return "这位作者暂时没有公开作品"
            }
        }
    }

    static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"

    /// 桌面版 UA。
    ///
    /// 移动 UA 会把 `www.douyin.com/user/...` 重定向到 `m.douyin.com` 的 reflow 页，
    /// 而那个接口对未登录/低信任会话只回 15 条、`has_more=0` —— 怎么滚都不会再涨。
    /// 想要完整作品列表必须冒充桌面浏览器，让页面走 `/aweme/v1/web/aweme/post/`（支持 max_cursor 分页）。
    static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    /// 页面注入：录下自己的作品接口响应，避免我们自己去拼签名。
    private static let hook = """
    (function(){
      if (window.__wbCatch) { return; }
      window.__wbCatch = [];
      window.__wbAll = [];
      function note(u){
        try {
          var s = String(u || '');
          if ((s.indexOf('/aweme/') >= 0 || s.indexOf('/api/') >= 0) && window.__wbAll.length < 80) {
            // 存完整地址：分页探针要拿它当模板换 max_cursor，截断过就拼不回去了。
            window.__wbAll.push(s);
          }
        } catch (e) {}
      }
      function push(u, t){
        try {
          var s = String(u);
          if (s.indexOf('/aweme/post') >= 0 || s.indexOf('/aweme/detail') >= 0
              || s.indexOf('aweme_list') >= 0 || s.indexOf('aweme_detail') >= 0) {
            // 分页响应要全留下：原来只存 8 个，作者作品一多，后面的页直接被丢掉，
            // 表现就是「滚动明明在动，条目数却卡住不涨」。
            if (window.__wbCatch.length < 80) window.__wbCatch.push({ url: s, body: t });
          }
        } catch (e) {}
      }
      var oo = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(m, u){ this.__wbURL = u; note(u); return oo.apply(this, arguments); };
      var os = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(){
        var x = this;
        x.addEventListener('load', function(){ push(x.__wbURL || '', x.responseText || ''); });
        return os.apply(this, arguments);
      };
      if (window.fetch) {
        var of = window.fetch;
        window.fetch = function(input, init){
          var u = (typeof input === 'string') ? input : ((input && input.url) || '');
          note(u);
          return of.apply(this, arguments).then(function(res){
            try { res.clone().text().then(function(t){ push(u, t); }).catch(function(){}); } catch (e) {}
            return res;
          });
        };
      }
    })();
    """

    /// 桌面版：页面没有 `_ROUTER_DATA`，作者资料优先从作品自带的 `author` 取，
    /// 取不到再从页面文本里刮「作品 / 粉丝」（桌面接口有时把 author 裁成空壳）。
    private static let extractDesktop = """
    (function(){
      var c = window.__wbCatch || [];
      var out = { name: '', avatar: '', fans: -1, bio: '', posts: [], more: -1, total: -1, dbg: c.length, u: '' };
      var a = firstAuthor(c);
      if (a) {
        out.name = a.nickname || '';
        out.bio = a.signature || '';
        if (typeof a.follower_count === 'number' && a.follower_count >= 0) out.fans = a.follower_count;
        if (typeof a.aweme_count === 'number' && a.aweme_count >= 0) out.total = a.aweme_count;
        var av = (a.avatar_thumb && a.avatar_thumb.url_list) || [];
        if (av.length) out.avatar = av[0];
      }
      var txt = (document.body && document.body.innerText) || '';
      // 「20 作品」「粉丝 1.2万」这类写法都吃；数字在关键词前后都行。
      function numOf(kw) {
        var re1 = new RegExp('([\\\\d.]+)\\\\s*万?\\\\s*' + kw);
        var re2 = new RegExp(kw + '\\\\s*([\\\\d.]+)\\\\s*万?');
        var m = txt.match(re1) || txt.match(re2);
        if (!m) return -1;
        var v = parseFloat(m[1]);
        if (v !== v) return -1;
        if (m[0].indexOf('万') >= 0) v = v * 10000;
        return Math.round(v);
      }
      if (out.total < 0) { out.total = numOf('作品'); }
      if (!out.name) {
        try {
          var el = document.querySelector('[data-e2e="user-title"], h1');
          if (el) out.name = (el.textContent || '').trim();
        } catch (e) {}
      }
      out.posts = parsePosts(c);
      try { out.more = moreLeft(c); } catch (e) {}
      // 页面文本里「作品」二字可能出现在别处，刮出来的数只当参考：
      // 小于已抓到条数就一定是错的（会让我们误判「已经抓全」而提前收工），直接作废。
      // 粉丝数同理，宁可留空也不写错 —— 上面 author 里拿到的才算数。
      if (out.total > 0 && out.total < out.posts.length) { out.total = -1; }
      return JSON.stringify(out);
    })()
    """

    /// 作品列表的解析逻辑（两条通道共用）：把 aweme_list 压成精简结构。
    ///
    /// 注意这里**不再只取第一个响应**：分享页是分页加载的，一次只回 20 条，
    /// 以前 `break` 在第一页，作者主页就永远只显示 20 条作品（用户说的「显示不全」）。
    /// 现在把所有拦到的分页响应按 aweme_id 合并去重；配合 `loadMore` 里的滚动，
    /// 能翻到更多页。
    ///
    /// 实况照片（Live Photo）在 `images[i].video` 里带一段短视频，与静态图一一对应，
    /// 一起取出来给阅读器做「按一下动起来」。
    private static let postsParser = """
      function parsePosts(c){
        var out = [], seen = {};
        for (var i = 0; i < c.length; i++) {
          try {
            var j = JSON.parse(c[i].body);
            var list = j.aweme_list || (j.data && j.data.aweme_list) || null;
            if (!list || !list.length) continue;
            for (var k = 0; k < list.length; k++) {
              var a = list[k], cover = '';
              var id = String(a.aweme_id || '');
              if (!id || seen[id]) continue;
              seen[id] = 1;
              var vc = a.video && a.video.cover && a.video.cover.url_list;
              if (vc && vc.length) cover = vc[0];
              if (!cover && a.images && a.images.length && a.images[0].url_list) {
                cover = a.images[0].url_list[0];
              }
              var play = '';
              var v = a.video || {};
              var cands = [
                (v.play_addr || {}).url_list,
                (v.play_addr_h264 || {}).url_list,
                (v.download_addr || {}).url_list
              ];
              if (v.bit_rate && v.bit_rate.length) {
                for (var b = 0; b < v.bit_rate.length; b++) {
                  cands.push(((v.bit_rate[b] || {}).play_addr || {}).url_list);
                }
              }
              for (var ci = 0; ci < cands.length; ci++) {
                var ul = cands[ci];
                if (ul && ul.length) { play = ul[ul.length - 1]; break; }
              }
              var imgs = [], lvs = [];
              if (a.images && a.images.length) {
                for (var q = 0; q < a.images.length; q++) {
                  var iu = a.images[q].url_list || [];
                  if (iu.length) imgs.push(iu[iu.length - 1]);
                  var lv = '';
                  var iv = a.images[q].video || {};
                  var lcands = [(iv.play_addr || {}).url_list,
                                (iv.play_addr_h264 || {}).url_list,
                                (iv.download_addr || {}).url_list];
                  for (var li = 0; li < lcands.length; li++) {
                    var lu = lcands[li];
                    if (lu && lu.length) { lv = lu[lu.length - 1]; break; }
                  }
                  lvs.push(lv);
                }
              }
              // 时长：抖音给的是**毫秒**（video.duration / bit_rate 里都是 ms）。
              // 以前原样当秒存，卡片上 30 秒的片子会显示成 500:00 —— 这就是「时长不准」。
              // 这里统一折成秒；拿不到再退回 aweme 级 duration。
              var durMs = v.duration || a.duration || 0;
              if (!durMs && v.bit_rate && v.bit_rate.length) {
                durMs = v.bit_rate[0].play_addr && v.bit_rate[0].play_addr.duration
                  ? v.bit_rate[0].play_addr.duration : 0;
              }
              var durS = Math.round(durMs / 1000);
              if (durS > 36 * 3600) { durS = 0; }
              out.push({
                id: id,
                d: a.desc || '',
                c: cover || '',
                t: a.create_time || 0,
                p: play || '',
                i: imgs,
                l: lvs,
                du: durS,
                dg: (a.statistics && a.statistics.digg_count) || 0,
                pc: (a.statistics && a.statistics.play_count) || 0,
                ty: a.aweme_type || 0
              });
            }
          } catch (e) {}
        }
        return out;
      }
      function moreLeft(c){
        for (var i = c.length - 1; i >= 0; i--) {
          try {
            var j = JSON.parse(c[i].body);
            if (typeof j.has_more === 'number') { return j.has_more; }
            if (typeof j.has_more === 'boolean') { return j.has_more ? 1 : 0; }
          } catch (e) {}
        }
        return -1;
      }
      // 桌面版页面没有 `_ROUTER_DATA`，但每条作品里都带 `author`，
      // 昵称 / 粉丝数 / 作品总数全在里面，比去 DOM 里刮标题可靠得多。
      function firstAuthor(c){
        for (var i = 0; i < c.length; i++) {
          try {
            var j = JSON.parse(c[i].body);
            var l = j.aweme_list || [];
            if (l.length && l[0] && l[0].author) { return l[0].author; }
          } catch (e) {}
        }
        return null;
      }
    """

    /// 往下翻一屏，触发分享页自己的「加载更多」。
    ///
    /// 这里踩过两个坑，都是「看起来滚了、其实没滚」：
    /// 1. 分享页的滚动容器不是 `window`，而是页面里某个 `overflow:auto` 的 div。
    ///    只对 `window.scrollTo` 等于什么都没做，分页永远不会被触发。
    /// 2. 分页靠 `IntersectionObserver` / `scroll` 监听，光改 `scrollTop` 不会产生
    ///    事件；必须自己派发 `scroll`，并且给底部塞一个哨兵滚进视口兜底。
    ///
    /// 所以这里：先找出所有「内容比视口高」的元素，逐个滚到底并派发事件，
    /// 最后用哨兵 + `scrollIntoView` 保证至少有一条真实路径能唤醒加载。
    private static let loadMore = """
    (function(){
      try {
        var scrolled = 0;
        var nodes = document.querySelectorAll('div, main, section, ul');
        for (var i = 0; i < nodes.length; i++) {
          var el = nodes[i];
          try {
            if (el.scrollHeight - el.clientHeight > 150 && el.clientHeight > 150) {
              el.scrollTop = el.scrollHeight;
              scrolled++;
            }
          } catch (e) {}
        }
        try { window.scrollTo(0, document.body.scrollHeight); } catch (e) {}
        try {
          var se = document.scrollingElement || document.documentElement;
          if (se) se.scrollTop = se.scrollHeight;
        } catch (e) {}

        ['scroll', 'wheel'].forEach(function(name){
          try {
            var ev = new Event(name, { bubbles: true });
            (document.body || document.documentElement).dispatchEvent(ev);
            window.dispatchEvent(ev);
          } catch (e) {}
        });

        // 哨兵：跟着列表底部一起被观察，滚进来就会触发加载。
        var old = document.getElementById('__wbSentinel');
        if (old) old.remove();
        var s = document.createElement('div');
        s.id = '__wbSentinel';
        s.style.cssText = 'height:2px;width:2px;opacity:0;';
        (document.body || document.documentElement).appendChild(s);
        try { s.scrollIntoView({ block: 'end' }); } catch (e) {}
        return scrolled + 1;
      } catch (e) { return 0; }
    })()
    """

    /// 移动分享版：资料走 `_ROUTER_DATA`，作品同样走拦到的 XHR。
    private static let extractMobile = """
    (function(){
      var out = { name: '', avatar: '', fans: -1, bio: '', posts: [], more: -1, total: -1, dbg: 0, u: '' };
      try {
        var rd = window._ROUTER_DATA || {};
        var page = (rd.loaderData || {})['user_(id)/page'] || {};
        var u = (page.userInfoRes || {}).user_info || {};
        if (u.nickname) {
          out.name = u.nickname;
          out.bio = u.signature || '';
          var fc = u.follower_count;
          if (typeof fc !== 'number' || fc < 0) fc = u.mplatform_followers_count;
          if (typeof fc === 'number' && fc >= 0) out.fans = fc;
          var ac = u.aweme_count;
          if (typeof ac === 'number' && ac >= 0) out.total = ac;
          var av = (u.avatar_thumb && u.avatar_thumb.url_list) || [];
          if (av.length) out.avatar = av[0];
        }
      } catch (e) {}
      if (!out.name) {
        try {
          var el = document.querySelector('[data-e2e="user-title"], h1');
          if (el) out.name = (el.textContent || '').trim();
        } catch (e) {}
      }
      var c = window.__wbCatch || [];
      out.dbg = c.length;
      if (c.length && c[0] && c[0].url) out.u = String(c[0].url).slice(0, 90);
      out.posts = parsePosts(c);
      try { out.more = moreLeft(c); } catch (e) {}
      return JSON.stringify(out);
    })()
    """

    /// 视频详情页的直链：从拦到的 `aweme/detail` 响应里取视频地址。
    private static let detailPlay = """
    (function(){
      var c = window.__wbCatch || [];
      for (var i = 0; i < c.length; i++) {
        try {
          var j = JSON.parse(c[i].body);
          var a = j.aweme_detail || (j.data && j.data.aweme_detail)
                  || (j.aweme_list && j.aweme_list[0]) || null;
          if (!a) continue;
          var v = a.video || {};
          var cands = [(v.play_addr || {}).url_list,
                       (v.play_addr_h264 || {}).url_list,
                       (v.download_addr || {}).url_list];
          for (var k = 0; k < cands.length; k++) {
            var ul = cands[k];
            if (ul && ul.length) return ul[0];
          }
        } catch (e) {}
      }
      return '';
    })()
    """

    private var webView: WKWebView?
    private var host: NSWindow?
    private var usingLoginStore = false

    /// 桌面通道的独立 WebView（桌面 UA + 1280×900）。
    ///
    /// 为什么不和 `webView` 共用一个：视口和 UA 是页面的分流依据，430×932 的移动视口
    /// 一定会被重定向到移动版。两套并存，谁抓到多就用谁的结果。
    private var desktopView: WKWebView?
    private var desktopHost: NSWindow?
    private var desktopUsingLoginStore = false
    /// 人工验证窗口（撞上验证码时才会出现）。
    private var verifyWindow: NSWindow?
    private var verifyTask: Task<Void, Never>?
    /// 拦掉页面自己跳 App scheme 的导航（否则会弹「未设定用来打开 URL」）。
    private let schemeGuard = SchemeGuard()
    private let gate = Gate()
    /// 单条视频的直链缓存（阅读器打开时才解析，避免刷新列表时多打 N 个页面）。
    private var playCache: [String: String] = [:]
    /// 一次抓取既拿资料又拿作品，短时间内重复调用直接吃缓存（关注作者时会连打两次）。
    private var cache: [String: (snap: Snapshot, at: Date)] = [:]

    // MARK: 对外接口

    /// 把用户粘进来的东西变成 sec_uid：支持短链、主页链接、纯 ID。
    func resolveSecUID(from raw: String) async -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("MS4w"), !text.contains("/") { return text }
        if let hit = Self.secUID(in: text) { return hit }

        guard let url = Self.firstURL(in: text) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let final = resp.url,
              let hit = Self.secUID(in: final.absoluteString) else { return nil }
        return hit
    }

    /// 抓作者资料 + 作品列表。
    func snapshot(secUID: String) async throws -> Snapshot {
        if let hit = cache[secUID], Date().timeIntervalSince(hit.at) < 120 { return hit.snap }

        await gate.lock()
        do {
            let snap = try await load(secUID: secUID)
            cache[secUID] = (snap, Date())
            await gate.unlock()
            return snap
        } catch {
            await gate.unlock()
            throw error
        }
    }

    // MARK: 诊断

    /// 探针：在移动分享页里，用页面自己发过的作品接口地址做三种变体，回答
    /// 「是接口只给 15 条，还是我们没翻页」。
    ///
    /// 1. 原样重放（验证签名可复用、接口是否幂等）
    /// 2. 把 `count` 调大（看是不是条数参数在卡）
    /// 3. 加 `max_cursor=15`（看分页游标是否有效）
    ///
    /// 必须在**页面内**发：签名由抖音 `webmssdk` 挂在 XHR/fetch 上现算，
    /// Swift 侧拼 URL 一定缺签名。
    func probePaging(secUID: String) async -> String {
        let view = ensureWebView()
        view.load(URLRequest(url: URL(string: "https://www.iesdouyin.com/share/user/\(secUID)?from_ssr=1")!))
        try? await Task.sleep(nanoseconds: 15_000_000_000)

        let js = """
        var all = (window.__wbAll || []);
        var base = null;
        for (var i = 0; i < all.length; i++) {
          if (all[i].indexOf('/aweme/post') >= 0) { base = all[i]; break; }
        }
        if (!base) { return JSON.stringify({ err: 'no base url', all: all }); }

        function summarize(txt) {
          try {
            var j = JSON.parse(txt);
            var list = j.aweme_list || [];
            return { n: list.length, more: j.has_more, cursor: j.max_cursor,
                     status: j.status_code, msg: j.status_msg };
          } catch (e) { return { parse: 'fail', head: String(txt).slice(0, 140) }; }
        }

        var out = { base: base, tries: [] };

        var t1 = await (await fetch(base, { credentials: 'include' })).text();
        out.tries.push({ name: '原样重放', ...summarize(t1) });

        var u2 = base.replace(/([?&])count=\\d+/, '$1count=50');
        if (u2 === base) { u2 = base + '&count=50'; }
        out.tries.push({ name: 'count=50', ...summarize(await (await fetch(u2, { credentials: 'include' })).text()) });

        // 服务端回的 max_cursor 是个毫秒时间戳，不是 offset；真正的翻页游标应该是它。
        var serverCursor = null;
        try { serverCursor = JSON.parse(t1).max_cursor; } catch (e) {}
        if (serverCursor) {
          var u3 = base.replace(/([?&])max_cursor=\\d+/, '$1max_cursor=' + serverCursor);
          if (u3 === base) { u3 = base + '&max_cursor=' + serverCursor; }
          out.tries.push({ name: 'max_cursor=' + serverCursor,
                           ...summarize(await (await fetch(u3, { credentials: 'include' })).text()) });
        }

        // 再试一次「末条时间戳 - 1」，防止时间戳边界把最后一屏截掉。
        var lastTs = null;
        try {
          var jj = JSON.parse(t1);
          var ls = jj.aweme_list || [];
          if (ls.length) { lastTs = (ls[ls.length - 1].create_time || 0) * 1000 - 1; }
        } catch (e) {}
        if (lastTs) {
          var u4 = base.replace(/([?&])max_cursor=\\d+/, '$1max_cursor=' + lastTs);
          if (u4 === base) { u4 = base + '&max_cursor=' + lastTs; }
          out.tries.push({ name: 'max_cursor=末条时间戳',
                           ...summarize(await (await fetch(u4, { credentials: 'include' })).text()) });
        }

        return JSON.stringify(out);
        """
        return await view.callAsyncJavaScriptString(js) ?? "{}"
    }

    /// 探针：用**桌面 UA + 桌面视口**加载作者主页，看能不能拿到支持分页的
    /// `/aweme/v1/web/aweme/post/`，以及滚动能翻出多少。
    ///
    /// 移动版那条路（`iesdouyin.com/share/user`）实测只回 15 条且 `has_more=0`，
    /// 换 UA 是唯一还剩下的入口，所以先把它单独立项验一遍。
    func probeDesktop(secUID: String) async -> String {
        var out: [String: String] = [:]
        for (tag, url) in [("share", "https://www.iesdouyin.com/share/user/\(secUID)?from_ssr=1"),
                           ("mobile", "https://m.douyin.com/share/user/\(secUID)"),
                           ("desktop", "https://www.douyin.com/user/\(secUID)")] {
            let cfg = WKWebViewConfiguration()
            cfg.websiteDataStore = LoginStore.shared.dataStore(for: .douyin)
            cfg.userContentController.addUserScript(
                WKUserScript(source: Self.hook + ";\n" + Self.postsParser,
                             injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: cfg)
            wv.customUserAgent = Self.desktopUA
            let win = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1280, height: 900),
                               styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = wv
            win.isReleasedWhenClosed = false
            win.orderBack(nil)
            wv.load(URLRequest(url: URL(string: url)!))
            try? await Task.sleep(nanoseconds: 14_000_000_000)
            let state = await wv.evaluateJavaScriptAsync(
                "JSON.stringify({title:document.title||'', n:parsePosts(window.__wbCatch||[]).length,"
                + " more:moreLeft(window.__wbCatch||[]), all:(window.__wbAll||[]).length})"
            ) ?? "{}"
            out[tag] = state
            win.orderOut(nil)
        }
        return "{" + out.map { "\"\($0.key)\":" + $0.value }.joined(separator: ",") + "}"
    }

    /// 诊断用：把页面拦到的原始响应吐出来，看看抖音现在返回什么结构。
    /// 只有 `--douyin-dump` 会调用，正常抓取不走这里。
    func debugCatch(secUID: String) async -> String {
        let view = ensureWebView()
        await injectCookies(into: view)
        let url = URL(string: "https://www.iesdouyin.com/share/user/\(secUID)?from_ssr=1")!
        view.evaluateJavaScript("window.__wbCatch = [];") { _, _ in }
        view.load(URLRequest(url: url))
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if let urls = await view.evaluateJavaScriptAsync("JSON.stringify(window.__wbAll || [])"),
               urls.count > 10 {
                let caught = await view.evaluateJavaScriptAsync("JSON.stringify((window.__wbCatch || []).map(function(x){return {url:x.url, len:(x.body||'').length};}))") ?? "[]"
                return "{\"all\":" + urls + ",\"caught\":" + caught + "}"
            }
        }
        let urls = await view.evaluateJavaScriptAsync("JSON.stringify(window.__wbAll || [])") ?? "[]"
        return "{\"all\":" + urls + ",\"caught\":[]}"
    }

    /// 诊断用：打开任意 URL，吐出拦到的全部请求（含响应体长度），排查接口变更。
    func debugCatch(url raw: String) async -> String {
        guard let url = URL(string: raw) else { return "[]" }
        let view = ensureWebView()
        view.evaluateJavaScript("window.__wbCatch = [];") { _, _ in }
        view.load(URLRequest(url: url))
        try? await Task.sleep(nanoseconds: 12_000_000_000)
        let urls = await view.evaluateJavaScriptAsync("JSON.stringify(window.__wbAll || [])") ?? "[]"
        let caught = await view.evaluateJavaScriptAsync("JSON.stringify((window.__wbCatch || []).map(function(x){return {url:x.url, len:(x.body||'').length, body:(x.body||'').slice(0,20000)};}))") ?? "[]"
        let video = await view.evaluateJavaScriptAsync("JSON.stringify(Array.prototype.map.call(document.querySelectorAll('video'), function(v){return [v.src, v.currentSrc, (v.querySelectorAll('source').length)];}))") ?? "[]"
        let title = await view.evaluateJavaScriptAsync("document.title || ''") ?? ""
        return "{\"title\":\"" + title.replacingOccurrences(of: "\"", with: "'") + "\",\"video\":" + video + ",\"all\":" + urls + ",\"caught\":" + caught + "}"
    }

    /// 单个视频的直链。
    ///
    /// 移动版列表接口现在只给封面与时长，`play_addr` 被削掉了；但分享页自己会用
    /// `<video src=…/aweme/v1/playwm/?video_id=…>` 播放，直接把这个地址读出来即可。
    /// `playwm` 是带水印的线路，换成 `play` 通常能拿到无水印版本 —— 先用一次
    /// Range 请求探一下，探不通就还用水印线路，保证「能播」优先。
    ///
    /// 两个此前「部分视频播不了」的根因都在这条路上：
    /// - 分享页没带登录 cookie → 撞验证码中间页，页面里永远等不到 `<video>`；
    ///   现在加载前注入 cookie，并在轮询里识别验证页，直接快速失败。
    /// - 图集 / 实况作品被当成视频去解析分享页 → 页面本来就没有播放器。
    ///   列表阶段已按 aweme_type / images 分流，走到这里的只剩真视频。
    func playURL(awemeID: String) async -> String? {
        if let hit = playCache[awemeID] { return hit }
        await gate.lock()
        defer { Task { await self.gate.unlock() } }

        let view = ensureWebView()
        // 关键：分享页和验证判定都依赖登录 cookie，不灌就是一片验证码。
        await injectCookies(into: view)
        view.evaluateJavaScript("window.__wbCatch = [];") { _, _ in }
        view.load(URLRequest(url: URL(string: "https://www.iesdouyin.com/share/video/\(awemeID)/")!))

        let deadline = Date().addingTimeInterval(24)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 800_000_000)
            // 验证码中间页：页面里没有播放器，继续等只会白等 24 秒。
            if let title = await view.evaluateJavaScriptAsync("document.title || ''"),
               title.contains("验证") || title.contains("中间页") {
                return nil
            }
            guard let raw = await view.evaluateJavaScriptAsync(Self.videoSrc),
                  !raw.isEmpty, raw.hasPrefix("http") else { continue }
            let picked = await Self.bestPlay(raw)
            playCache[awemeID] = picked
            return picked
        }
        return nil
    }

    /// 读分享页里 `<video>` 的实际播放地址。
    private static let videoSrc = """
    (function(){
      var v = document.querySelector('video');
      if (!v) return '';
      return v.currentSrc || v.src || '';
    })()
    """

    /// 优先无水印线路；探不通就回退到原地址（带水印但一定能播）。
    private static func bestPlay(_ raw: String) async -> String {
        guard raw.contains("/playwm/") else { return raw }
        let clean = raw.replacingOccurrences(of: "/playwm/", with: "/play/")
        var req = URLRequest(url: URL(string: clean)!)
        req.timeoutInterval = 8
        req.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.iesdouyin.com/", forHTTPHeaderField: "Referer")
        req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode) {
            return clean
        }
        return raw
    }

    // MARK: 内部

    /// 抓一位作者的作品（外部入口）。
    ///
    /// 两条通道，先桌面后移动：
    /// - **桌面**（`www.douyin.com/user/…` + 桌面 UA）：走 `/aweme/v1/web/aweme/post/`，
    ///   支持分页，能抓到主页全部作品；
    /// - **移动**（`iesdouyin.com/share/user/…` + iPhone UA）：reflow 接口，
    ///   **硬上限 15 条**（实测 `count=50`、`max_cursor` 各种取值都只回 15 条、`has_more=0`），
    ///   只在桌面通道被风控（验证码中间页）时兜底。
    func load(secUID: String) async throws -> Snapshot {
        var desk: Snapshot?
        do { desk = try await runDesktop(secUID: secUID, deadline: 45) } catch { desk = nil }

        // 桌面通道一次能给到 15 条以上（至少一屏 20），就没必要再去跑配额更小的移动通道。
        if let d = desk, d.posts.count >= 15 { return d }
        if let d = desk, d.totalPosts > 0, d.posts.count >= d.totalPosts { return d }

        do {
            let mobile = try await run(secUID: secUID, deadline: 70)
            if let d = desk, d.posts.count >= mobile.posts.count { return d }
            return mobile
        } catch {
            if let d = desk, !d.posts.isEmpty { return d }
            throw error
        }
    }

    /// 桌面通道：桌面 UA + 1280×900 视口加载作者主页。
    private func runDesktop(secUID: String, deadline: TimeInterval) async throws -> Snapshot {
        let view = ensureDesktopView()
        let url = URL(string: "https://www.douyin.com/user/\(secUID)")!
        view.evaluateJavaScript("window.__wbCatch = [];") { _, _ in }
        view.load(URLRequest(url: url))
        return try await collect(view: view, extract: Self.extractDesktop, deadline: deadline, tag: "desktop")
    }

    /// 移动通道：iPhone UA 加载分享页。
    private func run(secUID: String, deadline: TimeInterval) async throws -> Snapshot {
        let view = ensureWebView()
        let url = URL(string: "https://www.iesdouyin.com/share/user/\(secUID)?from_ssr=1")!
        view.evaluateJavaScript("window.__wbCatch = [];") { _, _ in }
        view.load(URLRequest(url: url))
        return try await collect(view: view, extract: Self.extractMobile, deadline: deadline, tag: "mobile")
    }

    /// 两条通道共用的轮询：等待页面积累响应 → 解析 → 判断要不要继续滚。
    private func collect(view: WKWebView, extract: String, deadline: TimeInterval, tag: String) async throws -> Snapshot {
        let end = Date().addingTimeInterval(deadline)
        var best: Snapshot?
        var sawCaptcha = false
        var lastCount = 0
        var stagnant = 0
        var pages = 0
        /// 翻页硬上限：40 屏 × 20 条 = 800 条，够覆盖绝大多数作者。
        let pageCap = 40
        while Date() < end {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if let title = await view.evaluateJavaScriptAsync("document.title || ''"),
               title.contains("验证") {
                // 抖音风控会先甩一个「验证码中间页」，页面里根本没有作品数据。
                sawCaptcha = true
                break
            }
            guard let json = await view.evaluateJavaScriptAsync(extract),
                  let data = json.data(using: .utf8),
                  let raw = try? JSONDecoder().decode(Raw.self, from: data) else { continue }

            let snap = Snapshot(name: raw.name,
                                avatar: raw.avatar.isEmpty ? nil : raw.avatar,
                                fans: raw.fans >= 0 ? raw.fans : nil,
                                bio: raw.bio.isEmpty ? nil : raw.bio,
                                totalPosts: (raw.total ?? -1) > 0 ? (raw.total ?? 0) : 0,
                                posts: raw.posts.compactMap { p in
                                    guard !p.id.isEmpty else { return nil }
                                    return Post(id: p.id,
                                                desc: p.d,
                                                cover: p.c.isEmpty ? nil : p.c,
                                                createdAt: Self.createdAt(p.t, id: p.id),
                                                playURL: p.p.isEmpty ? nil : p.p,
                                                images: p.i,
                                                live: p.l ?? [],
                                                duration: p.du ?? 0,
                                                digg: p.dg ?? 0,
                                                play: p.pc ?? 0,
                                                awemeType: p.ty ?? 0)
                                })

            if !snap.posts.isEmpty {
                if snap.posts.count > lastCount {
                    lastCount = snap.posts.count
                    stagnant = 0
                    // 换新的 best 时要把最新的 totalPosts 一起带上。
                    best = snap
                } else {
                    stagnant += 1
                }
                if DouyinWeb.trace, pages < 40 {
                    NSLog("WB_DY_TRACE[\(tag)] n=\(snap.posts.count) more=\(raw.more ?? -9) "
                          + "total=\(snap.totalPosts) catch=\(raw.dbg) pages=\(pages) stagnant=\(stagnant)")
                }

                // 1) 主页自己报了总数，抓够就收工 —— 这是最准的终止条件。
                if snap.totalPosts > 0, snap.posts.count >= snap.totalPosts {
                    return snap
                }
                // 2) 接口明确说没有下一页了。
                if let more = raw.more, more == 0 {
                    return best ?? snap
                }
                // 3) 还没抓够（或不知道总数）时多给几次机会：滚动到分页请求回来
                //    有 1~2 秒延迟，原来「连续 3 次不涨就停」经常在延迟窗口里误判。
                let giveUp = (snap.totalPosts > 0 && snap.posts.count < snap.totalPosts) ? 10 : 5
                if stagnant >= giveUp || pages >= pageCap {
                    return best ?? snap
                }
                pages += 1
                _ = await view.evaluateJavaScriptAsync(Self.loadMore)
                try? await Task.sleep(nanoseconds: 900_000_000)
                continue
            }
            if best == nil, !snap.name.isEmpty { best = snap }
        }
        if let best, !best.posts.isEmpty { return best }
        if let best { return best }
        if sawCaptcha { throw Failure.blocked(Self.captchaHint) }
        throw Failure.timeout
    }

    /// 撞上风控验证页时的提示：说清是什么、怎么办。
    static let captchaHint = "抖音要你在网页里过一次人机验证：点「在抖音里验证」，在内置窗口里滑一下，之后抓取就恢复正常。"

    /// 把登录时存下的 cookie 灌进离屏 WebView。
    /// 少了 `ttwid` 这类风控 cookie，分享页会直接返回「验证码中间页」，一个作品都抓不到。
    private func injectCookies(into view: WKWebView) async {
        let recs = LoginStore.shared.session(.douyin).validCookies
        guard !recs.isEmpty else { return }
        let store = view.configuration.websiteDataStore.httpCookieStore
        for rec in recs {
            // 分享页在 iesdouyin.com，主页在 douyin.com —— 两个域都要挂，否则跨不过去。
            for domain in [".douyin.com", ".iesdouyin.com"] {
                var props: [HTTPCookiePropertyKey: Any] = [
                    .name: rec.name,
                    .value: rec.value,
                    .domain: domain,
                    .path: rec.path.isEmpty ? "/" : rec.path
                ]
                if let expires = rec.expires { props[.expires] = expires }
                if let cookie = HTTPCookie(properties: props) {
                    await store.setCookie(cookie)
                }
            }
        }
    }

    /// 移动版接口不给 `create_time`，退一步用 aweme_id 的高 32 位（雪花时间戳）还原发布时间，
    /// 否则卡片时间全是空的、排序也乱。
    private static func createdAt(_ ts: Double, id: String) -> Date? {
        if ts > 0 { return Date(timeIntervalSince1970: ts) }
        guard let n = UInt64(id), n > 0 else { return nil }
        let secs = n >> 32
        guard secs > 1_400_000_000, secs < 2_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(secs))
    }

    // MARK: 人工验证

    /// 抖音风控会先甩一个「验证码中间页」，页面里没有任何作品数据，硬等也等不出来。
    /// 这里开一个**可见窗口**（同一份持久存储、同一个移动 UA）让用户滑一下；
    /// 验证通过后 cookie 会留在存储里，之后的离屏抓取就恢复正常。
    func showVerification(secUID: String, onDone: @escaping () -> Void) {
        closeVerification()
        guard let screen = NSScreen.main else { return }

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = LoginStore.shared.dataStore(for: .douyin)
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.customUserAgent = Self.mobileUA
        wv.navigationDelegate = schemeGuard

        let size = NSSize(width: 468, height: 782)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
                           styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        win.title = "抖音 · 人机验证"
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: DouyinVerifyView(webView: wv) { [weak self] in
            self?.finishVerification(secUID: secUID, onDone: onDone)
        })
        win.center()
        if let screenFrame = screen.visibleFrame as NSRect? {
            win.setFrameTopLeftPoint(NSPoint(x: screenFrame.midX - size.width / 2,
                                            y: screenFrame.midY + size.height / 2))
        }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        verifyWindow = win

        wv.load(URLRequest(url: URL(string: "https://www.iesdouyin.com/share/user/\(secUID)?from_ssr=1")!))

        // 过完验证页面会自己跳回正常内容：标题不再是「验证」且正文有实打实的内容，
        // 就认为过了，省得用户再点一次按钮。
        verifyTask = Task { @MainActor in
            for _ in 0..<240 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { return }
                guard let current = verifyWindow, current === win else { return }
                let probe = await wv.evaluateJavaScriptAsync(
                    "(document.title || '') + '|' + String((document.body && document.body.innerText || '').length)")
                guard let probe else { continue }
                let parts = probe.split(separator: "|", maxSplits: 1)
                let title = parts.first.map(String.init) ?? ""
                let chars = Int(parts.count > 1 ? String(parts[1]) : "0") ?? 0
                if !title.contains("验证"), !title.contains("中间页"), chars > 300 {
                    finishVerification(secUID: secUID, onDone: onDone)
                    return
                }
            }
        }
    }

    /// 把验证后最新的 cookie 写回登录态，关窗并回调。
    private func finishVerification(secUID: String, onDone: @escaping () -> Void) {
        verifyTask?.cancel()
        verifyTask = nil
        guard let win = verifyWindow else { return }
        let store = LoginStore.shared.dataStore(for: .douyin)
        verifyWindow = nil
        win.orderOut(nil)

        Task { @MainActor in
            let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
                store.httpCookieStore.getAllCookies { cont.resume(returning: $0) }
            }
            LoginStore.shared.record(platform: .douyin, cookies: cookies,
                                     account: LoginStore.shared.session(.douyin).account,
                                     note: "已验证")
            // 存储里的 cookie 变了，离屏 WebView 重新建一个才吃得到。
            self.resetWebView()
            onDone()
        }
    }

    func closeVerification() {
        verifyTask?.cancel()
        verifyTask = nil
        verifyWindow?.orderOut(nil)
        verifyWindow = nil
    }

    /// 丢掉离屏 WebView，下次抓取用最新 cookie 重建。
    private func resetWebView() {
        webView = nil
        host?.orderOut(nil)
        host = nil
        desktopView = nil
        desktopHost?.orderOut(nil)
        desktopHost = nil
    }

    /// 桌面通道的离屏 WebView。
    private func ensureDesktopView() -> WKWebView {
        let logged = LoginStore.shared.isLoggedIn(.douyin)
        if let wv = desktopView, logged == desktopUsingLoginStore { return wv }
        desktopView = nil
        desktopHost?.orderOut(nil)
        desktopHost = nil
        desktopUsingLoginStore = logged

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = logged ? LoginStore.shared.dataStore(for: .douyin) : .default()
        cfg.userContentController.addUserScript(
            WKUserScript(source: Self.hook + ";\n" + Self.postsParser,
                         injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        let size = NSRect(x: 0, y: 0, width: 1280, height: 900)
        let wv = WKWebView(frame: size, configuration: cfg)
        wv.customUserAgent = Self.desktopUA
        wv.navigationDelegate = schemeGuard
        wv.setValue(false, forKey: "drawsBackground")

        let win = NSWindow(contentRect: NSRect(x: OffscreenPin.anchor.x, y: OffscreenPin.anchor.y,
                                               width: size.width, height: size.height),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = wv
        win.ignoresMouseEvents = true
        win.isReleasedWhenClosed = false
        win.isExcludedFromWindowsMenu = true
        win.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .transient, .fullScreenAuxiliary]
        win.animationBehavior = .none
        win.orderFrontRegardless()
        OffscreenPin.attach(win)

        desktopView = wv
        desktopHost = win
        return wv
    }

    private func ensureWebView() -> WKWebView {
        // 登录态变了要换存储：登录前用系统默认（访客 cookie），登录后用平台专属持久存储。
        let logged = LoginStore.shared.isLoggedIn(.douyin)
        if let wv = webView, logged == usingLoginStore { return wv }
        if webView != nil {
            webView = nil
            host?.orderOut(nil)
            host = nil
        }
        usingLoginStore = logged

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = logged ? LoginStore.shared.dataStore(for: .douyin) : .default()
        cfg.userContentController.addUserScript(
            WKUserScript(source: Self.hook + ";\n" + Self.postsParser,
                         injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        let size = NSRect(x: 0, y: 0, width: 430, height: 932)
        let wv = WKWebView(frame: size, configuration: cfg)
        wv.customUserAgent = Self.mobileUA
        wv.navigationDelegate = schemeGuard
        wv.setValue(false, forKey: "drawsBackground")

        let win = NSWindow(contentRect: NSRect(x: OffscreenPin.anchor.x, y: OffscreenPin.anchor.y,
                                               width: size.width, height: size.height),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = wv
        win.ignoresMouseEvents = true
        win.isReleasedWhenClosed = false
        // 这个窗口只是为了「让页面真的渲染」，不该出现在调度中心、窗口菜单或 Cmd+` 里，
        // 否则调试时看上去像开了好几个窗口。
        win.isExcludedFromWindowsMenu = true
        win.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .transient, .fullScreenAuxiliary]
        win.animationBehavior = .none
        // 完全隐藏的 WebView 会被节流，脚本跑不动；放在屏幕外但让它真实渲染。
        win.orderFrontRegardless()
        OffscreenPin.attach(win)

        webView = wv
        host = win
        return wv
    }

    // MARK: 解析辅助

    private struct Raw: Decodable {
        let name: String
        let avatar: String
        let fans: Int
        let bio: String
        let posts: [RawPost]
        var more: Int? = nil
        /// 主页标注的作品总数（`user_info.aweme_count`）。
        var total: Int? = nil
        let dbg: Int
        let u: String
    }

    private struct RawPost: Decodable {
        let id: String
        let d: String
        let c: String
        let t: Double
        let p: String
        let i: [String]
        /// 实况照片的短视频（与 `i` 一一对应）。
        let l: [String]?
        /// 老版本页面没这个字段，解码成可选。
        let du: Int?
        let dg: Int?
        let pc: Int?
        let ty: Int?
    }

    static func secUID(in text: String) -> String? {
        let patterns = [
            "sec_uid=([A-Za-z0-9_\\-]+)",
            "share/user/([A-Za-z0-9_\\-]+)",
            "douyin\\.com/user/([A-Za-z0-9_\\-]+)"
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: text) else { continue }
            return String(text[r])
        }
        return nil
    }

    static func firstURL(in text: String) -> URL? {
        guard let re = try? NSRegularExpression(pattern: "https?://[^\\s，。、）)]+"),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else { return nil }
        return URL(string: String(text[r]))
    }

    /// 串行闸门：一个 WebView 一次只能跑一页，多个作者要排队。
    private actor Gate {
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
}

// MARK: - evaluateJavaScript 的 async 包装

extension WKWebView {
    /// 老 API 只有回调，包一层给 async 用。
    func evaluateJavaScriptAsync(_ script: String) async -> String? {
        await withCheckedContinuation { cont in
            self.evaluateJavaScript(script) { result, _ in
                cont.resume(returning: result as? String)
            }
        }
    }

    /// 能在页面里 `await` 的版本。
    ///
    /// `evaluateJavaScript` 遇到 `async function` 只会拿到一个 `[object Promise]`，
    /// 想「在页面内先发请求再读结果」就必须走 `callAsyncJavaScript`（它支持顶层 await）。
    func callAsyncJavaScriptString(_ body: String, arguments: [String: Any] = [:]) async -> String? {
        await withCheckedContinuation { cont in
            self.callAsyncJavaScript(body,
                                     arguments: arguments,
                                     in: nil,
                                     in: .page,
                                     completionHandler: { result in
                switch result {
                case .success(let value):
                    if let s = value as? String { cont.resume(returning: s) }
                    else { cont.resume(returning: "\(value)") }
                case .failure(let error):
                    cont.resume(returning: "ERR: \(error.localizedDescription)")
                }
            })
        }
    }
}

// MARK: - 验证窗口内容

/// 只放一个网页 + 一行说明，验证是抖音自己的页面，我们不加任何遮罩，避免二次风控。
private struct DouyinVerifyView: View {
    let webView: WKWebView
    let onFinish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("滑动验证通过后会自动继续抓取")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Button("我已验证完成", action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            WebViewBox(webView: webView)
        }
        .frame(minWidth: 468, minHeight: 782)
    }
}
