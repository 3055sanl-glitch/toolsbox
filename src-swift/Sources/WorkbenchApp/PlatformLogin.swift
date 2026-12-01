import AppKit
import CoreImage
import Foundation
import WebKit

// MARK: - 会话模型

/// 一个平台的登录态。小红书/抖音是「网页会话」，B 站是「扫码票据」，酷安是「独立网页会话」，
/// 三者互不混用：各自一套 cookie 域、各自一个 WebView 存储，清理时也只清自己那一份。
enum LoginState: String, Codable {
    case unknown     // 还没试过
    case loggedIn    // 已拿到关键 cookie
    case loggedOut   // 明确没有 / 已被清理
    case limited     // 登录了但平台仍不给数据（酷安风控）

    var label: String {
        switch self {
        case .unknown: return "未登录"
        case .loggedIn: return "已登录"
        case .loggedOut: return "未登录"
        case .limited: return "受限"
        }
    }
}

struct CookieRecord: Codable, Hashable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Date?

    var expired: Bool {
        guard let expires else { return false }
        return expires < Date()
    }
}

struct PlatformSession: Codable {
    var platform: FeedPlatform
    var state: LoginState = .unknown
    /// 能拿到就存账号名（B 站扫码必得；网页登录多数拿不到，留空显示「已保存会话」）。
    var account: String?
    var savedAt: Date?
    var cookies: [CookieRecord] = []
    /// 登录后仍受限时的说明，直接展示在平台卡上（酷安 567 风控）。
    var note: String = ""

    var sessionText: String {
        switch state {
        case .loggedIn: return account.map { "已登录 · \($0)" } ?? "已保存会话"
        case .limited: return account.map { "受限 · \($0)" } ?? "受限"
        case .loggedOut, .unknown: return "未登录"
        }
    }

    var savedText: String? {
        guard let savedAt else { return nil }
        return "更新于 " + FeedCache.Stats.relative(savedAt)
    }

    /// 关键 cookie 还在不在（cookie 自身过期也算失效）。
    var validCookies: [CookieRecord] {
        let live = cookies.filter { !$0.expired }
        return live.isEmpty ? cookies : live
    }
}

// MARK: - 跨线程 cookie 读取

/// 抓取层跑在后台任务里，需要同步拿到 cookie 头拼请求。
/// `LoginStore` 是 @MainActor 的，这里留一份线程安全的镜像，写入时一并更新。
final class CookieBox: @unchecked Sendable {
    static let shared = CookieBox()

    private let lock = NSLock()
    private var map: [FeedPlatform: String] = [:]

    func set(_ value: String?, for p: FeedPlatform) {
        lock.lock()
        defer { lock.unlock() }
        map[p] = value
    }

    func get(_ p: FeedPlatform) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return map[p]
    }
}

// MARK: - 会话仓库

@MainActor
final class LoginStore: ObservableObject {
    static let shared = LoginStore()

    @Published private(set) var sessions: [FeedPlatform: PlatformSession] = [:]

    private let defaults = UserDefaults.standard
    private static let sessionsKey = "reader.sessions.v1"
    private var storeCache: [FeedPlatform: WKWebsiteDataStore] = [:]

    /// 判定「登录成功」的关键 cookie —— 每家一个，缺了就当没登录。
    private static let keyCookies: [FeedPlatform: [String]] = [
        // 小红书访客态也会发 web_session，不能只靠 cookie 名判断，改由页面探测（见 WebLoginSession）。
        .xiaohongshu: [],
        .douyin: ["sessionid", "sessionid_ss", "sid_tt"],
        // 酷安访客态也有 uid，只有登录后才发 SESSID。
        .coolapk: ["SESSID"],
        .bilibili: ["SESSDATA"]
    ]

    private init() {
        if let data = defaults.data(forKey: Self.sessionsKey),
           let saved = try? JSONDecoder().decode([PlatformSession].self, from: data) {
            sessions = Dictionary(uniqueKeysWithValues: saved.map { ($0.platform, $0) })
        }
        for p in FeedPlatform.allCases where sessions[p] == nil {
            sessions[p] = PlatformSession(platform: p)
        }
        refreshValidity()
    }

