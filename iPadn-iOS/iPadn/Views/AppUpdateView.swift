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
                    .disabled(downloading != nil || switchingDownload)
                    .accessibilityIdentifier("update.variant")
                }
            }

            Section {
                HStack(spacing: 10) {
                    Button {
                        requestDownload(usingBackup: false)
                    } label: {
                        VStack(spacing: 5) {
                            Label(usingBackupDownload && downloading != nil ? "切换到主下载" : "下载安装包", systemImage: "arrow.down.circle")
                            if switchingDownload {
                                Text("正在切换…").font(.caption).foregroundStyle(.secondary)
                            } else if downloading != nil && !usingBackupDownload {
                                Text("正在下载")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if downloaded != nil && completedDownloadUsingBackup == false {
                                Text("下载完成").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity).frame(height: 64)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .disabled(release.url(for: selectedVariant) == nil || switchingDownload)
                    .accessibilityIdentifier("update.download")

                    Button {
                        requestDownload(usingBackup: true)
                    } label: {
                        VStack(spacing: 5) {
                            Label(!usingBackupDownload && downloading != nil ? "切换到备用下载" : "下载安装包（备用）", systemImage: "arrow.down.circle")
                            if switchingDownload {
                                Text("正在切换…").font(.caption).foregroundStyle(.secondary)
                            } else if downloading != nil && usingBackupDownload {
                                Text("正在下载")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if downloaded != nil && completedDownloadUsingBackup == true {
                                Text("下载完成").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity).frame(height: 64)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .disabled(installing || switchingDownload)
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

                Button {
                    openInstallerPicker()
                } label: {
                    HStack {
                        Label("安装新版本", systemImage: "arrow.down.app")
                        Spacer()
                        if downloaded != nil { Text("已下载").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                .disabled(downloaded == nil || downloading != nil || switchingDownload)
                .accessibilityIdentifier("update.install")

                if let downloaded {
                    Button {
                        share = SharedFile(url: downloaded)
                    } label: {
                        Label("分享安装包", systemImage: "square.and.arrow.up")
                    }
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
                         ? "先下载新版 IPA；下载完成后，点击「安装新版本」会弹出系统分享面板，可选择已安装的签名工具继续签名和安装。"
                         : "新版 IPA 已保存到本机。点击「安装新版本」后，在系统分享面板中选择签名工具；也可以单独分享安装包。")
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
        guard !switchingDownload else { return }
        if usingBackup, release.backupURL(for: selectedVariant) == nil {
            store.errorMessage = AppText.text("备用下载地址未配置，或配置版本与当前发布版本不一致，请等待管理员更新。")
            return
        }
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

    private func download(usingBackup: Bool = false) {
        guard downloading == nil else { return }
        let variant = selectedVariant
        usingBackupDownload = usingBackup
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
            } catch {
                if usingBackup { backupDownloadProgress = nil } else { mainDownloadProgress = nil }
                if !(error is CancellationError) { store.errorMessage = AppText.text("下载失败，请检查网络后重试。") }
            }
        }
    }

    /// Validate the saved release package again, then let the user choose a signing tool.
    private func openInstallerPicker() {
        guard let verified = AppUpdateService.downloadedPackage(for: release, variant: selectedVariant) else {
            downloaded = nil
            store.errorMessage = AppText.text("安装包校验未通过或文件已失效，请重新下载新版 IPA。")
            return
        }
        downloaded = verified
        share = SharedFile(url: verified)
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
