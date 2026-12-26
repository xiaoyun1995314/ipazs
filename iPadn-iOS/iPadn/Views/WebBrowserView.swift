// App 内网页浏览器：软件源里的网页链接用 WKWebView 打开，不跳出应用。
// 网盘/蓝奏云等需要 JS 交互或外部下载的页面，可点工具栏「Safari 打开」跳系统浏览器。

import SwiftUI
import WebKit

struct WebBrowserView: View {
    let url: URL
    var embedded = false
    var showsExternalBrowser = true
    var showsPageActions = true
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: ToolStore
    @State private var canGoBack = false
    @State private var loading = true
    @State private var errorText: String?
    @State private var dynamicTitle: String?
    @State private var reloadToken = 0
    @State private var currentURL: URL?
    @ObservedObject private var bookmarkStore = WebBookmarkStore.shared
    @State private var showingPageActions = false
    @State private var showingBookmarkEditor = false
    @State private var bookmarkTitle = ""
    @State private var bookmarkAddress = ""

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

    private var pageNavigationTitle: String {
        guard let title = dynamicTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return ""
        }
        return title
    }

    private var browserContent: some View {
        ZStack {
            WebViewBridge(url: url, reloadToken: reloadToken, canGoBack: $canGoBack, loading: $loading,
                          errorText: $errorText, title: $dynamicTitle, currentURL: $currentURL,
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
        .navigationTitle(pageNavigationTitle)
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
                if showsPageActions {
                    Button {
                        showingPageActions = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("网页操作")
                    .accessibilityIdentifier("store.web.actions")
                }
            }
        }
        .confirmationDialog("网页操作", isPresented: $showingPageActions, titleVisibility: .visible) {
            Button("保存书签", systemImage: "bookmark") {
                let target = currentURL ?? url
                bookmarkTitle = dynamicTitle ?? target.host ?? target.absoluteString
                bookmarkAddress = target.absoluteString
                showingBookmarkEditor = true
            }
            Button("浏览器打开", systemImage: "safari") {
                openInSafari()
            }
            Button("复制地址", systemImage: "doc.on.doc") {
                #if canImport(UIKit)
                UIPasteboard.general.string = (currentURL ?? url).absoluteString
                UX.feedback()
                #endif
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showingBookmarkEditor) {
            EditWebBookmarkSheet(
                title: $bookmarkTitle,
                address: $bookmarkAddress
            ) { savedTitle, savedURL in
                bookmarkStore.save(savedURL, title: savedTitle)
                UX.success()
            }
        }
    }
    private func openInSafari() {
        #if canImport(UIKit)
        UIApplication.shared.open(currentURL ?? url, options: [:]) { ok in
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
    @Binding var currentURL: URL?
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

    /// 兼容全能签网页入口协议：nsk-sign://web?url=https://...
    /// 在 ipazs 内置浏览器中提取真正的网址并继续加载，不丢弃用户点击。
    static func embeddedWebURL(for url: URL) -> URL? {
        guard url.scheme?.lowercased() == "nsk-sign",
              url.host?.lowercased() == "web",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "url" })?.value,
              let target = URL(string: value),
              let scheme = target.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              target.host != nil else {
            return nil
        }
        return target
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

        /// 接管 iOS OTA 安装链接：读取 manifest.plist，提取 software-package 对应的 IPA HTTPS 直链。
        private func interceptInstallManifest(_ installURL: URL) {
            guard let components = URLComponents(url: installURL, resolvingAgainstBaseURL: false),
                  let manifestString = components.queryItems?.first(where: { $0.name == "url" })?.value,
                  let manifestURL = URL(string: manifestString),
                  manifestURL.scheme == "https",
                  manifestURL.host != nil else {
                DispatchQueue.main.async { self.parent.errorText = "无法识别安装链接中的 IPA 清单地址" }
                return
            }

            var request = URLRequest(url: manifestURL)
            request.timeoutInterval = 30
            URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
                guard let self else { return }
                do {
                    if let error { throw error }
                    guard let http = response as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode), let data else {
                        throw NSError(domain: "WebBrowserDownload", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "读取 IPA 安装清单失败"])
                    }
                    let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                    guard let root = plist as? [String: Any],
                          let items = root["items"] as? [[String: Any]] else {
                        throw NSError(domain: "WebBrowserDownload", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "安装清单格式不正确"])
                    }
                    let ipaString = items.lazy
                        .compactMap { $0["assets"] as? [[String: Any]] }
                        .flatMap { $0 }
                        .first(where: { ($0["kind"] as? String) == "software-package" })?["url"] as? String
                    guard let ipaString, let ipaURL = URL(string: ipaString),
                          ipaURL.scheme == "https", ipaURL.host != nil else {
                        throw NSError(domain: "WebBrowserDownload", code: 3,
                                      userInfo: [NSLocalizedDescriptionKey: "安装清单中没有有效的 IPA 下载地址"])
                    }
                    DispatchQueue.main.async { self.parent.onFileDirectLink(ipaURL) }
                } catch {
                    DispatchQueue.main.async {
                        self.parent.errorText = "提取 IPA 下载地址失败：\(error.localizedDescription)"
                    }
                }
            }.resume()
        }

        // target=_blank / window.open 的链接（蓝奏云文件行等）默认会被丢弃，
        // 这里把新窗口请求在当前 webview 内继续导航，否则点文件毫无反应。
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                      for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            let url = navigationAction.request.url
            // 全能签网页入口协议：提取真实网址，在当前内置浏览器打开。
            if let url, let targetURL = WebViewBridge.embeddedWebURL(for: url) {
                webView.load(URLRequest(url: targetURL))
                return nil
            }
            // 新窗口触发的 itms-services 安装链接也提取 IPA，不交给系统安装。
            if let url, url.scheme?.lowercased() == "itms-services" {
                interceptInstallManifest(url)
                return nil
            }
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
            // 全能签网页入口协议：解析出真正的网址，交给当前 WKWebView 加载。
            if let url = navigationAction.request.url,
               let targetURL = WebViewBridge.embeddedWebURL(for: url) {
                webView.load(URLRequest(url: targetURL))
                decisionHandler(.cancel)
                return
            }
            // 蓝奏云等页面触发的 iOS OTA 安装协议：解析 plist 并下载 IPA，不启动系统安装。
            if let url = navigationAction.request.url, url.scheme?.lowercased() == "itms-services" {
                interceptInstallManifest(url)
                decisionHandler(.cancel)
                return
            }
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
            parent.currentURL = webView.url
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