    // MARK: 查询

    func session(_ p: FeedPlatform) -> PlatformSession {
        sessions[p] ?? PlatformSession(platform: p)
    }

    func state(_ p: FeedPlatform) -> LoginState { session(p).state }

    func isLoggedIn(_ p: FeedPlatform) -> Bool {
        let s = session(p)
        return (s.state == .loggedIn || s.state == .limited) && !s.validCookies.isEmpty
    }

    /// 某些平台匿名也能抓，但登录后更完整 —— 给界面一句人话。
    func requirement(_ p: FeedPlatform) -> String {
        switch p {
        case .xiaohongshu: return "登录后可读笔记详情，未登录只能看封面"
        case .douyin: return "登录后抓取更稳，能拿到更多作品"
        case .bilibili: return "登录后可用空间投稿接口，作品更全"
        case .coolapk: return "登录不影响风控，作品接口仍可能被拦"
        case .external: return "外部源不需要登录"
        }
    }

    func cookieHeader(for p: FeedPlatform) -> String? {
        let live = session(p).validCookies
        guard !live.isEmpty else { return nil }
        return live.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    // MARK: 写入

    /// `verified` 为 nil 时按关键 cookie 判定；true/false 由调用方给出确定结论
    /// （小红书要在页面里探测用户信息，不能只数 cookie）。
    func record(platform: FeedPlatform, cookies: [HTTPCookie], account: String?,
                note: String = "", verified: Bool? = nil) {
        let records = cookies
            .filter { !$0.name.isEmpty && !$0.value.isEmpty }
            .map { CookieRecord(name: $0.name,
                                value: $0.value,
                                domain: $0.domain,
                                path: $0.path,
                                expires: $0.expiresDate) }
        guard !records.isEmpty else { return }

        // 关键 cookie 必须真的在，否则只是访客态。
        let keys = Self.keyCookies[platform] ?? []
        let names = Set(records.map(\.name))
        let matched = verified ?? keys.contains { names.contains($0) }

        var s = session(platform)
        s.cookies = records
        s.savedAt = Date()
        if let account, !account.isEmpty { s.account = account }
        if !note.isEmpty { s.note = note }

        if matched {
            s.state = platform == .coolapk ? .limited : .loggedIn
            sessions[platform] = s
            persist()
        } else {
            // 访客态：不标记为已登录，但把 cookie 留着（抓取仍可能用得上）。
            sessions[platform] = s
            persist()
        }
    }

    func setNote(_ note: String, for p: FeedPlatform) {
        var s = session(p)
        s.note = note
        sessions[p] = s
        persist()
    }

    func setAccount(_ name: String?, for p: FeedPlatform) {
        var s = session(p)
        s.account = name
        if s.state == .loggedIn || s.state == .limited { s.savedAt = Date() }
        sessions[p] = s
        persist()
    }

    func signOut(_ p: FeedPlatform) {
        var s = PlatformSession(platform: p)
        s.state = .loggedOut
        sessions[p] = s
        persist()

        let store = dataStore(for: p)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: types, modifiedSince: .distantPast) {}
        store.httpCookieStore.getAllCookies { cookies in
            for c in cookies { store.httpCookieStore.delete(c) }
        }
    }

    /// 启动/回到前台时校验一次：cookie 全过期就当失效，并在界面提示重新登录。
    func refreshValidity() {
        for p in FeedPlatform.allCases {
            guard var s = sessions[p], s.state == .loggedIn || s.state == .limited else { continue }
            if s.validCookies.isEmpty {
                s.state = .loggedOut
                s.note = "登录态已失效，请重新登录"
                sessions[p] = s
            }
        }
        persist()
    }

