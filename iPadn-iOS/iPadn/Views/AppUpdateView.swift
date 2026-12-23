import SwiftUI
import UIKit

/// A newer ipazs release: what changed, and its installation package.
struct AppUpdateView: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let release: AppRelease
    @State private var selectedVariant: AppRelease.Variant
    @State private var mainDownloadProgress: Double?
    @State private var backupDownloadProgress: Double?
    @State private var downloaded: URL?
    @State private var share: SharedFile?
    @State private var downloading: Task<Void, Never>?
    @State private var usingBackupDownload = false
    @State private var completedDownloadUsingBackup: Bool?
    @State private var switchingDownload = false
    @State private var installing = false
    @State private var installAfterDownload = false

    init(release: AppRelease) {
        self.release = release
        _selectedVariant = State(initialValue: AppUpdateService.defaultVariant(for: release))
    }

    private var selectedSize: Int64 {
        release.size(for: selectedVariant)
    }

    private var activeProgress: Double? {
        usingBackupDownload ? backupDownloadProgress : mainDownloadProgress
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
                    .disabled(downloading != nil || installing || switchingDownload)
                    .accessibilityIdentifier("update.variant")
                }
            }

            Section {
                Button {
                    if let downloaded {
                        installDownloaded(downloaded)
                    } else {
                        download(usingBackup: false, installWhenFinished: true)
                    }
                } label: {
                    HStack {
                        Label(installing ? "正在准备安装…" : "安装", systemImage: "arrow.down.app")
                        Spacer()
                        if installing { ProgressView() }
                        else if downloaded != nil { Text("已下载").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                .disabled(installing || downloading != nil || switchingDownload)
                .accessibilityIdentifier("update.install")

                HStack(spacing: 10) {
                    Button {
                        requestDownload(usingBackup: false)
                    } label: {
                        VStack(spacing: 5) {
                            Label(usingBackupDownload && downloading != nil ? "切换到主下载" : "下载安装包", systemImage: "arrow.down.circle")
                            if switchingDownload {
                                Text("正在切换…").font(.caption).foregroundStyle(.secondary)
                            } else if downloading != nil && !usingBackupDownload, let value = mainDownloadProgress {
                                Text(value >= 0 ? "\(Int(value * 100))%" : "正在接收…")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            } else if downloaded != nil && completedDownloadUsingBackup == false {
                                Text("下载完成").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity).frame(height: 64)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .disabled(release.url(for: selectedVariant) == nil || installing || switchingDownload)
                    .accessibilityIdentifier("update.download")

                    Button {
                        requestDownload(usingBackup: true)
                    } label: {
                        VStack(spacing: 5) {
                            Label(!usingBackupDownload && downloading != nil ? "切换到备用下载" : "下载安装包（备用）", systemImage: "arrow.down.circle")
                            if switchingDownload {
                                Text("正在切换…").font(.caption).foregroundStyle(.secondary)
                            } else if downloading != nil && usingBackupDownload, let value = backupDownloadProgress {
                                Text(value >= 0 ? "\(Int(value * 100))%" : "正在接收…")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            } else if downloaded != nil && completedDownloadUsingBackup == true {
                                Text("下载完成").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity).frame(height: 64)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .disabled(release.backupURL(for: selectedVariant) == nil || installing || switchingDownload)
                    .accessibilityIdentifier("update.backupDownload")
                }

                if downloading != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(usingBackupDownload ? "备用下载进度" : "主下载进度")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            if let value = activeProgress, value >= 0 {
                                Text("\(Int(value * 100))%")
                                    .font(.subheadline.monospacedDigit().weight(.semibold))
                            } else {
                                Text("正在接收…").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let value = activeProgress, value >= 0 {
                            ProgressView(value: value).progressViewStyle(.linear).tint(.accentColor)
                            if selectedSize > 0 {
                                Text("约 \(Int64(Double(selectedSize) * value).byteLabel) / \(selectedSize.byteLabel)")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                    }
                    .padding(.vertical, 4)
                    .transition(.opacity)
                }

                if let downloaded {
                    Button {
                        share = SharedFile(url: downloaded)
                    } label: {
                        Label("分享安装包", systemImage: "square.and.arrow.up")
                    }
                    .disabled(installing)
                    .accessibilityIdentifier("update.share")
                }

                NavigationLink {
                    WebBrowserView(url: release.page, embedded: true)
                } label: {
                    Label("在 GitHub 查看", systemImage: "arrow.up.forward.square")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if release.hasBothVariants {
                        Text("标准版含灵动岛实时活动与桌面小组件（签名需 2 个 App ID）；精简版移除扩展（只需 1 个 App ID），其余功能一致。")
                    }
                    Text(downloaded == nil
                         ? "点击「安装」会自动下载新版 IPA，使用签名中心证书和匹配描述文件签名后，通过一键安装流程发起安装；也可以单独下载或分享安装包。"
                         : "点击「安装」会先用签名中心已选的证书和匹配描述文件自动签名，再通过原来的一键安装流程发起安装。也可以单独分享安装包。")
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
        .animation(reduceMotion ? nil : .compatibleSnappy(duration: 0.25), value: downloading != nil)
        .animation(reduceMotion ? nil : .compatibleSnappy(duration: 0.25), value: downloaded != nil)
        .compatibleOnChange(of: selectedVariant) { next in
            guard downloading == nil, !installing else { return }
            downloaded = AppUpdateService.downloadedPackage(for: release, variant: next)
            completedDownloadUsingBackup = UserDefaults.standard.object(forKey: downloadSourceKey(for: next)) as? Bool
        }
        .sheet(item: $share) { file in ShareSheet(items: [file.url]) }
        .onAppear {
            _ = AppUpdateService.cleanupPendingInstallIfInstalled()
            if downloaded == nil {
                downloaded = AppUpdateService.downloadedPackage(for: release, variant: selectedVariant)
            }
            completedDownloadUsingBackup = UserDefaults.standard.object(forKey: downloadSourceKey(for: selectedVariant)) as? Bool
        }
        .onDisappear { if share == nil { downloading?.cancel() } }
    }

    private func downloadSourceKey(for variant: AppRelease.Variant) -> String {
        "app_update_download_source_backup_\(release.version)_\(variant.rawValue)"
    }

    /// Tapping the other source while downloading cancels the active transfer,
    /// waits for its cancellation to finish, then starts the requested source.
    private func requestDownload(usingBackup: Bool) {
        guard !installing, !switchingDownload else { return }
        guard downloading != nil else {
            download(usingBackup: usingBackup)
            return
        }
        guard usingBackup != usingBackupDownload else { return }
        switchDownload(toBackup: usingBackup)
    }

    private func switchDownload(toBackup: Bool) {
        guard let activeDownload = downloading else {
            download(usingBackup: toBackup)
            return
        }
        switchingDownload = true
        installAfterDownload = false
        activeDownload.cancel()
        Task { @MainActor in
            await activeDownload.value
            switchingDownload = false
            if usingBackupDownload { backupDownloadProgress = nil } else { mainDownloadProgress = nil }
            downloading = nil
            guard !installing else { return }
            download(usingBackup: toBackup)
        }
    }

    private func download(usingBackup: Bool = false, installWhenFinished: Bool = false) {
        guard downloading == nil else { return }
        let variant = selectedVariant
        usingBackupDownload = usingBackup
        installAfterDownload = installWhenFinished
        UX.tapLight()
        if usingBackup { backupDownloadProgress = 0 } else { mainDownloadProgress = 0 }
        downloading = Task {
            defer { downloading = nil }
            do {
                let file = try await AppUpdateService.download(release, variant: variant, usingBackup: usingBackup) { value in
                    // A late report must not bring back a finished download's bar.
                    Task { @MainActor in
                        guard downloading != nil, usingBackupDownload == usingBackup else { return }
                        if usingBackup { backupDownloadProgress = value }
                        else { mainDownloadProgress = value }
                    }
                }
                if usingBackup { backupDownloadProgress = nil } else { mainDownloadProgress = nil }
                downloaded = file
                completedDownloadUsingBackup = usingBackup
                UserDefaults.standard.set(usingBackup, forKey: downloadSourceKey(for: variant))
                UX.success()
                if installAfterDownload {
                    installAfterDownload = false
                    installDownloaded(file)
                }
            } catch {
                if usingBackup { backupDownloadProgress = nil } else { mainDownloadProgress = nil }
                installAfterDownload = false
                if !(error is CancellationError) { store.errorMessage = AppText.text("下载失败，请检查网络后重试。") }
            }
        }
    }

    /// Sign the freshly downloaded IPA with the saved P12/profile, then use the
    /// existing one-tap OTA installer. This update flow intentionally does not
    /// route through NativeInstaller, TrollStore, local-certificate or proxy modes.
    private func installDownloaded(_ package: URL) {
        guard !installing else { return }
        installing = true
        Task { @MainActor in
            defer { installing = false }
            do {
                // Always inspect and sign the exact downloaded IPA, not the installed app.
                let app = try await Task.detached(priority: .userInitiated) {
                    try PackageService.inspect(package)
                }.value
                let signedPackage = try await signUpdatePackage(package, app: app)
                let job = DownloadJob(
                    app: StoreApp(id: app.bundleID, name: app.name, bundleID: app.bundleID, version: app.version),
                    status: .completed
                )

                // Reuse the original one-tap installation route with the signed local IPA.
                let installURL = try await store.installation.automaticInstallURL(
                    job: job,
                    file: signedPackage
                )
                let opened = await UIApplication.shared.open(installURL)
                guard opened else {
                    store.installation.stopHosting()
                    throw UpdateInstallError.unavailable("无法打开一键安装入口，已签名的新版 IPA 已保留。")
                }
                AppUpdateService.markPendingInstall(version: release.version)
                store.infoMessage = AppText.text("新版 IPA 已使用签名中心证书自动签名，并已发起一键安装，请在系统弹出的安装页面中确认。")
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    /// Reuses the same certificate, provisioning-profile and Zsign engine as the Signing page.
    @MainActor
    private func signUpdatePackage(_ package: URL, app: StoreApp) async throws -> URL {
        let signing = SigningStore.shared
        guard let certificate = signing.selectedCertificate else {
            throw UpdateInstallError.unavailable("尚未选择签名证书，请先到「签名中心 → 证书管理」选择证书。")
        }
        if let expiry = certificate.expiresAt, expiry <= Date() {
            throw UpdateInstallError.unavailable("所选签名证书已过期，请更换证书后再安装。")
        }

        let selectedProfileAllowsCertificate: (SigningProfile) -> Bool = { candidate in
            guard let allowed = candidate.certificates, !allowed.isEmpty else { return true }
            guard let fingerprint = certificate.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased() else { return false }
            return allowed.contains {
                $0.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased() == fingerprint
            }
        }
        let profile: SigningProfile
        if let selected = signing.selectedProfile,
           selected.covers(bundleID: app.bundleID),
           selected.expiresAt == nil || selected.expiresAt! > Date(),
           (certificate.teamID.isEmpty || selected.teamID.isEmpty || certificate.teamID == selected.teamID),
           selectedProfileAllowsCertificate(selected) {
            profile = selected
        } else if let matched = signing.bestProfile(for: app.bundleID, certificate: certificate) {
            profile = matched
        } else {
            let availablePatterns = signing.profiles.map(\.bundleIDPattern).filter { !$0.isEmpty }.sorted()
            let profileDetails = availablePatterns.isEmpty
                ? "当前没有已导入的描述文件。" 
                : "已导入描述文件的 Bundle ID 规则：\(availablePatterns.joined(separator: "、"))。" 
            throw UpdateInstallError.unavailable(
                "找不到适用于新版 IPA 主应用的有效描述文件。实际 Bundle ID：\(app.bundleID)。\(profileDetails)请确认描述文件的 App ID 与此 Bundle ID 匹配，并且证书、Team ID 和有效期均正确。" 
            )
        }

        if let expiry = profile.expiresAt, expiry <= Date() {
            throw UpdateInstallError.unavailable("匹配的描述文件已过期，请更换描述文件后再安装。")
        }
        if !certificate.teamID.isEmpty, !profile.teamID.isEmpty, certificate.teamID != profile.teamID {
            throw UpdateInstallError.unavailable("签名证书与描述文件的 Team ID 不匹配。")
        }
        if let allowed = profile.certificates, !allowed.isEmpty {
            guard let fingerprint = certificate.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased() else {
                throw UpdateInstallError.unavailable("无法读取证书指纹，不能确认此证书是否受描述文件授权。")
            }
            let allowedFingerprints = allowed.compactMap {
                $0.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased()
            }
            guard allowedFingerprints.contains(fingerprint) else {
                throw UpdateInstallError.unavailable("当前签名证书不在描述文件允许的证书列表中。")
            }
        }

        let certificateURL = signing.certificateURL(for: certificate)
        let profileURL = signing.profileURL(for: profile)
        guard FileManager.default.fileExists(atPath: certificateURL.path),
              FileManager.default.fileExists(atPath: profileURL.path) else {
            throw UpdateInstallError.unavailable("签名证书或描述文件文件缺失，请重新导入。")
        }
        guard let password = signing.password(for: certificate) else {
            throw UpdateInstallError.unavailable("无法从钥匙串读取证书密码，请重新导入证书。")
        }

        var profileURLsByPattern: [String: String] = [:]
        for candidate in signing.profiles {
            guard !candidate.bundleIDPattern.isEmpty,
                  candidate.expiresAt == nil || candidate.expiresAt! > Date(),
                  certificate.teamID.isEmpty || candidate.teamID.isEmpty || candidate.teamID == certificate.teamID,
                  selectedProfileAllowsCertificate(candidate) else { continue }
            profileURLsByPattern[candidate.bundleIDPattern] = signing.profileURL(for: candidate).path
        }
        // 确保当前用于主应用的描述文件也进入扩展匹配候选集。
        profileURLsByPattern[profile.bundleIDPattern] = profileURL.path

        let request = SigningRequest(
            ipaURL: package,
            certificateURL: certificateURL,
            profileURL: profileURL,
            profileURLsByBundleIDPattern: profileURLsByPattern,
            primaryProfileBundleIDPattern: profile.bundleIDPattern,
            password: password,
            sourceName: app.name,
            embedProvision: true,
            outputDirectory: signing.signedOutputDirectory
        )
        return try await Task.detached(priority: .userInitiated) {
            try SigningEngine.sign(request: request)
        }.value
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
