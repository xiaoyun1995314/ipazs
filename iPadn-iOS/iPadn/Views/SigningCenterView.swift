import SwiftUI
import UIKit

/// 顶部分类对应签名中心中的独立工作区。
enum SigningCenterSection: String, CaseIterable, Identifiable {
    case ipa
    case certificates
    case profiles
    case plugins
    case signed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ipa: return "IPA签名"
        case .certificates: return "证书管理"
        case .profiles: return "描述文件"
        case .plugins: return "插件注入"
        case .signed: return "已签名"
        }
    }
}

/// One-shot handoff from DownloadsView: the original completed IPA job is reused directly.
@MainActor
final class SigningCenterRoute: ObservableObject {
    static let shared = SigningCenterRoute()
    @Published var pendingJob: DownloadJob?

    func open(_ job: DownloadJob) {
        pendingJob = job
    }
}

/// Replaces the old bottom “应用包” destination while retaining its package,
/// download, decrypt, import, and export workflows inside the IPA workspace.
struct SigningCenterView: View {
    @EnvironmentObject private var store: ToolStore
    @ObservedObject private var route = SigningCenterRoute.shared
    @State private var signingJob: DownloadJob?
    @State private var section: SigningCenterSection = .ipa

    var body: some View {
        VStack(spacing: 0) {
            // Keep the selector as a fixed sibling of the scrolling workspace.
            // It must not participate in the List/Form scroll view's safe-area inset.
            categoryBar
                .fixedSize(horizontal: false, vertical: true)
                .background(Color(.systemBackground))
                .overlay(alignment: .bottom) {
                    Divider().opacity(0.35)
                }
                .zIndex(2)

            Group {
                switch section {
                case .ipa:
                    PackagesView(isSigningCenterEmbedded: true)
                case .certificates:
                    SigningCertificatesView(mode: .certificates, embedded: true)
                case .profiles:
                    SigningCertificatesView(mode: .profiles, embedded: true)
                case .plugins:
                    SigningPluginsView {
                        section = .ipa
                    }
                case .signed:
                    SigningCertificatesView(mode: .signed, embedded: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .zIndex(0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationTitle("签名中心")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { consumePendingJob() }
        .onChange(of: route.pendingJob?.id) { _ in consumePendingJob() }
        .sheet(item: $signingJob) { job in
            SigningSignView(job: job)
                .sheetNotice()
        }
    }

    private func consumePendingJob() {
        guard let job = route.pendingJob else { return }
        route.pendingJob = nil
        section = .ipa
        signingJob = job
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SigningCenterSection.allCases) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            section = item
                        }
                        UX.feedback()
                    } label: {
                        Text(item.title)
                            .font(.subheadline.weight(section == item ? .semibold : .medium))
                            .foregroundStyle(section == item ? Color.white : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background {
                                Capsule()
                                    .fill(section == item ? UX.tint : Color(.tertiarySystemFill))
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(section == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemBackground))
        .contentShape(Rectangle())
    }
}

/// The injection workspace lists usable dylib plugins. Actual injection is
/// performed against a selected IPA from the IPA signing workflow.
private struct SigningPluginsView: View {
    @EnvironmentObject private var manager: DownloadManager
    let onChooseIPA: () -> Void

    private var plugins: [DownloadJob] {
        manager.jobs.filter { job in
            guard job.rawFormat == nil, job.status == .completed,
                  manager.fileURL(job) != nil else { return false }
            return PackageKind(rawValue: job.packageKind ?? "") == .dylib
        }.sorted {
            $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending
        }
    }

    var body: some View {
        List {
            Section {
                if plugins.isEmpty {
                    EmptyState(
                        title: "暂无可注入插件",
                        message: "先在下载或应用包中导入并完成 dylib 插件，再回到这里使用。",
                        symbol: "puzzlepiece.extension"
                    )
                } else {
                    ForEach(plugins) { plugin in
                        HStack(spacing: 12) {
                            AppIcon(url: manager.packageIconURL(plugin) ?? plugin.app.iconURL, size: 42)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: PackageStage.displayName(plugin.app.name))
                                    .font(.body.weight(.medium))
                                Text([plugin.conciseVersionLabel, plugin.app.bundleID]
                                    .filter { !$0.isEmpty }
                                    .joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(.tint)
                        }
                        .padding(.vertical, 3)
                    }
                }
            } header: {
                Text("可用注入插件")
            } footer: {
                Text("选择 IPA 后，在签名操作页勾选需要注入的 dylib。插件会随目标 IPA 一起签名，不会单独安装。")
            }

            Section {
                Button(action: onChooseIPA) {
                    Label("选择 IPA，开始插件注入", systemImage: "signature")
                        .font(.body.weight(.semibold))
                }
                .disabled(plugins.isEmpty)
            }
        }
        .listStyle(.insetGrouped)
        .toolPage()
    }
}
