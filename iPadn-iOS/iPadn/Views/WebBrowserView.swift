// App 内网页浏览器：软件源里的网页链接用 WKWebView 打开，不跳出应用。
// 网盘/蓝奏云等需要 JS 交互或外部下载的页面，可点工具栏「Safari 打开」跳系统浏览器。

import SwiftUI
import WebKit

struct WebBrowserView: View {
    let url: URL
    var embedded = false
    var showsExternalBrowser = true
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ToolStore
    @State private var canGoBack = false
    @State private var loading = true
    @State private var errorText: String?
    @State private var dynamicTitle: String?
    @State private var reloadToken = 0

    /// 识别到真实文件直链（.ipa/.zip/.deb/.dylib 或文件响应）时回调，由外层接入内部下载队列。
    private func enqueueIfFile(_ fileURL: URL) {
        do {
            try store.downloads.enqueueURL(fileURL)
            store.selectTab(.downloads)
            store.infoMessage = "已开始下载 \(fileURL.lastPathComponent)"
            dismiss()
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    var body: some View {
        Group {
            if embedded { browserContent }
            else { NavigationStack { browserContent } }
        }
    }

    private var browserContent: some View {
        ZStack {
            WebViewBridge(url: url, reloadToken: reloadToken, canGoBack: $canGoBack, loading: $loading,
                          errorText: $errorText, title: $dynamicTitle,
                          onFileDirectLink: enqueueIfFile)
            if loading { ProgressView().controlSize(.large) }
            if let errorText, !loading {
                VStack(spacing: 12) {
                    Image(systemName: "globe.badge.chevron.backward").font(.largeTitle)
                    Text("页面加载失败").font(.headline)
                    Text(errorText).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal, 32)
                    if showsExternalBrowser {
                        Button { openInSafari() } label: {
                            Label("用 Safari 打开", systemImage: "safari")
                                .padding(.horizontal, 16).padding(.vertical, 8)
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .navigationTitle(dynamicTitle ?? "网页")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    reloadToken &+= 1
                    loading = true
                    errorText = nil
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新")
                .accessibilityIdentifier("store.web.refresh")
                if showsExternalBrowser {
                    Button { openInSafari() } label: { Image(systemName: "safari") }
                        .help("用 Safari 打开")
                }
            }
        }
    }

    private func openInSafari() {
        #if canImport(UIKit)
        UIApplication.shared.open(url, options: [:]) { ok in
            if !ok { errorText = "无法打开外部浏览器" }
        }
        #endif
    }
}

private struct WebViewBridge: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    @Binding var canGoBack: Bool
    @Binding var loading: Bool
    @Binding var errorText: String?
    @Binding var title: String?
    let onFileDirectLink: (URL) -> Void

    /// 真实文件直链后缀：IPA + 插件（zip/deb/dylib）。
    private static let fileSuffixes = [".ipa", ".zip", ".deb", ".dylib"]

    /// URL 后缀嗅探（忽略 ?query）判断是否文件直链。
    static func isFileDirectLink(_ url: URL) -> Bool {
        let absolute = url.absoluteString.lowercased()
        let head: String
        if let q = absolute.firstIndex(of: "?") { head = String(absolute[..<q]) } else { head = absolute }
        return fileSuffixes.contains { head.hasSuffix($0) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 开启 JavaScript（网盘/下载页依赖），允许弹窗与用户交互。
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.allowsBackForwardNavigationGestures = true
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            uiView.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: WebViewBridge
        var lastReloadToken: Int
        init(_ parent: WebViewBridge) {
            self.parent = parent
            self.lastReloadToken = parent.reloadToken
        }

        // 处理网页 JavaScript confirm()，例如后台删除应用前的二次确认。
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            DispatchQueue.main.async {
                guard var presenter = webView.window?.rootViewController else {
                    completionHandler(false)
                    return
                }
                while let presented = presenter.presentedViewController {
                    presenter = presented
                }
                let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                    completionHandler(false)
                })
                alert.addAction(UIAlertAction(title: "好", style: .default) { _ in
                    completionHandler(true)
                })
                presenter.present(alert, animated: true)
            }
        }

        // target=_blank / window.open 的链接（蓝奏云文件行等）默认会被丢弃，
        // 这里把新窗口请求在当前 webview 内继续导航，否则点文件毫无反应。
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                      for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            let url = navigationAction.request.url
            // 新窗口里的文件直链同样交给内部下载队列。
            if let url, url.scheme == "https", WebViewBridge.isFileDirectLink(url) {
                parent.onFileDirectLink(url)
                return nil
            }
            // 空窗口 / about:blank 不抢导航，交给页面后续 location.href 自行跳转，避免二次加载竞态。
            guard let url, url.scheme == "http" || url.scheme == "https" else { return nil }
            webView.load(URLRequest(url: url))
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // 真实文件直链（.ipa/.zip/.deb/.dylib）不交给网页加载，交给内部下载队列。
            if let url = navigationAction.request.url,
               url.scheme == "https",
               WebViewBridge.isFileDirectLink(url) {
                parent.onFileDirectLink(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.loading = true; parent.errorText = nil
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
            parent.canGoBack = webView.canGoBack
            parent.title = webView.title
            parent.errorText = nil
        }
        // 子 frame / 重定向中途取消、WebKit 取消类错误不是整页失败，不盖错误页。
        private func isCancelled(_ error: Error) -> Bool {
            let ns = error as NSError
            // NSURLErrorCancelled = -999
            if ns.code == -999 { return true }
            // WebKitErrorDomain 里的 Frame load interrupted = 102
            if ns.domain == "WebKitErrorDomain", ns.code == 102 { return true }
            return false
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.loading = false
            guard !isCancelled(error) else { return }
            parent.errorText = error.localizedDescription
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.loading = false
            guard !isCancelled(error) else { return }
            parent.errorText = error.localizedDescription
        }
    }
}
