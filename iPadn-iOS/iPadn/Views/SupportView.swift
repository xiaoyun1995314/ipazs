import SwiftUI
import UIKit
import UserNotifications
import CoreImage.CIFilterBuiltins

/// Ways to support iPadn. Everything here is optional: the app stays free.
enum SupportLinks {
    static let releases = URL(string: "https://github.com/xiaoyun1995314/ipazs/releases")!
    static let latestRelease = URL(string: "https://github.com/xiaoyun1995314/ipazs/releases/latest")!
    static let repository = URL(string: "https://github.com/xiaoyun1995314/ipazs")!
    static let issues = URL(string: "https://github.com/xiaoyun1995314/ipazs/issues")!
    static let license = URL(string: "https://github.com/xiaoyun1995314/ipazs/blob/main/LICENSE")!
    static let chineseReadme = URL(string: "https://github.com/xiaoyun1995314/ipazs/blob/main/README.md")!
    static let testFlightGuide = URL(string: "https://github.com/xiaoyun1995314/ipazs#testflight-实验性新功能")!
    static let installGuide = URL(string: "https://github.com/xiaoyun1995314/ipazs#安装下载的应用")!
    static let faq = URL(string: "https://github.com/xiaoyun1995314/ipazs#常见问题")!
    static let sourceHome = URL(string: "https://xiaoyun1995314.github.io/my-source/index.html")!
    static let sourceAdmin = URL(string: "https://xiaoyun1995314.github.io/my-source/admin.html")!
    static let sponsor = URL(string: "https://afdian.com/a/ipazs")!
}

enum SupportPage: String, CaseIterable, Hashable, Codable, Identifiable {
    case chineseReadme, testFlightGuide, installGuide, faq
    case releases, repository, issues, license, sourceHome, sourceAdmin

    var id: String { rawValue }
    var title: String {
        switch self {
        case .chineseReadme: return "简体中文 README"
        case .testFlightGuide: return "TestFlight 使用说明"
        case .installGuide: return "安装下载的应用"
        case .faq: return "常见问题"
        case .releases: return "GitHub 版本发布页"
        case .repository: return "GitHub 项目主页"
        case .issues: return "问题反馈（GitHub Issues）"
        case .license: return "开源许可证"
        case .sourceHome: return "訫云软件源主页"
        case .sourceAdmin: return "【后台-管理】"
        }
    }
    var url: URL {
        switch self {
        case .chineseReadme: return SupportLinks.chineseReadme
        case .testFlightGuide: return SupportLinks.testFlightGuide
        case .installGuide: return SupportLinks.installGuide
        case .faq: return SupportLinks.faq
        case .releases: return SupportLinks.latestRelease
        case .repository: return SupportLinks.repository
        case .issues: return SupportLinks.issues
        case .license: return SupportLinks.license
        case .sourceHome: return SupportLinks.sourceHome
        case .sourceAdmin: return SupportLinks.sourceAdmin
        }
    }
    var symbol: String {
        switch self {
        case .chineseReadme: return "doc.text"
        case .testFlightGuide: return "airplane"
        case .installGuide: return "arrow.down.app"
        case .faq: return "questionmark.circle"
        case .releases: return "shippingbox"
        case .repository: return "star"
        case .issues: return "bubble.left.and.bubble.right"
        case .license: return "scale.3d"
        case .sourceHome: return "globe"
        case .sourceAdmin: return "slider.horizontal.3"
        }
    }
}