/// Persistent list of websites saved from the in-app browser.
struct WebBookmark: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var urlString: String

    var url: URL? { URL(string: urlString) }
}

@MainActor
final class WebBookmarkStore: ObservableObject {
    static let shared = WebBookmarkStore()
    @Published private(set) var items: [WebBookmark] = []
    private let defaultsKey = "ipazs.webBookmarks"

    private init() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([WebBookmark].self, from: data) else { return }
        items = decoded
    }

    func contains(_ url: URL) -> Bool {
        items.contains { $0.urlString == url.absoluteString }
    }

    func save(_ url: URL, title: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = cleanTitle.isEmpty ? (url.host ?? url.absoluteString) : cleanTitle
        if let index = items.firstIndex(where: { $0.urlString == url.absoluteString }) {
            items[index].title = value
            items[index].urlString = url.absoluteString
            let updated = items.remove(at: index)
            items.insert(updated, at: 0)
        } else {
            items.insert(WebBookmark(id: UUID(), title: value, urlString: url.absoluteString), at: 0)
        }
        persist()
    }

    func toggle(_ url: URL, title: String) {
        if let existing = items.first(where: { $0.urlString == url.absoluteString }) {
            items.removeAll { $0.id == existing.id }
            persist()
        } else {
            save(url, title: title)
        }
    }

    func remove(at offsets: IndexSet) {
        items.remove(atOffsets: offsets)
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}


/// Edit the title and address before saving the current page as a bookmark.
private struct EditWebBookmarkSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var title: String
    @Binding var address: String
    let onSave: (String, URL) -> Void

    private var normalizedURL: URL? {
        var value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "https://" + value }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host != nil else { return nil }
        return components.url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("书签信息") {
                    TextField("书签名称", text: $title)
                    TextField("网页地址", text: $address, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
            }
            .navigationTitle("保存书签")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button("取消") { dismiss() }
                    Spacer(minLength: 60)
                    Button("保存") {
                        guard let target = normalizedURL else { return }
                        onSave(title, target)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(normalizedURL == nil)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .background(.bar)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// The bookmark list is opened from the Downloads toolbar.
struct WebBookmarkListView: View {
    @ObservedObject private var store = WebBookmarkStore.shared
    @State private var showingAddBookmark = false
    @State private var newBookmarkTitle = ""
    @State private var newBookmarkAddress = ""
    let onClose: () -> Void

    var body: some View {
        List {
            if store.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bookmark").font(.largeTitle).foregroundStyle(.secondary)
                    Text("暂无书签").font(.headline)
                    Text("点击右上角 + 添加书签，或在浏览器中通过 + 保存书签。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .listRowSeparator(.hidden)
            } else {
                ForEach(store.items) { item in
                    if let target = item.url {
                        NavigationLink {
                            WebBrowserView(url: target, embedded: true, showsExternalBrowser: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).lineLimit(1)
                                Text(item.urlString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                .onDelete(perform: store.remove)
            }
        }
        .navigationTitle("我的书签")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newBookmarkTitle = ""
                    newBookmarkAddress = ""
                    showingAddBookmark = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加书签")
                .accessibilityIdentifier("bookmarks.add")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成", action: onClose)
            }
        }
        .sheet(isPresented: $showingAddBookmark) {
            EditWebBookmarkSheet(
                title: $newBookmarkTitle,
                address: $newBookmarkAddress
            ) { title, url in
                store.save(url, title: title)
            }
        }
    }
}

/// Enter a normal HTTP(S) address and open it inside ipazs.
struct OpenWebsiteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var path = NavigationPath()

    private var normalizedURL: URL? {
        var value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "https://" + value }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.host != nil else { return nil }
        return components.url
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("网址") {
                    TextField("https://example.com", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textContentType(.URL)
                }
                Button("打开") {
                    if let target = normalizedURL { path.append(target) }
                }
                .disabled(normalizedURL == nil)
            }
            .navigationTitle("打开网址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .navigationDestination(for: URL.self) { target in
                WebBrowserView(url: target, embedded: true, showsExternalBrowser: false)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
