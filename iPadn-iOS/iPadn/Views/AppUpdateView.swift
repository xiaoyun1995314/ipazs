import SwiftUI
import UIKit

/// A newer ipazs release: what changed, and its installation package.
struct AppUpdateView: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var signing = SigningStore.shared
    let release: AppRelease
    @State private var selectedVariant: AppRelease.Variant
    @State private var progress: Double?
    @State private var downloaded: URL?
    @State private var share: SharedFile?
    @State private var downloading: Task<Void, Never>?
    @State private var usingBackupDownload = false
    @State private var installing = false

    init(release: AppRelease) {
        self.release = release
        _selectedVariant = State(initialValue: AppUpdateService.defaultVariant(for: release))
    }

    private var selectedSize: Int64 {
        release.size(for: selectedVariant)
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("ipazs \(release.version)").font(.title2.weight(.bold))
                    Text([release.published?.formatted(date: .abbreviated, time: .omitted),
                          selectedSize > 0 ? selectedSize.byteLabel : nil,
                          AppText.text("当前 \(AppUpdateService.currentVersion)")].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if release.hasBothVariants {
                Section {
                    Picker("安装包版本", selection: $selectedVariant) {
                        Text("标准版").tag(AppRelease.Variant.standard)
                        Text("精简版").tag(AppRelease.Variant.lite)
                    }
                    .pickerStyle(.segmented)
                    .disabled(progress != nil || installing)
                    .accessibilityIdentifier("update.variant")
                }
            }

            Section {
                if release.url(for: selectedVariant) != nil || release.backupURL(for: selectedVariant) != nil {
                    if let downloaded {
                        Button {
                            installDownloaded(downloaded)
                        } label: {
                            HStack {
                                Label(installing ? "正在准备安装…" : "安装", systemImage: "arrow.down.app")
                                Spacer()
                                if installing { ProgressView() }
                                else { Text("已下载").font(.subheadline).foregroundStyle(.secondary) }
                            }
                        }
                        .disabled(installing)
                        .accessibilityIdentifier("update.install")

                        Button {
                            share = SharedFile(url: downloaded)
                        } label: {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                        .disabled(installing)
                        .accessibilityIdentifier("update.share")
                    } else {
                        if release.url(for: selectedVariant) != nil {
                            Button { download(usingBackup: false) } label: {
                                HStack {
                                    Label(progress == nil ? "下载安装包" : (usingBackupDownload ? "下载安装包" : "正在下载主直链…"), systemImage: "arrow.down.circle")
                                    Spacer()
                                    if let progress, !usingBackupDownload {
                                        if progress >= 0 {
                                            Text("\(Int(progress * 100))%").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                        } else {
                                            Text("已连接，正在接收数据…").font(.subheadline).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .disabled(progress != nil || installing)
                            .accessibilityIdentifier("update.download")
                        }
                        if release.backupURL(for: selectedVariant) != nil {
                            Button { download(usingBackup: true) } label: {
                                Label(progress != nil && usingBackupDownload ? "正在下载备用安装包…" : "下载安装包（备用）", systemImage: "arrow.down.to.line")
                            }
                            .disabled(progress != nil || installing)
                            .accessibilityIdentifier("update.backupDownload")
                        }
                        if let progress {
                            if progress >= 0 {
                                ProgressView(value: progress)
                                    .transition(.opacity)
                            } else {
                                ProgressView()
                                    .transition(.opacity)
                            }
                        }
                    }
                }
                Button {
                    UIApplication.shared.open(release.page)
                } label: {
                    Label("在 GitHub 查看", systemImage: "arrow.up.forward.square")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if release.hasBothVariants {
                        Text("标准版含灵动岛实时活动与桌面小组件（签名需 2 个 App ID）；精简版移除扩展（只需 1 个 App ID），其余功能一致。")
                    }
                    Text(downloaded == nil
                         ? "点击下载安装包。下载完成后可选择「安装」自动处理，或选择「分享」手动交给其他工具。"
                         : "巨魔设备会调用现有 TrollStore 安装链接（由 TrollStore 从发布地址获取安装包）；普通设备会自动匹配证书并通过 OTA 发起安装。也可以单独分享安装包。")
                }
            }

            let notes = AppUpdateService.blocks(release.notes, version: release.version)
            if !notes.isEmpty {
                Section("更新内容") {
                    ReleaseNotesText(blocks: notes).padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("ipazs 更新")
        .navigationBarTitleDisplayMode(.inline)
        .animation(reduceMotion ? nil : .compatibleSnappy(duration: 0.25), value: progress != nil)
        .animation(reduceMotion ? nil : .compatibleSnappy(duration: 0.25), value: downloaded != nil)
        .compatibleOnChange(of: selectedVariant) { next in
            guard progress == nil, !installing else { return }
            downloaded = AppUpdateService.downloadedPackage(for: release, variant: next)
        }
        .sheet(item: $share) { file in ShareSheet(items: [file.url]) }
        .onAppear {
            _ = AppUpdateService.cleanupPendingInstallIfInstalled()
            if downloaded == nil {
                downloaded = AppUpdateService.downloadedPackage(for: release, variant: selectedVariant)
            }
        }
        .onDisappear { if share == nil { downloading?.cancel() } }
    }

    private func download(usingBackup: Bool = false) {
        guard downloading == nil else { return }
        let variant = selectedVariant
        usingBackupDownload = usingBackup
        UX.tapLight()
        progress = 0
        downloading = Task {
            defer { downloading = nil }
            do {
                let file = try await AppUpdateService.download(release, variant: variant, usingBackup: usingBackup) { value in
                    // A late report must not bring back a finished download's bar.
                    Task { @MainActor in if progress != nil { progress = value } }
                }
                progress = nil
                downloaded = file
                UX.success()
            } catch {
                progress = nil
                if !(error is CancellationError) { store.errorMessage = AppText.text("下载失败，请检查网络后重试。") }
            }
        }
    }

    /// Automatically signs the downloaded update in an isolated update folder, then
    /// hands it to the existing OTA service. Signing details are intentionally hidden.
    private func installDownloaded(_ package: URL) {
        guard !installing else { return }
        installing = true
        Task { @MainActor in
            defer { installing = false }
            do {
                if AppUpdateService.installedByTrollStore {
                    guard let url = AppUpdateService.trollStoreURL(for: release, variant: selectedVariant) else {
                        throw UpdateInstallError.unavailable("当前版本没有可用的 TrollStore 安装地址。")
                    }
                    AppUpdateService.markPendingInstall(version: release.version)
                    let opened = await UIApplication.shared.open(url)
                    guard opened else {
                        AppUpdateService.clearPendingInstall()
                        throw UpdateInstallError.unavailable("没有成功打开 TrollStore 安装入口，请检查 TrollStore URL Scheme。")
                    }
                    store.infoMessage = AppText.text("已交给 TrollStore，请按提示确认安装。")
                    return
                }

                let app = try await Task.detached(priority: .userInitiated) {
                    try PackageService.inspect(package)
                }.value
                guard let credentials = matchingCredentials(for: app.bundleID) else {
                    throw UpdateInstallError.unavailable("没有找到匹配的有效证书和描述文件，也没有检测到可调用的免证书安装通道。请先准备证书；越狱设备还需要有 ipazs 可调用的安装服务。")
                }

                let signedSibling = InstallCoordinator.signedSibling(of: package)
                try? FileManager.default.removeItem(at: signedSibling)
                let request = SigningRequest(
                    ipaURL: package,
                    certificateURL: signing.certificateURL(for: credentials.certificate),
                    profileURL: signing.profileURL(for: credentials.profile),
                    password: credentials.password,
                    sourceName: "",
                    bundleIdentifier: "",
                    displayName: "",
                    version: "",
                    appIconURL: nil,
                    embedProvision: true,
                    injections: [],
                    embeddedPluginsToRemove: [],
                    entitlementsData: nil,
                    outputDirectory: package.deletingLastPathComponent()
                )
                let signed = try await Task.detached(priority: .userInitiated) {
                    try SigningEngine.sign(request: request)
                }.value

                guard signed.standardizedFileURL == signedSibling.standardizedFileURL else {
                    throw UpdateInstallError.unavailable("签名文件路径异常，已保留安装包，请重试。")
                }
                // accept 使用原始包作为查找锚点；Coordinator 会解析同目录的 -signed.ipa。
                // 在调用前再次确认它实际解析到的文件就是本次签名产物，避免误把原包交给安装流程。
                guard let installerPackage = InstallCoordinator.resolvableSignedPackage(for: package),
                      installerPackage.standardizedFileURL == signed.standardizedFileURL else {
                    throw UpdateInstallError.unavailable("安装器未能识别刚生成的签名文件，已保留安装包，请重试。")
                }
                let outcome = try await InstallCoordinator.shared.accept(
                    package: package,
                    bundleID: app.bundleID,
                    source: .local,
                    method: .overTheAir,
                    installation: store.installation,
                    progress: { _ in }
                )
                guard outcome.signedOrOTA else {
                    throw UpdateInstallError.unavailable("安装入口未能成功打开，安装包已保留。")
                }
                AppUpdateService.markPendingInstall(version: release.version)
                store.infoMessage = AppText.text("已发起安装，请在系统弹出的安装页面中确认。")
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    /// Keep the user's current certificate preference, but automatically pair it with
    /// a compatible profile; if it cannot work, try other imported certificates.
    private func matchingCredentials(for bundleID: String) -> (certificate: SigningCertificate, profile: SigningProfile, password: String)? {
        let selected = signing.selectedCertificate
        let candidates = ([selected].compactMap { $0 } + signing.certificates.filter { $0.id != selected?.id })
        for certificate in candidates {
            if let expiry = certificate.expiresAt, expiry <= Date() { continue }
            let certificateURL = signing.certificateURL(for: certificate)
            guard FileManager.default.fileExists(atPath: certificateURL.path),
                  let password = signing.password(for: certificate) else { continue }

            let best = signing.bestProfile(for: bundleID, certificate: certificate)
            let profiles = ([signing.selectedProfile, best].compactMap { $0 } + signing.profiles)
            var seen = Set<UUID>()
            for profile in profiles where seen.insert(profile.id).inserted {
                if let expiry = profile.expiresAt, expiry <= Date() { continue }
                guard profile.covers(bundleID: bundleID),
                      FileManager.default.fileExists(atPath: signing.profileURL(for: profile).path) else { continue }
                if !certificate.teamID.isEmpty && !profile.teamID.isEmpty && certificate.teamID != profile.teamID {
                    continue
                }
                if let allowed = profile.certificates, !allowed.isEmpty {
                    guard let rawFingerprint = certificate.fingerprint else { continue }
                    let fingerprint = rawFingerprint.replacingOccurrences(of: ":", with: "").uppercased()
                    let allowedFingerprints = allowed.compactMap {
                        $0.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased()
                    }
                    guard !fingerprint.isEmpty, allowedFingerprints.contains(fingerprint) else { continue }
                }
                return (certificate, profile, password)
            }
        }
        return nil
    }
}

private enum UpdateInstallError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        }
    }
}

/// Release notes from Markdown: section headings, bullets and paragraphs,
/// with inline links and emphasis.
private struct ReleaseNotesText: View {
    let blocks: [AppUpdateService.NoteBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .heading(let text):
                    Text(inline(text)).font(.subheadline.weight(.semibold))
                        .padding(.top, index == 0 ? 0 : 6)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(inline(text))
                    }
                    .font(.subheadline)
                case .paragraph(let text):
                    Text(inline(text)).font(.subheadline)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
