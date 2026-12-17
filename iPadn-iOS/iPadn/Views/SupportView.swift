import SwiftUI
import UIKit
import CoreImage.CIFilterBuiltins

/// Ways to support iPadn. Everything here is optional: the app stays free.
enum SupportLinks {
    static let releases = URL(string: "https://github.com/xiaoyun1995314/ipazs/releases")!
    static let latestRelease = URL(string: "https://github.com/xiaoyun1995314/ipazs/releases/latest")!
    static let repository = URL(string: "https://github.com/xiaoyun1995314/ipazs")!
    static let issues = URL(string: "https://github.com/xiaoyun1995314/ipazs/issues")!
    static let license = URL(string: "https://github.com/xiaoyun1995314/ipazs/blob/main/LICENSE")!
    static let chineseReadme = URL(string: "https://github.com/xiaoyun1995314/ipazs/blob/main/README.md")!
    static let englishReadme = URL(string: "https://github.com/xiaoyun1995314/ipazs/blob/main/README_EN.md")!
    static let testFlightGuide = URL(string: "https://github.com/xiaoyun1995314/ipazs#testflight-实验性新功能")!
    static let installGuide = URL(string: "https://github.com/xiaoyun1995314/ipazs#安装下载的应用")!
    static let faq = URL(string: "https://github.com/xiaoyun1995314/ipazs#常见问题")!
    static let sourceHome = URL(string: "https://xiaoyun1995314.github.io/my-source/index.html")!
    static let sponsor = URL(string: "https://afdian.com/a/mengangs")!
}

struct SupportView: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var beat = 0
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

            Section("项目信息") {
                LabeledContent("当前版本", value: "v\(AppUpdateService.currentVersion)")
                LabeledContent("最新版本") {
                    if loadingDownloadCount {
                        ProgressView()
                    } else {
                        Text(latestVersion.map { "v\($0)" } ?? "—")
                    }
                }
                LabeledContent("下载量") {
                    if loadingDownloadCount {
                        ProgressView()
                    } else {
                        Text(downloadCount?.formatted() ?? "—").monospacedDigit()
                    }
                }
                LabeledContent("最低系统", value: "iOS / iPadOS \(minimumOSVersion)+")
                Link(destination: SupportLinks.license) {
                    Label("开源许可证 · GPL-2.0-or-later", systemImage: "scale.3d")
                }
                if let downloadCountIssue {
                    Text("下载量暂时无法获取：\(downloadCountIssue)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("重试") { Task { await refreshDownloadCount() } }
                }
            }

            Section("项目链接") {
                Link(destination: SupportLinks.chineseReadme) { Label("简体中文 README", systemImage: "doc.text") }
                Link(destination: SupportLinks.englishReadme) { Label("English README", systemImage: "doc.text") }
                Link(destination: SupportLinks.testFlightGuide) { Label("TestFlight 使用说明", systemImage: "airplane") }
                Link(destination: SupportLinks.installGuide) { Label("安装下载的应用", systemImage: "arrow.down.app") }
                Link(destination: SupportLinks.faq) { Label("常见问题", systemImage: "questionmark.circle") }
                Link(destination: SupportLinks.latestRelease) { Label("GitHub 版本发布页", systemImage: "shippingbox") }
                Link(destination: SupportLinks.repository) { Label("在 GitHub 上点个 Star", systemImage: "star") }
                Link(destination: SupportLinks.issues) { Label("GitHub Issues", systemImage: "bubble.left.and.bubble.right") }
                Link(destination: SupportLinks.sponsor) { Label("支持 ipazs", systemImage: "heart") }
            }
        }
        .toolPage().navigationTitle("关于").navigationBarTitleDisplayMode(.inline)
        .task { if !reduceMotion { try? await Task.sleep(for: .milliseconds(350)); beat += 1 } }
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

    private var minimumOSVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "MinimumOSVersion") as? String ?? "16.0"
        return version.hasSuffix(".0") ? String(version.dropLast(2)) : version
    }

    private var header: some View {
        VStack(spacing: 14) {
            ZStack {
                // A few small hearts around the big one, like confetti.
                ForEach(Self.confetti.indices, id: \.self) { index in
                    let item = Self.confetti[index]
                    Image(systemName: "heart.fill").font(.system(size: item.size))
                        .foregroundStyle(Self.pink.opacity(item.opacity))
                        .rotationEffect(.degrees(item.angle))
                        .offset(x: item.x, y: item.y)
                }
                Circle().fill(Self.pink.opacity(0.12)).frame(width: 104, height: 104)
                Image(systemName: "heart.fill")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [Color(red: 1, green: 0.45, blue: 0.58), Color(red: 0.94, green: 0.2, blue: 0.36)],
                                                    startPoint: .top, endPoint: .bottom))
                    .compatibleBounce(trigger: beat)
                    .onTapGesture { if !reduceMotion { beat += 1 } }
            }
            .frame(height: 130)
            .accessibilityHidden(true)
            Text("感谢你使用 ipazs").font(.title3.weight(.bold))
            Text("ipazs 免费开源、没有广告，欢迎在 GitHub 关注并点 Star 支持开发。")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
    }

    private struct Confetti { let x: CGFloat; let y: CGFloat; let size: CGFloat; let angle: Double; let opacity: Double }
    private static let confetti = [
        Confetti(x: -88, y: -30, size: 16, angle: -18, opacity: 0.55),
        Confetti(x: -66, y: 34, size: 11, angle: 12, opacity: 0.35),
        Confetti(x: -112, y: 18, size: 8, angle: -6, opacity: 0.3),
        Confetti(x: 86, y: -36, size: 12, angle: 16, opacity: 0.4),
        Confetti(x: 102, y: 20, size: 17, angle: 22, opacity: 0.55),
        Confetti(x: 64, y: 44, size: 9, angle: -10, opacity: 0.3),
    ]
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