    private func persist() {
        let list = FeedPlatform.allCases.compactMap { sessions[$0] }
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: Self.sessionsKey)
        }
        // 给抓取层留一份线程安全的镜像。
        for p in FeedPlatform.allCases {
            let live = session(p).validCookies
            CookieBox.shared.set(live.isEmpty ? nil : live.map { "\($0.name)=\($0.value)" }.joined(separator: "; "),
                                 for: p)
        }
    }

    // MARK: WebView 存储

    /// 每个平台一个**具名持久**存储：cookie 落盘、跨启动复用，且各平台互不可见。
    /// 小红书/抖音用它共享登录态；酷安走自己的存储，避免和上面两家混用。
    func dataStore(for p: FeedPlatform) -> WKWebsiteDataStore {
        if let hit = storeCache[p] { return hit }
        let key = "login.store.\(p.rawValue)"
        let uuid: UUID
        if let raw = defaults.string(forKey: key), let saved = UUID(uuidString: raw) {
            uuid = saved
        } else {
            uuid = UUID()
            defaults.set(uuid.uuidString, forKey: key)
        }
        let store = WKWebsiteDataStore(forIdentifier: uuid)
        storeCache[p] = store
        return store
    }

    /// 抓取用的存储：登录了就复用登录存储（页面看到真人 cookie，风控更松）；
    /// 没登录仍用一次性的，避免访客 cookie 把「首次访问」变成「老访客」导致列表空。
    func fetchStore(for p: FeedPlatform) -> WKWebsiteDataStore {
        isLoggedIn(p) ? dataStore(for: p) : .nonPersistent()
    }
}

// MARK: - 网页登录会话（小红书 / 抖音 / 酷安）

/// 在应用内的可见 WebView 里登录，cookie 变化即时捕获并落盘。
/// 登录页就是平台自己的页面 —— 不碰验证码、不代填密码，用户看到什么就是什么。
@MainActor
final class WebLoginSession: NSObject, ObservableObject {
    let platform: FeedPlatform

    @Published private(set) var cookieCount = 0
    @Published private(set) var detected = false
    @Published private(set) var loading = true
    @Published private(set) var progress: Double = 0
    @Published private(set) var lastMessage = "在下面的页面里登录，登录态会自动保存"

    let webView: WKWebView
    private let store: WKWebsiteDataStore
    private var observerAdded = false

