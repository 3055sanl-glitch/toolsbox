import Foundation
import WebKit

// MARK: - 网页里的 scheme 拦截
//
// 平台页面（尤其抖音、小红书）会在加载过程中把 `location.href` 改成自己的 App scheme
// （`snssdk1128://`、`xhsdiscover://`、`bilibili://`…）。WKWebView 一遇到没有 App 的
// scheme，系统就会弹「未设定用来打开 URL 的应用程序」，而这个弹窗跟用户的操作毫无关系，
// 看上去就像应用自己抽风。
//
// 所以统一收口：只放行 web 自己能处理的 scheme，其余一律 cancel（页面不会跳走，
// 抓取用的 XHR 早已发完，不受影响）。

enum WebScheme {
    /// web 自己能处理、必须放行的 scheme。
    private static let allowed: Set<String> = [
        "http", "https", "about", "data", "blob", "file", "javascript", "ws", "wss"
    ]

    static func isAllowed(_ url: URL?) -> Bool {
        guard let url else { return false }
        let scheme = (url.scheme ?? "").lowercased()
        // 空 scheme 是相对地址解析失败的产物，交给 WebKit 自己判。
        if scheme.isEmpty { return true }
        return allowed.contains(scheme)
    }

    /// 在导航前判一次；被拦的 scheme 记一条日志，方便排查页面又加了什么。
    static func decide(_ action: WKNavigationAction,
                       _ decision: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        if isAllowed(url) {
            decision(.allow)
        } else {
            NSLog("WORKBENCH_SCHEME_BLOCKED \(url?.scheme ?? "?") \(url?.absoluteString.prefix(80) ?? "")")
            decision(.cancel)
        }
    }
}

/// 纯粹只做 scheme 拦截的代理：给没有自定义导航代理的 WebView 用。
final class SchemeGuard: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        WebScheme.decide(navigationAction, decisionHandler)
    }

    /// 页面用 `target=_blank` / `window.open` 开新窗口时，一律在同一个 WebView 里打开，
    /// 否则系统会另起一个没人管的窗口，还可能带上 App scheme。
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if WebScheme.isAllowed(navigationAction.request.url) {
            webView.load(navigationAction.request)
        }
        return nil
    }
}