struct SupportView: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var latestVersion: String?
    @State private var downloadCount: Int?
    @State private var downloadCountIssue: String?
    @State private var loadingDownloadCount = false
    private static let pink = Color(red: 0.98, green: 0.3, blue: 0.45)

    var body: some View {
        Form {
            Section { header }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))

            Section("更新") {
                LabeledContent("当前版本", value: "v\(AppUpdateService.currentVersion)")
                if let update = store.appUpdate {
                    NavigationLink(value: AccountRoute.appUpdate) {
                        Label("发现新版本 v\(update.version)", systemImage: "arrow.down.app.fill")
                            .foregroundStyle(.tint).fontWeight(.semibold)
                    }
                }
                Button {
                    Task {
                        let reached = await store.checkAppUpdate(force: true)
                        if !reached { store.errorMessage = AppText.text("暂时无法检查更新，请稍后重试。") }
                        else if store.appUpdate != nil { store.accountNav.push(.appUpdate) }
                        else { store.infoMessage = AppText.text("已是最新版本") }
                    }
                } label: {
                    HStack {
                        Text("检查更新")
                        Spacer()
                        if store.appUpdateChecking { ProgressView() }
                    }
                }
                .disabled(store.appUpdateChecking)
                Toggle("自动检查更新", isOn: $store.settings.appUpdateCheck)
                    .compatibleOnChange(of: store.settings.appUpdateCheck) { on in
                        if on {
                            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
                            Task { await store.checkAppUpdate() }
                        }
                    }
            }

            Section("项目信息") {
                LabeledContent("最新版本") {
                    if loadingDownloadCount { ProgressView() }
                    else { Text(latestVersion.map { "v\($0)" } ?? "—") }
                }
                LabeledContent("新版下载量") {
                    if loadingDownloadCount { ProgressView() }
                    else { Text(downloadCount?.formatted() ?? "—").monospacedDigit() }
                }
                LabeledContent("最低系统", value: "iOS / iPadOS 16.0+")
                if let downloadCountIssue {
                    Text("下载量暂时无法获取：\(downloadCountIssue)")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("重试") { Task { await refreshDownloadCount() } }
                }
            }

            Section("开源信息") {
                LabeledContent("项目源码") {
                    Link("GitHub", destination: SupportLinks.repository)
                }
                LabeledContent("上游项目", value: "iPadn 原项目 · 感谢原作者")
                LabeledContent("开源协议") {
                    Link("GPL-2.0-or-later", destination: SupportLinks.license)
                }
            }

            Section("项目链接") {
                ForEach(SupportPage.allCases) { page in
                    if page == .issues {
                        Button {
                            var components = URLComponents()
                            components.scheme = "mailto"
                            components.path = "450000318@qq.com"
                            components.queryItems = [
                                URLQueryItem(name: "subject", value: "ipazs 问题反馈")
                            ]
                            if let url = components.url {
                                openURL(url)
                            }
                        } label: {
                            Label("问题反馈（发送邮件）", systemImage: page.symbol)
                        }
                    } else {
                        NavigationLink(value: AccountRoute.supportPage(page)) {
                            Label(page.title, systemImage: page.symbol)
                        }
                    }
                }
                Button {
                    openURL(SupportLinks.sponsor)
                } label: {
                    Label("支持 ipazs", systemImage: "heart")
                }
            }
        }
        .toolPage().navigationTitle("关于").navigationBarTitleDisplayMode(.inline)
        .task { await refreshDownloadCount() }
        .refreshable { await refreshDownloadCount() }
    }

    @MainActor
    private func refreshDownloadCount() async {
        guard !loadingDownloadCount else { return }
        loadingDownloadCount = true
        defer { loadingDownloadCount = false }
        do {
            let summary = try await GitHubDownloadStats.fetch()
            latestVersion = summary.latestVersion
            downloadCount = summary.totalDownloads
            downloadCountIssue = nil
        } catch {
            latestVersion = nil
            downloadCount = nil
            downloadCountIssue = error.localizedDescription
        }
    }

    /// A single compact brand block combines the app identity and thank-you message.
    private var header: some View {
        VStack(spacing: 12) {
            Image("SettingsLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 82, height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityHidden(true)

            Text(verbatim: "ipazs")
                .font(.system(size: 30, weight: .bold, design: .rounded))

            HStack(spacing: 5) {
                Text("感谢你使用 ipazs")
                    .font(.title3.weight(.semibold))
                Image(systemName: "heart.fill")
                    .font(.title3)
                    .foregroundStyle(.blue)
            }
            .accessibilityElement(children: .combine)

            Text(verbatim: "版本号：\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.10), in: Capsule())

            Text("搜索、下载和管理你拥有许可的应用安装包，支持 iPhone、iPad、Apple TV 与 Mac。")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)

            Text("ipazs 免费开源、没有广告，欢迎在 GitHub 关注并点 Star 支持开发。")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.bottom, 4)
    }
}

enum GitHubDownloadStats {
    private struct Release: Decodable {
        let tagName: String
        let prerelease: Bool
        let assets: [Asset]

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case prerelease
            case assets
        }
    }

    private struct Asset: Decodable {
        let downloadCount: Int

        private enum CodingKeys: String, CodingKey {
            case downloadCount = "download_count"
        }
    }

    struct Summary: Equatable {
        let latestVersion: String?
        let totalDownloads: Int
    }

    static func fetch(session: URLSession = .shared) async throws -> Summary {
        let endpoint = "https://api.github.com/repos/\(AppUpdateService.repository)/releases?per_page=100"
        guard let url = URL(string: endpoint) else {
            throw NSError(domain: "GitHubDownloadStats", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "GitHub 下载统计地址无效"])
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("iPadn/" + AppUpdateService.currentVersion, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw NSError(domain: "GitHubDownloadStats", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "GitHub 下载统计返回了无效响应"])
        }
        guard response.statusCode == 200 else {
            throw NSError(domain: "GitHubDownloadStats", code: response.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "GitHub 下载统计请求失败（HTTP \(response.statusCode)）"])
        }
        return try summary(in: data)
    }

    static func summary(in data: Data) throws -> Summary {
        guard data.count <= 5 * 1024 * 1024 else {
            throw NSError(domain: "GitHubDownloadStats", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "GitHub 下载统计响应过大"])
        }
        let releases = try JSONDecoder().decode([Release].self, from: data)
        var total = 0
        for release in releases {
            for asset in release.assets {
                guard asset.downloadCount >= 0 else {
                    throw NSError(domain: "GitHubDownloadStats", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey: "GitHub 下载统计包含无效数字"])
                }
                let (nextTotal, overflow) = total.addingReportingOverflow(asset.downloadCount)
                guard !overflow else {
                    throw NSError(domain: "GitHubDownloadStats", code: 5,
                                  userInfo: [NSLocalizedDescriptionKey: "GitHub 下载统计超出可显示范围"])
                }
                total = nextTotal
            }
        }
        let latestVersion = releases.first(where: { !$0.prerelease }).map {
            $0.tagName.hasPrefix("v") ? String($0.tagName.dropFirst()) : $0.tagName
        }
        return Summary(latestVersion: latestVersion, totalDownloads: total)
    }
}
