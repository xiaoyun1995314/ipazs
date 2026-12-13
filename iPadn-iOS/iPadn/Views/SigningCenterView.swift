import SwiftUI
import UIKit

/// 顶部分类对应签名中心中的独立工作区。
enum SigningCenterSection: String, CaseIterable, Identifiable {
    case ipa
    case signed
    case plugins
    case zip
    case certificates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ipa: return "IPA项目"
        case .signed: return "已签名"
        case .plugins: return "插件"
        case .zip: return "ZIP"
        case .certificates: return "证书管理"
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
                case .signed:
                    SigningCertificatesView(mode: .signed, embedded: true)
                case .plugins:
                    PackagesView(isPluginLibrary: true)
                case .zip:
                    PackagesView(isZIPLibrary: true)
                case .certificates:
                    SigningCertificatesView(mode: .certificates, embedded: true)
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
            SigningSignView(job: job, sourceIPAURL: nil)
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


