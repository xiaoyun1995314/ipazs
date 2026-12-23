import SwiftUI
import UIKit

/// A newer ipazs release: what changed, and its installation package.
struct AppUpdateView: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let release: AppRelease
    @State private var selectedVariant: AppRelease.Variant
    @State private var progress: Double?
    @State private var downloaded: URL?
    @State private var share: SharedFile?
    @State private var downloading: Task<Void, Never>?
    @State private var usingBackupDownload = false
    @State private var installing = false
    @State private var installAfterDownload = false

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
                    .disabled(installing || progress != nil)
                    .accessibilityIdentifier("update.install")

                    HStack(spacing: 10) {
                        Button {
                            download(usingBackup: false)
                        } label: {
                            VStack(spacing: 5) {
                                Label("下载安装包", systemImage: "arrow.down.circle")
                                if let progress, !usingBackupDownload {
                                    Text(progress >= 0 ? "\(Int(progress * 100))%" : "正在接收…")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                } else if downloaded != nil {
                                    Text("已下载").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                        .disabled(release.url(for: selectedVariant) == nil || progress != nil || installing)
                        .accessibilityIdentifier("update.download")

                        Button {
                            download(usingBackup: true)
                        } label: {
                            VStack(spacing: 5) {
                                Label("下载安装包（备用）", systemImage: "arrow.down.to.line")
                                if let progress, usingBackupDownload {
                                    Text(progress >= 0 ? "\(Int(progress * 100))%" : "正在接收…")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                } else if downloaded != nil {
                                    Text("已下载").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                        .disabled(release.backupURL(for: selectedVariant) == nil || progress != nil || installing)
                        .accessibilityIdentifier("update.backupDownload")
                    }
                    .disabled(progress != nil || installing)

                    if let progress {
                        if progress >= 0 {
                            ProgressView(value: progress).transition(.opacity)
                        } else {
                            ProgressView().transition(.opacity)
                        }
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
                         : "巨魔设备会调用现有 TrollStore 安装链接；其他设备会按「安装设置」中选定的方式发起安装。也可以单独分享安装包。")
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

    private func download(usingBackup: Bool = false, installWhenFinished: Bool = false) {
        guard downloading == nil else { return }
        let variant = selectedVariant
        usingBackupDownload = usingBackup
        installAfterDownload = installWhenFinished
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
                if installAfterDownload {
                    installAfterDownload = false
                    installDownloaded(file)
                }
            } catch {
                progress = nil
                installAfterDownload = false
                if !(error is CancellationError) { store.errorMessage = AppText.text("下载失败，请检查网络后重试。") }
            }
        }
    }

    /// Sign the freshly downloaded update with the user's saved signing credentials,
    /// then hand that signed IPA to the installation method selected in Settings.
    private func installDownloaded(_ package: URL) {
        guard !installing else { return }
        installing = true
        Task { @MainActor in
            defer { installing = false }
            do {
                // TrollStore accepts the exact downloaded IPA and does not need a signing certificate.
                if AppUpdateService.installedByTrollStore {
                    guard let url = AppUpdateService.trollStoreURL(for: package) else {
                        throw UpdateInstallError.unavailable("找不到刚刚下载的 IPA 文件，无法交给 TrollStore 安装。")
                    }
                    AppUpdateService.markPendingInstall(version: release.version)
                    let opened = await UIApplication.shared.open(url)
                    guard opened else {
                        AppUpdateService.clearPendingInstall()
                        throw UpdateInstallError.unavailable("没有成功打开 TrollStore 安装入口，请检查 TrollStore URL Scheme。")
                    }
                    store.infoMessage = AppText.text("已将刚下载的新版 IPA 交给 TrollStore，请按提示确认安装。")
                    return
                }

                // Inspect the downloaded file itself; never use metadata from the installed old app.
                let app = try await Task.detached(priority: .userInitiated) {
                    try PackageService.inspect(package)
                }.value

                let job = DownloadJob(
                    app: StoreApp(id: app.bundleID, name: app.name, bundleID: app.bundleID, version: app.version),
                    status: .completed
                )

                // Native installation is a device-side install channel and does not need a
                // provisioning profile; keep the exact downloaded IPA for this route.
                if store.settings.usesNativeInstallation {
                    let outcome = try await NativeInstaller.install(package: package, bundleID: app.bundleID) { _ in }
                    guard outcome.after?.installed ?? true else {
                        throw UpdateInstallError.unavailable("原生安装没有完成，下载的新版 IPA 已保留。")
                    }
                    AppUpdateService.markPendingInstall(version: release.version)
                    store.infoMessage = AppText.text(outcome.upgraded ? "已发起新版覆盖安装，请等待系统完成。" : "已发起新版安装，请等待系统完成。")
                    return
                }

                // OTA/certificate installation requires a signed IPA. Sign this exact
                // download with the saved certificate and matching provisioning profile.
                let signedPackage = try await signUpdatePackage(package, app: app)
                let installURL: URL
                if store.settings.automaticInstallation {
                    installURL = try await store.installation.automaticInstallURL(job: job, file: signedPackage)
                } else if store.settings.localInstallation {
                    installURL = try await store.installation.localInstallURL(
                        job: job, file: signedPackage, host: store.settings.localInstallHost
                    )
                } else {
                    installURL = try await store.installation.installURL(
                        job: job, file: signedPackage, plistServer: store.settings.plistServer
                    )
                }

                let opened = await UIApplication.shared.open(installURL)
                guard opened else {
                    store.installation.stopHosting()
                    throw UpdateInstallError.unavailable("无法打开当前安装方式的系统安装入口，已签名的新版 IPA 已保留。")
                }
                AppUpdateService.markPendingInstall(version: release.version)
                store.infoMessage = AppText.text("新版 IPA 已自动签名并发起安装，请在系统弹出的安装页面中确认。")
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
            throw UpdateInstallError.unavailable("没有找到能签名此新版 IPA（\(app.bundleID)）的有效描述文件，请先导入并选择匹配的描述文件。")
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

        let request = SigningRequest(
            ipaURL: package,
            certificateURL: certificateURL,
            profileURL: profileURL,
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