    /// 小红书 SSR 的 `__INITIAL_STATE__` 会被 hydration 清空，
    /// 所以在它被赋值的那一刻就把登录用户抓出来存到 `window.__wbUser`。
    private static let xhsHook = #"""
    (function(){
      if (window.__wbUserInited) { return; }
      window.__wbUserInited = true;
      window.__wbUser = null;
      function grab(v){
        try {
          var u = v && (v.user || {});
          var ui = u.userInfo || u.user || {};
          var uid = ui.user_id || ui.userId || '';
          if (!uid && (u.user_id || u.userId)) { ui = u; uid = u.user_id || u.userId; }
          if (uid) {
            window.__wbUser = { uid: String(uid), name: ui.nickname || ui.nick_name || '' };
          }
        } catch (e) {}
      }
      var val;
      try {
        Object.defineProperty(window, '__INITIAL_STATE__', {
          configurable: true,
          get: function(){ return val; },
          set: function(v){ val = v; grab(v); }
        });
      } catch (e) {}
      setInterval(function(){
        try { if (window.__INITIAL_STATE__) grab(window.__INITIAL_STATE__); } catch (e) {}
      }, 1500);
    })();
    """#

    /// 读页面上的登录用户。没有就是没登录 —— 不靠 cookie 数量猜。
    private static let xhsProbe = #"""
    (function(){
      var out = { logged: false, name: '', uid: '' };
      try {
        var u = window.__wbUser;
        if (u && u.uid) { out.logged = true; out.name = u.name || ''; out.uid = u.uid; }
      } catch (e) {}
      if (!out.logged) {
        try {
          var st = window.__INITIAL_STATE__ || {};
          var ui = ((st.user || {}).userInfo) || ((st.user || {}).user) || {};
          var uid = ui.user_id || ui.userId || '';
          if (uid) { out.logged = true; out.name = ui.nickname || ''; out.uid = String(uid); }
        } catch (e) {}
      }
      if (!out.logged) {
        try {
          // 顶栏还有「登录」按钮 / 登录弹层还在，就是没登录
          var txt = document.body ? (document.body.innerText || '') : '';
          if (document.querySelector('.login-container, .login-modal, .sign-in-container')) out.logged = false;
          if (txt.indexOf('登录后推荐') >= 0 || txt.indexOf('新用户可直接登录') >= 0) out.logged = false;
        } catch (e) {}
      }
      return JSON.stringify(out);
    })();
    """#

    init(platform: FeedPlatform) {
        self.platform = platform
        self.store = LoginStore.shared.dataStore(for: platform)

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        if platform == .xiaohongshu {
            cfg.userContentController.addUserScript(
                WKUserScript(source: Self.xhsHook, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
        cfg.applicationNameForUserAgent =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15"
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 620), configuration: cfg)
        super.init()

        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        store.httpCookieStore.add(self)
        observerAdded = true
        load()
        Task { await self.capture() }
    }

    deinit {
        // WKHTTPCookieStore 的注销必须在主线程，交给代理生命周期兜底即可。
    }

    var loginURL: URL {
        switch platform {
        case .xiaohongshu: return URL(string: "https://www.xiaohongshu.com/explore")!
        case .douyin: return URL(string: "https://www.douyin.com/")!
        case .coolapk: return URL(string: "https://account.coolapk.com/auth/loginByCoolapk")!
        case .bilibili: return URL(string: "https://passport.bilibili.com/login")!
        case .external: return URL(string: "https://example.com")!  // 不会用到：外部源 needsLogin = false
        }
    }

    func load() {
        loading = true
        var req = URLRequest(url: loginURL)
        req.timeoutInterval = 25
        webView.load(req)
    }

    func reload() { load() }

    func stopObserving() {
        guard observerAdded else { return }
        store.httpCookieStore.remove(self)
        observerAdded = false
    }

    /// 读完当前所有 cookie，写进 LoginStore；登录成立才标记为已登录。
    func capture() async {
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        cookieCount = cookies.count

        var verified: Bool? = nil
        var account = detectedAccount(from: cookies)

        if platform == .xiaohongshu {
            // 小红书必须问页面：访客也有 web_session，数 cookie 会把没登录的人当成登录了。
            if let raw = await webView.evaluateJavaScriptAsync(Self.xhsProbe),
               let data = raw.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                verified = (obj["logged"] as? Bool) ?? false
                let name = (obj["name"] as? String) ?? ""
                if !name.isEmpty { account = name }
            } else {
                verified = false
            }
        }

        // 酷安：登录页本身就会种 SESSID，自动判定会误报，统一由用户点「保存会话」确认。
        if platform == .coolapk {
            detected = false
            lastMessage = "登录完成后点右下角「保存会话」"
            return
        }

        let matched: Bool
        if let verified {
            matched = verified
        } else {
            let names = Set(cookies.map(\.name))
            matched = keyCookieNames(platform).contains { names.contains($0) }
        }

        if matched {
            LoginStore.shared.record(platform: platform,
                                     cookies: cookies,
                                     account: account,
                                     note: platform == .coolapk ? "作品接口仍受 567 风控限制" : "",
                                     verified: verified)
            if !detected {
                detected = true
                lastMessage = "已捕获登录态，可以关掉这个窗口了"
            }
        } else {
            detected = false
            lastMessage = "还没登录：在页面里完成登录后会自动保存"
        }
    }

    /// 用户手动确认已登录（酷安走这条；小红书/抖音自动探到就直接存了）。
    func commit() async {
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        if platform == .coolapk {
            LoginStore.shared.record(platform: .coolapk,
                                     cookies: cookies,
                                     account: nil,
                                     note: "作品接口仍受 567 风控限制，登录只影响会话状态",
                                     verified: true)
            detected = true
            lastMessage = "已保存酷安会话（作品接口仍受限）"
        } else {
            await capture()
        }
    }

    private func detectedAccount(from cookies: [HTTPCookie]) -> String? {
        switch platform {
        case .bilibili: return cookies.first { $0.name == "DedeUserName" }?.value
        case .douyin: return cookies.first { $0.name == "nickname" }?.value
        default: return nil
        }
    }

    private func keyCookieNames(_ p: FeedPlatform) -> [String] {
        switch p {
        case .xiaohongshu: return ["web_session"]
        case .douyin: return ["sessionid", "sessionid_ss", "sid_tt"]
        case .coolapk: return ["SESSID"]
        case .bilibili: return ["SESSDATA"]
        case .external: return []
        }
    }
}

extension WebLoginSession: WKNavigationDelegate {
    /// 登录页也常跳 App scheme（「打开 App 登录」），必须拦掉，不然一直弹系统框。
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        WebScheme.decide(navigationAction, decisionHandler)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        progress = 1
        Task { await capture() }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading = false
        lastMessage = "页面加载失败：\(error.localizedDescription)"
    }
}

extension WebLoginSession: WKHTTPCookieStoreObserver {
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in
            await self.capture()
        }
    }
}

// MARK: - B 站扫码登录（独立流程）

/// B 站走自己的扫码票据，不占用任何 WebView 存储，也不与小红书/抖音的网页会话混用。
@MainActor
final class BiliLogin: ObservableObject {
    enum Phase {
        case idle, loading, waiting, scanned, success, expired, failed

        var text: String {
            switch self {
            case .idle: return "点「生成二维码」开始"
            case .loading: return "正在获取二维码…"
            case .waiting: return "用哔哩哔哩手机客户端扫码"
            case .scanned: return "已扫码，请在手机上确认登录"
            case .success: return "登录成功"
            case .expired: return "二维码已过期，请重新生成"
            case .failed: return "登录失败"
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var qrImage: NSImage?
    @Published private(set) var account: String?

    private var qrcodeKey = ""
    private var polling: Task<Void, Never>?
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 15
        session = URLSession(configuration: cfg)
        if LoginStore.shared.isLoggedIn(.bilibili) {
            phase = .success
            account = LoginStore.shared.session(.bilibili).account
        }
    }

    deinit { polling?.cancel() }

    func start() {
        polling?.cancel()
        phase = .loading
        qrImage = nil
        polling = Task { await run() }
    }

    func cancel() {
        polling?.cancel()
        polling = nil
    }

    private func run() async {
        guard let data = await getJSON("https://passport.bilibili.com/x/passport-login/web/qrcode/generate?source=main-fe-header"),
              let payload = data["data"] as? [String: Any],
              let url = payload["url"] as? String,
              let key = payload["qrcode_key"] as? String else {
            phase = .failed
            return
        }
        qrcodeKey = key
        qrImage = Self.makeQR(url)
        phase = .waiting

        // 8 分钟超时（B 站票据本身 180 秒过期，这里只是兜底不再轮询）。
        let deadline = Date().addingTimeInterval(480)
        while !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            guard let poll = await pollOnce() else { continue }
            switch poll.code {
            case 0:
                finish(cookies: poll.cookies)
                return
            case 86090:
                phase = .scanned
            case 86038:
                phase = .expired
                return
            default:
                phase = .waiting
            }
        }
        if !Task.isCancelled { phase = .expired }
    }

    private struct PollResult {
        var code: Int
        var cookies: [HTTPCookie]
    }

    private func pollOnce() async -> PollResult? {
        guard let url = URL(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/poll?qrcode_key=\(qrcodeKey)&source=main-fe-header") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else { return nil }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let outer = json?["code"] as? Int ?? -1
        let inner = (json?["data"] as? [String: Any])?["code"] as? Int ?? outer
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:],
                                         for: url)
        return PollResult(code: inner, cookies: cookies)
    }

    private func finish(cookies: [HTTPCookie]) {
        guard !cookies.isEmpty else {
            phase = .failed
            return
        }
        LoginStore.shared.record(platform: .bilibili, cookies: cookies, account: nil)
        phase = .success
        // 用 cookie 打一次 nav 拿昵称，确认这份票据是真能用的。
        Task { await confirmAccount(cookieHeader: cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")) }
    }

    private func confirmAccount(cookieHeader: String) async {
        var req = URLRequest(url: URL(string: "https://api.bilibili.com/x/web-interface/nav")!)
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await session.data(for: req),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let d = json["data"] as? [String: Any],
              (d["isLogin"] as? Bool) == true else { return }
        let name = d["uname"] as? String
        account = name
        LoginStore.shared.setAccount(name, for: .bilibili)
    }

    private func getJSON(_ urlString: String) async -> [String: Any]? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await session.data(for: req) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// 本地生成二维码，不依赖任何第三方图片接口。
    static func makeQR(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
