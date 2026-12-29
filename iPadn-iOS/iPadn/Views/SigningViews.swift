// 阶段三：签名页 UI。
//
// 在 SigningStore（证书/描述文件库）与 SigningEngine（签名引擎）之上，提供三个
// 最小可用界面：
//   1. SigningCertificatesView —— 证书管理（p12 导入/选中/删除、mobileprovision
//      导入/选中/删除），并列出已签名产物；
//   2. SigningSignView —— 从原始 IPA 进入的签名操作页：选证书/描述文件、勾选插件
//      注入、可选改 bundleID/显示名、一键签名（带进度条）；
//   3. 签名结果：分享 / 保存导出 / 原生安装（能力门控，不可用时隐藏）。
//
// 不引入灵动岛、OTA 自动安装、本地 HTTP 服务器、复杂历史时间线。多语言先硬编码中文。

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI
import ZIPFoundation

// MARK: - 证书管理页

/// 签名证书管理：导入 p12（弹密码框）、导入 mobileprovision、选中、删除；
/// 下方列出已签名产物，可分享 / 保存 / 删除。
struct SigningCertificatesView: View {
    /// nil 保留旧的完整证书管理页；签名中心按顶栏分类显示单独内容。
    var mode: SigningCenterSection? = nil
    var embedded = false
    @EnvironmentObject private var store: ToolStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ObservedObject private var signing = SigningStore.shared

    @State private var installingSigned: URL?
    @State private var deletingSigned: URL?
    @State private var importKind: ImportKind = .p12
    /// 在打开系统选择器前固定本次导入类型，避免 sheet 延迟关闭期间状态变化导致证书/描述文件走错解析器。
    @State private var pendingImportKind: ImportKind = .p12
    @State private var importing = false
    /// 文件选择器仍持有授权时先读入 Data，避免 sheet 关闭后再访问临时/安全作用域 URL。
    @State private var pendingImportResult: Result<(data: Data, fileName: String), Error>?
    /// 待输入密码的 p12 原始数据（文件选择器读到）。
    @State private var pendingP12Data: Data?
    @State private var p12OriginalFileName = "证书.p12"
    @State private var p12Password = ""
    @State private var p12Importing = false
    @State private var credentialImporting = false
    @State private var issue: String?
    @State private var deletingCertificate: SigningCertificate?
    @State private var deletingProfile: SigningProfile?
    @State private var presentation: PackageFilePresentation?
    @State private var signedFiles: [SignedFile] = []
    @State private var signedApps: [URL: StoreApp] = [:]
    @State private var signedIcons: [URL: URL] = [:]
    @State private var credentialTab: CredentialTab = .certificates
    @State private var selectionMode = false
    @State private var selectedSignedURLs = Set<URL>()
    @State private var selectedCertificateIDs = Set<UUID>()
    @State private var selectedProfileIDs = Set<UUID>()
    @State private var confirmingBatchDelete = false

    private enum CredentialTab: Hashable {
        case certificates
        case profiles
    }

    private enum ImportKind { case p12, profile, zip }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                NavigationStack { content }
            }
        }
    }

    private var content: some View {
        Form {
            if credentialImporting {
                Section {
                    ProgressView("正在导入证书或描述文件…")
                }
            }
            if mode == nil {
                certificateSection
                profileSection
                signedSection
            } else if mode == .certificates {
                Section {
                    Picker("管理项目", selection: $credentialTab) {
                        Text("证书").tag(CredentialTab.certificates)
                        Text("描述文件").tag(CredentialTab.profiles)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                if credentialTab == .certificates {
                    certificateSection
                } else {
                    profileSection
                }
            } else if mode == .signed {
                signedSection
            }
        }
            .toolPage()
            .safeAreaInset(edge: .bottom) {
                if embedded && selectionMode {
                    HStack(spacing: 0) {
                        Button("全选") { selectAllVisibleItems() }
                            .frame(maxWidth: .infinity, minHeight: 48)
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 24)
                        Button("删除 (\(selectedCount))", systemImage: "trash", role: .destructive) {
                            confirmingBatchDelete = true
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .disabled(selectedCount == 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if embedded && canSelectItems {
                    Button(selectionMode ? "取消" : "选择") {
                        selectionMode.toggle()
                        if !selectionMode { clearSelection() }
                        UX.feedback()
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(UX.tint)
                    .padding(.horizontal, 22).padding(.vertical, 13)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    .padding(.trailing, 20).padding(.bottom, selectionMode ? 78 : 20)
                }
            }
            .actionConfirmation(isPresented: $confirmingBatchDelete,
                                title: "确定删除选中的 \(selectedCount) 项？",
                                message: "删除后无法恢复，请谨慎操作。",
                                confirmTitle: "删除所选", destructive: true) {
                deleteSelectedItems()
            }
            .navigationTitle(embedded ? (selectionMode ? "已选 \(selectedCount) 项" : "签名中心") : (mode?.title ?? "签名证书"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $importing, onDismiss: {
                // 先让系统文件选择器完全退出，再读取文件/弹出 p12 密码页，
                // 避免两个 sheet 在同一轮状态更新中抢占展示。
                let result = pendingImportResult
                let kind = pendingImportKind
                pendingImportResult = nil
                if let result {
                    Task { @MainActor in
                        await Task.yield()
                        await handleImportResult(result, kind: kind)
                    }
                }
            }) {
                PackageDocumentPicker(contentTypes: [.data], allowsMultipleSelection: false) { result in
                    // 必须在 UIDocumentPicker 回调期间读取文件；等 sheet 关闭后，
                    // 第三方文件提供器可能已撤销临时 URL 的访问授权。
                    switch result {
                    case .success(let urls):
                        if let url = urls.first {
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            do {
                                // 与 IPA 导入的 PackageImportService.prepare 保持一致：
                                // 通过 NSFileCoordinator 读取文件提供器的可读副本，
                                // 等协调读取结束后再关闭选择器并解析证书/描述文件。
                                var coordinationError: NSError?
                                var readError: Error?
                                var importedData: Data?
                                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readableURL in
                                    do { importedData = try Data(contentsOf: readableURL) }
                                    catch { readError = error }
                                }
                                if let coordinationError { throw coordinationError }
                                if let readError { throw readError }
                                guard let importedData, !importedData.isEmpty else {
                                    throw NSError(domain: "SigningCenter", code: 2,
                                                  userInfo: [NSLocalizedDescriptionKey: "文件为空或无法读取"])
                                }
                                pendingImportResult = .success((data: importedData, fileName: url.lastPathComponent))
                            } catch {
                                pendingImportResult = .failure(error)
                            }
                        } else {
                            pendingImportResult = nil
                        }
                    case .failure(let error):
                        pendingImportResult = .failure(error)
                    }
                    importing = false
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: Binding(get: { pendingP12Data != nil },
                                        set: { if !$0 { pendingP12Data = nil; p12Password = "" } })) {
                passwordSheet
            }
            .actionConfirmation(
                isPresented: Binding(get: { deletingCertificate != nil },
                                     set: { if !$0 { deletingCertificate = nil } }),
                title: "删除证书？",
                message: "删除后该证书及其密码将从本机移除，已签名的包不受影响。",
                confirmTitle: "删除",
                destructive: true
            ) {
                if let certificate = deletingCertificate { signing.deleteCertificate(certificate) }
                deletingCertificate = nil
                store.infoMessage = AppText.text("证书已删除")
            }
            .actionConfirmation(
                isPresented: Binding(get: { deletingProfile != nil },
                                     set: { if !$0 { deletingProfile = nil } }),
                title: "删除描述文件？",
                message: "删除后该描述文件将从本机移除，已签名的包不受影响。",
                confirmTitle: "删除",
                destructive: true
            ) {
                if let profile = deletingProfile { signing.deleteProfile(profile) }
                deletingProfile = nil
                store.infoMessage = AppText.text("描述文件已删除")
            }
            .packageFilePresenter($presentation)
            .onAppear { refreshSigned() }
            .compatibleOnChange(of: credentialTab) { _ in clearSelection() }
    }

    // MARK: 证书 section

    private var certificateSection: some View {
        Section {
            if signing.certificates.isEmpty {
                EmptyState(title: "尚未导入证书",
                           message: "导入 p12 证书后才能对 IPA 签名。",
                           symbol: "person.badge.key")
            } else {
                ForEach(signing.certificates) { certificate in
                    certificateRow(certificate)
                }
            }
            Button {
                importKind = .p12
                pendingImportKind = .p12
                importing = true
            } label: {
                Label("导入 p12 证书", systemImage: "square.and.arrow.down")
            }
            .disabled(credentialImporting)
            Button {
                importKind = .zip
                pendingImportKind = .zip
                importing = true
            } label: {
                Label("导入证书 ZIP（可包含描述文件）", systemImage: "archivebox")
            }
            .disabled(credentialImporting)
        } header: {
            Text("证书（p12）——导入可能不成功，多试试")
        } footer: {
            Text("证书仅保存在这台设备上，不会上传。")
        }
    }

    private func certificateRow(_ certificate: SigningCertificate) -> some View {
        let selected = signing.selectedCertificateID == certificate.id
        return Button {
            if selectionMode && embedded {
                if !selectedCertificateIDs.insert(certificate.id).inserted { selectedCertificateIDs.remove(certificate.id) }
            } else {
                signing.selectCertificate(certificate.id)
            }
            UX.feedback()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: certificate.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    let detail = [
                        certificate.teamID.isEmpty ? nil : "Team \(certificate.teamID)",
                        certificate.expiresAt.map { "有效期至 \($0.formatted(date: .abbreviated, time: .omitted))" }
                    ].compactMap { $0 }.joined(separator: " · ")
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if selectionMode && embedded {
                    Image(systemName: selectedCertificateIDs.contains(certificate.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selectedCertificateIDs.contains(certificate.id) ? UX.tint : .secondary)
                } else {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(UX.tint)
                    }
                    Button(role: .destructive) {
                        deletingCertificate = certificate
                    } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    // MARK: 描述文件 section

    private var profileSection: some View {
        Section {
            if signing.profiles.isEmpty {
                EmptyState(title: "尚未导入描述文件",
                           message: "导入 mobileprovision 后设备才能安装签名包。",
                           symbol: "doc.badge.ellipsis")
            } else {
                ForEach(signing.profiles) { profile in
                    profileRow(profile)
                }
            }
            Button {
                importKind = .profile
                pendingImportKind = .profile
                importing = true
            } label: {
                Label("导入 mobileprovision", systemImage: "square.and.arrow.down")
            }
            .disabled(credentialImporting)
        } header: {
            Text("描述文件（mobileprovision）——导入可能不成功，多试试")
        }
    }

    private func profileRow(_ profile: SigningProfile) -> some View {
        let selected = signing.selectedProfileID == profile.id
        return Button {
            if selectionMode && embedded {
                if !selectedProfileIDs.insert(profile.id).inserted { selectedProfileIDs.remove(profile.id) }
            } else {
                signing.selectProfile(profile.id)
            }
            UX.feedback()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: profile.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    let devices = profile.provisionsAllDevices == true ? "全设备" : "\(profile.deviceCount) 台设备"
                    let detail = [
                        profile.teamID.isEmpty ? nil : "Team \(profile.teamID)",
                        devices,
                        profile.expiresAt.map { "有效期至 \($0.formatted(date: .abbreviated, time: .omitted))" }
                    ].compactMap { $0 }.joined(separator: " · ")
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if selectionMode && embedded {
                    Image(systemName: selectedProfileIDs.contains(profile.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selectedProfileIDs.contains(profile.id) ? UX.tint : .secondary)
                } else {
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(UX.tint) }
                    Button(role: .destructive) { deletingProfile = profile } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    // MARK: 已签名产物 section

    private var signedSection: some View {
        Section {
            if signedFiles.isEmpty {
                EmptyState(title: "暂无已签名的包",
                           message: "签名完成后，产物会保存在这里，可直接安装、分享或导出。",
                           symbol: "checkmark.seal")
            } else {
                ForEach(signedFiles) { file in
                    signedRow(file)
                }
            }
        } header: {
            Text("已签名的包")
        } footer: {
            Text("签名产物集中保存在本机；安装、分享、导出和删除都可在这里完成。")
        }
    }

    private func signedRow(_ file: SignedFile) -> some View {
        let app = signedApps[file.url]
        let displayName = app?.name.isEmpty == false ? app!.name : file.url.deletingPathExtension().lastPathComponent
        let subtitle = app?.version.isEmpty == false ? "版本 " + app!.version : file.detail
        return HStack(alignment: .center, spacing: 14) {
            if selectionMode && embedded {
                Image(systemName: selectedSignedURLs.contains(file.url) ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(selectedSignedURLs.contains(file.url) ? UX.tint : .secondary)
            }
            AppIcon(url: signedIcons[file.url], size: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if !selectionMode {
                if installingSigned == file.url {
                    ProgressView().frame(width: 30, height: 30)
                } else {
                    Button("安装") { installSigned(file) }
                        .font(.subheadline.weight(.semibold)).disabled(installingSigned != nil)
                }
            }
            if !selectionMode { Menu {
                Button("分享", systemImage: "square.and.arrow.up") {
                    export(file.url, kind: .share)
                }
                Button("保存导出", systemImage: "folder") {
                    export(file.url, kind: .save)
                }
                Button("删除", systemImage: "trash", role: .destructive) {
                    deletingSigned = file.url
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .disabled(installingSigned != nil)
            }
        }
        .contentShape(Rectangle())
        // Use a simultaneous gesture so the row-selection tap never swallows
        // the child Install / Menu button actions in the signed IPA list.
        .simultaneousGesture(TapGesture().onEnded {
            if selectionMode && embedded { toggleSignedSelection(file.url) }
        })
        .padding(.vertical, 4)
        .confirmationDialog("删除这个签名包？", isPresented: Binding(
            get: { deletingSigned == file.url },
            set: { if !$0 { deletingSigned = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                do {
                    try FileManager.default.removeItem(at: file.url)
                    refreshSigned()
                } catch {
                    store.errorMessage = error.localizedDescription
                }
                deletingSigned = nil
            }
            Button("取消", role: .cancel) { deletingSigned = nil }
        } message: {
            Text("只删除本机保存的签名产物，不会影响原始 IPA。")
        }
    }

    private func installSigned(_ file: SignedFile) {
        guard installingSigned == nil else { return }
        installingSigned = file.url
        Task { @MainActor in
            defer { installingSigned = nil }
            do {
                guard let app = try? PackageService.inspect(file.url, preferInfoPlistName: true) else {
                    throw NSError(domain: "SigningCenter", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "无法读取 IPA 的应用信息"])
                }
                let job = DownloadJob(app: StoreApp(
                    id: app.id,
                    name: app.name,
                    bundleID: app.bundleID,
                    version: app.version
                ), status: .completed)
                let url = try await store.installation.automaticInstallURL(job: job, file: file.url)
                try Task.checkCancellation()
                store.infoMessage = AppText.text("安装已发起")
                openURL(url)
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private var canSelectItems: Bool {
        if mode == .signed { return !signedFiles.isEmpty }
        if mode == .certificates {
            return credentialTab == .certificates ? !signing.certificates.isEmpty : !signing.profiles.isEmpty
        }
        return false
    }

    private var selectedCount: Int {
        if mode == .signed { return selectedSignedURLs.count }
        if mode == .certificates { return credentialTab == .certificates ? selectedCertificateIDs.count : selectedProfileIDs.count }
        return 0
    }

    private func clearSelection() {
        selectedSignedURLs.removeAll()
        selectedCertificateIDs.removeAll()
        selectedProfileIDs.removeAll()
    }

    private func selectAllVisibleItems() {
        if mode == .signed { selectedSignedURLs = Set(signedFiles.map(\.url)) }
        else if mode == .certificates && credentialTab == .certificates { selectedCertificateIDs = Set(signing.certificates.map(\.id)) }
        else if mode == .certificates { selectedProfileIDs = Set(signing.profiles.map(\.id)) }
    }

    private func toggleSignedSelection(_ url: URL) {
        if !selectedSignedURLs.insert(url).inserted { selectedSignedURLs.remove(url) }
    }

    private func deleteSelectedItems() {
        if mode == .signed {
            for url in selectedSignedURLs { try? FileManager.default.removeItem(at: url) }
            selectedSignedURLs.removeAll()
            refreshSigned()
        } else if mode == .certificates && credentialTab == .certificates {
            for item in signing.certificates where selectedCertificateIDs.contains(item.id) { signing.deleteCertificate(item) }
            selectedCertificateIDs.removeAll()
        } else if mode == .certificates {
            for item in signing.profiles where selectedProfileIDs.contains(item.id) { signing.deleteProfile(item) }
            selectedProfileIDs.removeAll()
        }
        selectionMode = false
        store.infoMessage = AppText.text("已删除所选项目")
    }

    // MARK: 导入处理

    private func handleImportResult(_ result: Result<(data: Data, fileName: String), Error>, kind: ImportKind) async {
        credentialImporting = true
        defer { credentialImporting = false }
        do {
            let imported = try result.get()
            switch kind {
            case .p12:
                pendingP12Data = imported.data
                p12OriginalFileName = imported.fileName
                p12Password = ""
            case .profile:
                do {
                    try await signing.importProfile(data: imported.data, originalFileName: imported.fileName)
                    store.infoMessage = AppText.text("添加成功")
                    issue = nil
                } catch {
                    if let signingError = error as? SigningStoreError,
                       case .profileAlreadyExists = signingError {
                        issue = nil
                        store.infoMessage = AppText.text("描述文件已存在")
                    } else {
                        issue = error.localizedDescription
                        store.errorMessage = error.localizedDescription
                    }
                }
            case .zip:
                await importCredentialArchive(data: imported.data)
            }
        } catch {
            issue = error.localizedDescription
            store.errorMessage = error.localizedDescription
        }
    }

    private func importP12() {
        guard let data = pendingP12Data, !p12Importing else { return }
        p12Importing = true
        let password = p12Password
        let fileName = p12OriginalFileName
        Task { @MainActor in
            defer { p12Importing = false }
            do {
                try await signing.importCertificate(data: data,
                                                     originalFileName: fileName,
                                                     password: password,
                                                     displayName: "")
                pendingP12Data = nil
                p12OriginalFileName = "证书.p12"
                p12Password = ""
                issue = nil
                store.infoMessage = AppText.text("添加成功")
            } catch {
                if let signingError = error as? SigningStoreError,
                   case .certificateAlreadyExists = signingError {
                    pendingP12Data = nil
                    p12OriginalFileName = "证书.p12"
                    p12Password = ""
                    issue = nil
                    store.infoMessage = AppText.text("证书已存在")
                } else {
                    issue = error.localizedDescription
                    store.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func importCredentialArchive(data: Data) async {
        do {
            let contents = try extractCredentialArchive(data: data)
            var addedProfiles = 0
            var duplicateProfiles = 0
            for item in contents.profiles {
                do {
                    try await signing.importProfile(data: item.data, originalFileName: item.fileName)
                    addedProfiles += 1
                } catch {
                    if let signingError = error as? SigningStoreError,
                       case .profileAlreadyExists = signingError {
                        duplicateProfiles += 1
                    } else {
                        throw error
                    }
                }
            }

            issue = nil
            if let certificate = contents.certificate {
                pendingP12Data = certificate.data
                p12OriginalFileName = certificate.fileName
                p12Password = ""
                store.infoMessage = AppText.text("描述文件新增 \(addedProfiles) 个，重复跳过 \(duplicateProfiles) 个；请输入证书密码")
            } else {
                store.infoMessage = AppText.text("ZIP 导入完成：新增描述文件 \(addedProfiles) 个，重复跳过 \(duplicateProfiles) 个")
            }
        } catch {
            let message = Self.credentialArchiveErrorMessage(error)
            issue = message
            store.errorMessage = message
        }
    }

    private static func credentialArchiveErrorMessage(_ error: Error) -> String {
        guard let archiveError = error as? Archive.ArchiveError else {
            return error.localizedDescription
        }
        switch archiveError {
        case .missingEndOfCentralDirectoryRecord:
            return "ZIP 文件缺少目录记录，可能下载不完整或不是标准 ZIP 文件"
        case .invalidCRC32:
            return "ZIP 内文件校验失败，可能下载不完整"
        case .invalidCompressionMethod:
            return "ZIP 使用了不支持的压缩方式"
        case .invalidEntryPath:
            return "ZIP 内包含无效文件路径"
        case .uncontainedSymlink:
            return "ZIP 内包含不安全的符号链接"
        default:
            return "无法读取 ZIP 文件：\(archiveError.localizedDescription)"
        }
    }

    /// ZIPFoundation will reject archives whose End of Central Directory record is absent.
    /// Rebuild only the small EOCD record when a complete central directory is still present.
    internal static func repairMissingCredentialArchiveDirectory(_ data: Data) -> Data {
        let centralDirectorySignature = Data([0x50, 0x4b, 0x01, 0x02])
        let endOfCentralDirectorySignature = Data([0x50, 0x4b, 0x05, 0x06])
        guard data.range(of: endOfCentralDirectorySignature) == nil,
              let firstCentralRange = data.range(of: centralDirectorySignature) else {
            return data
        }

        let centralOffset = firstCentralRange.lowerBound
        var cursor = centralOffset
        var entryCount = 0

        func uint16(at index: Int) -> UInt16 {
            guard index + 1 < data.count else { return 0 }
            return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
        }

        while entryCount < 1_000, cursor + 46 <= data.count {
            guard data[cursor] == 0x50,
                  data[cursor + 1] == 0x4b,
                  data[cursor + 2] == 0x01,
                  data[cursor + 3] == 0x02 else {
                break
            }
            let nameLength = Int(uint16(at: cursor + 28))
            let extraLength = Int(uint16(at: cursor + 30))
            let commentLength = Int(uint16(at: cursor + 32))
            let recordLength = 46 + nameLength + extraLength + commentLength
            guard recordLength >= 46, cursor + recordLength <= data.count else { break }
            cursor += recordLength
            entryCount += 1
        }

        guard entryCount > 0, cursor >= centralOffset,
              let centralOffset32 = UInt32(exactly: centralOffset),
              let centralSize32 = UInt32(exactly: cursor - centralOffset) else {
            return data
        }

        let centralSize = centralSize32
        let offset = centralOffset32
        var repaired = data
        repaired.append(contentsOf: [0x50, 0x4b, 0x05, 0x06])
        repaired.append(contentsOf: Self.zipUInt16(0))
        repaired.append(contentsOf: Self.zipUInt16(0))
        repaired.append(contentsOf: Self.zipUInt16(UInt16(entryCount)))
        repaired.append(contentsOf: Self.zipUInt16(UInt16(entryCount)))
        repaired.append(contentsOf: Self.zipUInt32(centralSize))
        repaired.append(contentsOf: Self.zipUInt32(offset))
        repaired.append(contentsOf: Self.zipUInt16(0))
        return repaired
    }

    private static func zipUInt16(_ value: UInt16) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
    }

    private static func zipUInt32(_ value: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value),
         UInt8(truncatingIfNeeded: value >> 8),
         UInt8(truncatingIfNeeded: value >> 16),
         UInt8(truncatingIfNeeded: value >> 24)]
    }

    private func extractCredentialArchive(data: Data) throws -> (profiles: [(data: Data, fileName: String)], certificate: (data: Data, fileName: String)?) {
        let archiveData = Self.repairMissingCredentialArchiveDirectory(data)
        let archive = try Archive(data: archiveData, accessMode: .read)

        let maximumEntries = 1_000
        let maximumExpandedBytes: UInt64 = 100 * 1024 * 1024
        let maximumCredentialBytes: UInt64 = 50 * 1024 * 1024
        var entryCount = 0
        var expandedBytes: UInt64 = 0
        var profiles: [(data: Data, fileName: String)] = []
        var certificates: [(data: Data, fileName: String)] = []

        for entry in archive {
            entryCount += 1
            guard entryCount <= maximumEntries else {
                throw NSError(domain: "SigningCenter", code: 10,
                              userInfo: [NSLocalizedDescriptionKey: "ZIP 文件条目过多，已停止导入"])
            }
            let (nextTotal, overflow) = expandedBytes.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, nextTotal <= maximumExpandedBytes else {
                throw NSError(domain: "SigningCenter", code: 11,
                              userInfo: [NSLocalizedDescriptionKey: "ZIP 解压数据过大，已停止导入"])
            }
            expandedBytes = nextTotal

            guard entry.type == .file,
                  !entry.path.hasPrefix("/"),
                  !entry.path.split(separator: "/").contains(where: { $0 == ".." || $0.hasPrefix(".") }) else { continue }

            let fileName = URL(fileURLWithPath: entry.path).lastPathComponent
            let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
            let isCertificate = ext == "p12" || ext == "pfx"
            let isProfile = ext == "mobileprovision"
            guard isCertificate || isProfile else { continue }
            guard entry.uncompressedSize <= maximumCredentialBytes else {
                throw NSError(domain: "SigningCenter", code: 12,
                              userInfo: [NSLocalizedDescriptionKey: "证书或描述文件超过 50 MB，已停止导入"])
            }

            var extracted = Data()
            let checksum = try archive.extract(entry, consumer: { chunk in
                guard extracted.count + chunk.count <= Int(maximumCredentialBytes) else {
                    throw NSError(domain: "SigningCenter", code: 13,
                                  userInfo: [NSLocalizedDescriptionKey: "证书文件解压后过大"])
                }
                extracted.append(chunk)
            })
            guard checksum == entry.checksum, !extracted.isEmpty else {
                throw NSError(domain: "SigningCenter", code: 14,
                              userInfo: [NSLocalizedDescriptionKey: "ZIP 内文件校验失败：\(fileName)"])
            }

            if isCertificate {
                certificates.append((data: extracted, fileName: fileName))
            } else {
                profiles.append((data: extracted, fileName: fileName))
            }
        }

        guard certificates.count <= 1 else {
            throw NSError(domain: "SigningCenter", code: 15,
                          userInfo: [NSLocalizedDescriptionKey: "ZIP 内包含多个证书，请每个 ZIP 放置一个证书后再导入"])
        }
        guard !profiles.isEmpty || !certificates.isEmpty else {
            throw NSError(domain: "SigningCenter", code: 16,
                          userInfo: [NSLocalizedDescriptionKey: "ZIP 内没有找到 .p12、.pfx 或 .mobileprovision 文件"])
        }
        return (profiles: profiles, certificate: certificates.first)
    }

    private var passwordSheet: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("证书密码（可留空）", text: $p12Password)
                } footer: {
                    Text("证书仅保存在这台设备上。")
                }
                if let issue {
                    Section { Text(issue).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("导入证书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        pendingP12Data = nil
                        p12OriginalFileName = "证书.p12"
                        p12Password = ""
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        importP12()
                    } label: {
                        if p12Importing {
                            ProgressView()
                        } else {
                            Text("导入")
                        }
                    }
                    .disabled(p12Importing)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func export(_ url: URL, kind: PackageFilePresentation.Kind) {
        do {
            presentation = try PackageFileActions.prepare(url, name: url.lastPathComponent, kind: kind)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func refreshSigned() {
        let directory = signing.signedOutputDirectory
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        )) ?? []
        let ipaURLs = entries.filter { $0.pathExtension.lowercased() == "ipa" }
        let built: [SignedFile] = ipaURLs.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? .distantPast
            return SignedFile(url: url, size: size, modified: modified)
        }
        signedFiles = built.sorted { $0.modified > $1.modified }

        // Keep the same friendly app names and extracted icons previously shown
        // in Downloads, while the signed IPA library now lives in this section.
        let urls = Set(built.map(\.url))
        let cached = signedApps.filter { urls.contains($0.key) }
        let cachedIcons = signedIcons.filter { urls.contains($0.key) }
        signedApps = cached
        signedIcons = cachedIcons
        for url in urls where cached[url] == nil {
            Task.detached(priority: .utility) {
                let app = try? PackageService.inspect(url, preferInfoPlistName: true)
                let iconFolder = LocalResources.support.appendingPathComponent("SignedIcons", isDirectory: true)
                let byteCount = Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
                let key = "\(PackageService.safeName(url.deletingPathExtension().lastPathComponent))-\(byteCount).png"
                let iconTarget = iconFolder.appendingPathComponent(key)
                var iconURL: URL? = FileManager.default.fileExists(atPath: iconTarget.path) ? iconTarget : nil
                if iconURL == nil, let png = try? PackageIconService.png(from: url) {
                    try? FileManager.default.createDirectory(at: iconFolder, withIntermediateDirectories: true)
                    if (try? png.write(to: iconTarget, options: .atomic)) != nil {
                        iconURL = iconTarget
                    }
                }
                await MainActor.run {
                    if let app { signedApps[url] = app }
                    if let iconURL { signedIcons[url] = iconURL }
                }
            }
        }
    }
}

/// 已签名产物的轻量模型。
struct SignedFile: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let size: Int64
    let modified: Date

    var detail: String {
        [size > 0 ? size.byteLabel : "",
         modified.formatted(date: .abbreviated, time: .omitted)]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

// MARK: - 签名操作页

/// 从原始 IPA 进入：自动选中该 IPA；选证书/描述文件；勾选插件注入；可选改
/// bundleID/显示名；点「开始签名」走 SigningEngine.sign，进度条回传；完成后
/// 提供分享 / 保存 / 原生安装。
struct SigningSignView: View {
    @EnvironmentObject private var store: ToolStore
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var manager: DownloadManager
    @ObservedObject private var signing = SigningStore.shared
    @StateObject private var installation = InstallationService()

    let job: DownloadJob
    let sourceIPAURL: URL?

    @State private var preparedIPAURL: URL?
    private var signingInputURL: URL? { preparedIPAURL ?? sourceIPAURL ?? manager.fileURL(job) }

    /// 每次输入 IPA 变化时重新扫描，避免把上一份 IPA 的移除选择带到新包。
    private func scanEmbeddedPlugins() {
        guard let ipaURL = signingInputURL else {
            embeddedPlugins = []
            embeddedPluginPathsToRemove = []
            embeddedPluginScanMessage = "暂无可扫描的 IPA"
            return
        }
        let token = UUID()
        embeddedPluginScanToken = token
        embeddedPlugins = []
        embeddedPluginPathsToRemove = []
        embeddedPluginScanMessage = "正在扫描原包插件…"
        Task.detached(priority: .utility) {
            do {
                let found = try SigningEngine.inspectEmbeddedPlugins(in: ipaURL)
                await MainActor.run {
                    guard embeddedPluginScanToken == token, signingInputURL == ipaURL else { return }
                    embeddedPlugins = found
                    embeddedPluginScanMessage = found.isEmpty ? "未发现可处理的包内插件" : "扫描完成"
                }
            } catch {
                await MainActor.run {
                    guard embeddedPluginScanToken == token else { return }
                    embeddedPlugins = []
                    embeddedPluginPathsToRemove = []
                    embeddedPluginScanMessage = "扫描失败：\(error.localizedDescription)"
                }
            }
        }
    }

    @State private var selectedPluginIDs = Set<UUID>()
    @State private var showingPluginPicker = false
    @State private var pluginLoadOrder: [UUID] = []
    @State private var batchSigningEnabled = false
    @State private var selectedBatchJobIDs = Set<UUID>()
    @AppStorage("signing_auto_install_after_sign") private var autoInstallAfterSign = false
    @AppStorage("signing_auto_share_after_sign") private var autoShareAfterSign = false
    @AppStorage("signing_managed_plugin_ids") private var managedPluginIDsJSON = "[]"
    private enum ProcessingMode: String, CaseIterable { case sign = "修改并签名"; case modify = "仅修改不签名" }
    @State private var processingMode: ProcessingMode = .sign
    @State private var showingAdvancedSettings = false
    @State private var customVersion = ""
    /// 证书与描述文件分组默认收起。
    @State private var certProfileExpanded = false
    /// 插件注入分组默认收起。
    @State private var pluginExpanded = false
    /// 当前 IPA 扫描出的原包插件，以及用户明确标记移除的相对路径。
    @State private var embeddedPlugins: [SigningEngine.EmbeddedPlugin] = []
    @State private var embeddedPluginPathsToRemove = Set<String>()
    @State private var embeddedPluginScanMessage = "正在扫描原包插件…"
    @State private var embeddedPluginScanToken = UUID()
    @State private var customBundleID = ""
    @State private var customDisplayName = ""
    /// 自定义图标选中的 PNG 文件 URL（临时拷贝）；nil = 不改图标。
    @State private var customAppIconURL: URL?
    @State private var customEntitlementsXML = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var busy = false
    @State private var progress: Double = 0
    @State private var phase = ""
    @State private var detail = ""
    @AppStorage("signing_operation_log_v1") private var signingLogStorage = "[]"
    @State private var signingLog: [String] = []
    @State private var errorText: String?
    @State private var resultURL: URL?
    @State private var batchOutputCount = 0
    @State private var installProgress = ""
    @State private var installing = false
    @State private var presentation: PackageFilePresentation?
    /// 已下载并可读取的 IPA，供批量签名选择。
    private var batchIPAJobs: [DownloadJob] {
        var candidates = manager.jobs.filter { candidate in
            guard candidate.rawFormat == nil, candidate.status == .completed,
                  let url = manager.fileURL(candidate) else { return false }
            let kind = PackageKind(rawValue: candidate.packageKind ?? "")
            return kind == .app || (kind == nil && url.pathExtension.lowercased() == "ipa")
        }
        if !candidates.contains(where: { $0.id == job.id }),
           let url = manager.fileURL(job), url.pathExtension.lowercased() == "ipa" {
            candidates.insert(job, at: 0)
        }
        return candidates
    }

    private var batchIPAURLs: [UUID: URL] {
        var result: [UUID: URL] = [:]
        for candidate in batchIPAJobs {
            if let url = manager.fileURL(candidate) { result[candidate.id] = url }
        }
        return result
    }

    /// 插件分类名称与插件库页共用同一份本机持久化数据。
    private var pluginPickerFolderNames: [String] {
        UserDefaults.standard.stringArray(forKey: "pluginLibrary.folderNames.v1") ?? []
    }

    private var pluginPickerSheet: some View {
        NavigationStack {
            List {
                Section("插件分类") {
                    NavigationLink {
                        pluginPickerFolderView(nil)
                    } label: {
                        HStack {
                            Label("默认插件库", systemImage: "folder")
                            Spacer()
                            Text("\(injectablePlugins.filter { $0.pluginFolder == nil }.count)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    ForEach(pluginPickerFolderNames, id: \.self) { folder in
                        NavigationLink {
                            pluginPickerFolderView(folder)
                        } label: {
                            HStack {
                                Label(folder, systemImage: "folder")
                                Spacer()
                                Text("\(injectablePlugins.filter { $0.pluginFolder == folder }.count)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                if injectablePlugins.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("本地插件库为空")
                            .font(.headline)
                        Text("请先到签名中心的插件分类添加插件。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("选择插件分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingPluginPicker = false }
                }
            }
        }
    }

    /// 进入具体分类后，只显示该文件夹中的插件；nil 对应默认插件库。
    private func pluginPickerFolderView(_ folder: String?) -> some View {
        let folderPlugins = injectablePlugins.filter { $0.pluginFolder == folder }
        return List {
            if folderPlugins.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                    Text("这个文件夹还没有插件")
                        .font(.headline)
                    Text("到插件分类页把插件添加到这个文件夹后，就会显示在这里。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .listRowBackground(Color.clear)
            } else {
                Section("\(folder ?? "默认插件库")（\(folderPlugins.count)）") {
                    ForEach(folderPlugins) { plugin in
                        pluginRow(plugin)
                    }
                }
            }
        }
        .navigationTitle(folder ?? "默认插件库")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var managedPluginIDs: Set<UUID> {
        guard let data = managedPluginIDsJSON.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(values.compactMap { UUID(uuidString: $0) })
    }

    /// 与插件库主页使用相同规则：按已完成的本地文件及实际扩展名识别插件。
    /// 不再依赖 signing_managed_plugin_ids 登记名单，避免主页已显示的插件在签名选择器中遗漏（2.6.12 测试修复）。
    private var injectablePlugins: [DownloadJob] {
        manager.jobs.filter { candidate in
            guard candidate.rawFormat == nil, candidate.status == .completed,
                  let url = manager.fileURL(candidate) else { return false }
            return ["dylib", "framework", "so", "bundle"].contains(url.pathExtension.lowercased())
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                packageHeader
                processingModeSection
                if processingMode == .sign {
                    certProfileSection
                }
                // 插件注入独立于签名开关；仅修改模式也可以选择并注入插件。
                pluginSection
                advancedSettingsEntry
                actionSection
                if resultURL != nil {
                    resultSection
                }
            }
            .toolPage()
            .navigationTitle("签名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(busy)
                }
            }
            .sheet(isPresented: $showingPluginPicker) {
                pluginPickerSheet
            }
            .packageFilePresenter($presentation)
            .sheetNotice()
            .task(id: signingInputURL?.absoluteString) {
                scanEmbeddedPlugins()
            }
            .onAppear {
                if signingLog.isEmpty,
                   let data = signingLogStorage.data(using: .utf8),
                   let saved = try? JSONDecoder().decode([String].self, from: data) {
                    signingLog = saved
                }
                if signingLog.isEmpty {
                    signingLog = UserDefaults.standard.stringArray(forKey: "signing_recent_log") ?? []
                }
            }
            .onChange(of: signingLog) { value in
                let bounded = Array(value.suffix(200))
                if let data = try? JSONEncoder().encode(bounded),
                   let encoded = String(data: data, encoding: .utf8) {
                    signingLogStorage = encoded
                }
                UserDefaults.standard.set(Array(value.suffix(100)), forKey: "signing_recent_log")
            }
            .onChange(of: processingMode) { newMode in
                if newMode == .modify { batchSigningEnabled = false }
            }
            .onChange(of: photoItem) { newItem in
                Task { await loadPhotoIcon(newItem) }
            }
            .onChange(of: signing.selectedProfileID) { _ in
                if let data = signing.selectedProfile?.entitlementsData,
                   let xml = String(data: data, encoding: .utf8) {
                    customEntitlementsXML = xml
                } else {
                    customEntitlementsXML = ""
                }
            }
            .sheet(isPresented: $showingAdvancedSettings) {
                SigningAdvancedSettingsView(
                    bundleID: $customBundleID,
                    displayName: $customDisplayName,
                    version: $customVersion,
                    iconURL: $customAppIconURL,
                    photoItem: $photoItem,
                    entitlementsXML: $customEntitlementsXML,
                    selectedPluginIDs: $selectedPluginIDs,
                    pluginLoadOrder: $pluginLoadOrder,
                    plugins: injectablePlugins,
                    selectedProfile: signing.selectedProfile,
                    selectedCertificate: signing.selectedCertificate,
                    sourceIPAURL: signingInputURL,
                    onReplaceSourceIPA: { preparedIPAURL = $0 },
                    signingEnabled: processingMode == .sign,                    targetBundleID: customBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? job.app.bundleID : customBundleID.trimmingCharacters(in: .whitespacesAndNewlines),                    certificateFileExists: signing.selectedCertificate.map { FileManager.default.fileExists(atPath: signing.certificateURL(for: $0).path) } ?? false,                    profileFileExists: signing.selectedProfile.map { FileManager.default.fileExists(atPath: signing.profileURL(for: $0).path) } ?? false,                    passwordAvailable: signing.selectedCertificate.flatMap { signing.password(for: $0) } != nil,
                    entitlementsValid: entitlementsAreValid(for: signing.selectedProfile),
                    selectedPluginFilesValid: injectablePlugins.filter { selectedPluginIDs.contains($0.id) }.allSatisfy { plugin in
                        guard let url = manager.fileURL(plugin) else { return false }
                        return FileManager.default.fileExists(atPath: url.path)
                    },
                    batchSigningEnabled: $batchSigningEnabled,
                    selectedBatchJobIDs: $selectedBatchJobIDs,
                    availableIPAs: batchIPAJobs,
                    batchIPAURLs: batchIPAURLs,
                    selectedCertificateID: signing.selectedCertificateID,
                    selectedProfileID: signing.selectedProfileID,
                    onSelectPresetCredentials: { certificateID, profileID in
                        let validCertificateID = certificateID.flatMap { id in signing.certificates.contains(where: { $0.id == id }) ? id : nil }
                        let validProfileID = profileID.flatMap { id in signing.profiles.contains(where: { $0.id == id }) ? id : nil }
                        signing.selectProfile(validProfileID)
                        signing.selectCertificate(validCertificateID)
                    },
                    signingLog: $signingLog,
                    autoInstallAfterSign: $autoInstallAfterSign,
                    autoShareAfterSign: $autoShareAfterSign,
                    onAutoMatch: {
                        let targetID = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let matched = signing.selectBestProfile(
                            for: targetID.isEmpty ? job.app.bundleID : targetID,
                            certificate: signing.selectedCertificate
                        ), let data = matched.entitlementsData,
                           let xml = String(data: data, encoding: .utf8) {
                            customEntitlementsXML = xml
                        }
                    }
                )
                .onAppear {
                    if customEntitlementsXML.isEmpty,
                       let data = signing.selectedProfile?.entitlementsData,
                       let xml = String(data: data, encoding: .utf8) {
                        customEntitlementsXML = xml
                    }
                }
            }
        }
    }

    // MARK: 包信息

    private var packageHeader: some View {
        Section {
            HStack(spacing: 12) {
                AppIcon(url: manager.packageIconURL(job) ?? job.app.iconURL, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: PackageStage.displayName(job.app.name))
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                    let meta = [
                        job.conciseVersionLabel,
                        job.app.size > 0 ? job.app.size.byteLabel : "",
                        job.app.bundleID
                    ].filter { !$0.isEmpty }.joined(separator: " │ ")
                    Text(verbatim: meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var processingModeSection: some View {
        Section {
            Picker("处理方式", selection: $processingMode) {
                ForEach(ProcessingMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.segmented)
            Text(processingMode == .sign
                 ? "修改应用后，使用证书和描述文件完成正常签名。"
                 : "只修改 IPA 文件内容并导出，不调用签名引擎，也不会自动安装。未签名包通常不能直接安装。")
                .font(.footnote).foregroundStyle(.secondary)
        } header: { Text("处理模式") }
    }

    private var advancedSettingsEntry: some View {
        Section {
            Button { showingAdvancedSettings = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "slider.horizontal.3").font(.title3).foregroundStyle(UX.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("高级设置").font(.body.weight(.medium)).foregroundStyle(.primary)
                        Text("应用信息、图标、权限、插件和输出选项")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: 证书与描述文件（合并折叠，默认收起）

    private var certProfileSection: some View {
        Section {
            DisclosureGroup(isExpanded: $certProfileExpanded) {
                // 证书
                if signing.certificates.isEmpty {
                    Text("尚未导入证书，请先在「签名证书」中导入 p12。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(signing.certificates) { certificate in
                        selectableRow(
                            selected: signing.selectedCertificateID == certificate.id,
                            title: certificate.displayName,
                            subtitle: certificate.teamID.isEmpty ? nil : "Team \(certificate.teamID)"
                        ) {
                            signing.selectCertificate(certificate.id)
                            UX.feedback()
                        }
                    }
                }
                Divider()
                // 描述文件
                if signing.profiles.isEmpty {
                    Text("尚未导入描述文件，请先在「签名证书」中导入 mobileprovision。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(signing.profiles) { profile in
                        selectableRow(
                            selected: signing.selectedProfileID == profile.id,
                            title: profile.displayName,
                            subtitle: profile.teamID.isEmpty ? nil : "Team \(profile.teamID)"
                        ) {
                            signing.selectProfile(profile.id)
                            UX.feedback()
                        }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.key.fill")
                            .foregroundStyle(UX.tint)
                        Text("证书与描述文件")
                            .font(.headline)
                        Spacer()
                    }
                    Text("签名必需：先选 p12 证书，再选 Team ID 匹配的描述文件，两者缺一不可。")
                        .font(.footnote)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    // MARK: 插件注入

    private var pluginSection: some View {
        Section {
            Text("两种处理模式共用此插件列表；未标记移除的原包插件会保留。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if selectedPluginIDs.isEmpty {
                Text("尚未选择注入插件。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(injectablePlugins.filter { selectedPluginIDs.contains($0.id) }) { plugin in
                    pluginRow(plugin)
                }
            }

            DisclosureGroup(isExpanded: $pluginExpanded) {
                if embeddedPlugins.isEmpty {
                    Text(embeddedPluginScanMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(embeddedPlugins) { plugin in
                        let marked = embeddedPluginPathsToRemove.contains(plugin.relativePath)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(plugin.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                    .strikethrough(marked)
                                    .foregroundStyle(marked ? .secondary : .primary)
                                Text(plugin.kind + " │ " + plugin.relativePath)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 8)
                            Button(marked ? "保留" : "移除") {
                                if marked {
                                    embeddedPluginPathsToRemove.remove(plugin.relativePath)
                                } else {
                                    embeddedPluginPathsToRemove.insert(plugin.relativePath)
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)
                            .tint(marked ? .accentColor : .red)
                        }
                        .padding(.vertical, 3)
                    }
                }
            } label: {
                HStack {
                    Text("包内插件（可选移除，\(embeddedPlugins.count)）")
                    Spacer()
                    if !embeddedPluginPathsToRemove.isEmpty {
                        Text("已标记 \(embeddedPluginPathsToRemove.count) 项")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        } header: {
            HStack {
                Text("插件注入")
                Spacer()
                Button {
                    showingPluginPicker = true
                } label: {
                    Label("添加插件", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func pluginRow(_ plugin: DownloadJob) -> some View {
        let kind = PackageKind(rawValue: plugin.packageKind ?? "") ?? .app
        let fileExtension = manager.fileURL(plugin)?.pathExtension.lowercased() ?? ""
        let selectable = kind == .dylib || kind == .bundle || ["framework", "so"].contains(fileExtension)
        let selected = selectedPluginIDs.contains(plugin.id)
        return Button {
            guard selectable else { return }
            if selected {
                selectedPluginIDs.remove(plugin.id)
                pluginLoadOrder.removeAll { $0 == plugin.id }
            } else {
                selectedPluginIDs.insert(plugin.id)
                if !pluginLoadOrder.contains(plugin.id) { pluginLoadOrder.append(plugin.id) }
            }
            UX.feedback()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selectable ? UX.tint : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: PackageStage.displayName(plugin.app.name))
                        .font(.body.weight(.medium))
                        .foregroundStyle(selectable ? .primary : .secondary)
                    let meta = [
                        kind.label,
                        plugin.app.size > 0 ? plugin.app.size.byteLabel : ""
                    ].filter { !$0.isEmpty }.joined(separator: " │ ")
                    Text(verbatim: meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .disabled(!selectable)
    }

    // MARK: 自定义

    private var customSection: some View {
        Section {
            TextField("自定义 bundleID（留空不改）", text: $customBundleID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("自定义显示名（留空不改）", text: $customDisplayName)
            PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                HStack(spacing: 12) {
                    if let icon = customAppIconURL {
                        Image(uiImage: UIImage(contentsOfFile: icon.path) ?? UIImage())
                            .resizable()
                            .scaledToFit()
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        Image(systemName: "photo.badge.plus")
                            .font(.title2)
                            .foregroundStyle(.tint)
                            .frame(width: 40, height: 40)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(customAppIconURL == nil ? "自定义 App 图标（可选）" : "已选图标，点按更换")
                            .font(.body)
                        Text("从相册选一张图，签名时替换应用图标")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if customAppIconURL != nil {
                        Button(role: .destructive) { customAppIconURL = nil } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } header: {
            Text("自定义（可选）")
        } footer: {
            Text("留空则保留原应用的 bundleID、显示名与图标。")
        }
    }

    // MARK: 开始签名

    private var actionSection: some View {
        Section {
            if busy {
                VStack(alignment: .leading, spacing: 10) {
                    ProgressView(value: progress, total: 1)
                        .progressViewStyle(.linear)
                    HStack {
                        Text(verbatim: phase)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(verbatim: "\(Int(progress * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if !signingLog.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("实时执行日志", systemImage: "text.alignleft")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(signingLog.count) 条")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(signingLog.suffix(100).enumerated()), id: \.offset) { index, entry in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: entry.contains("失败") ? "xmark.circle.fill" : (busy && index == signingLog.suffix(100).count - 1 ? "circle.fill" : "checkmark.circle.fill"))
                                        .font(.caption)
                                        .foregroundStyle(entry.contains("失败") ? .red : (busy && index == signingLog.suffix(100).count - 1 ? UX.tint : .green))
                                        .padding(.top, 2)
                                    Text(verbatim: entry)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 190)
                    .padding(10)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(.vertical, 4)
            }
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Button {
                startSigning()
            } label: {
                Text(busy ? (processingMode == .sign ? "正在签名…" : "正在修改…") : (processingMode == .sign ? "开始签名" : "开始修改并导出"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(busy || !canStart)
        }
    }

    /// 解析本次签名实际使用的 Bundle ID。
    /// 若原 IPA ID 不在已匹配证书的描述文件授权范围内，则使用所选描述文件
    /// 明确授权的 ID；通配描述文件优先保留原 ID，前缀通配则沿用原 ID 的末级名称。
    private func resolvedSigningBundleID(for sourceBundleID: String, profiles: [SigningProfile]) -> String? {
        let requestedID = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestedID.isEmpty {
            return profiles.contains(where: { $0.covers(bundleID: requestedID) }) ? requestedID : nil
        }
        if profiles.contains(where: { $0.covers(bundleID: sourceBundleID) }) {
            return sourceBundleID
        }

        let preferred = profiles.first(where: { $0.id == signing.selectedProfileID }) ?? profiles.first
        guard let preferred else { return nil }
        let pattern = preferred.bundleIDPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern == "*" { return sourceBundleID }
        if pattern.hasSuffix("*") {
            let prefix = String(pattern.dropLast())
            guard let lastComponent = sourceBundleID.split(separator: ".").last,
                  !lastComponent.isEmpty else { return nil }
            let candidate = prefix + lastComponent
            return preferred.covers(bundleID: candidate) ? candidate : nil
        }
        return preferred.covers(bundleID: pattern) ? pattern : nil
    }

    private var canStart: Bool {
        guard let ipaURL = signingInputURL,
              FileManager.default.fileExists(atPath: ipaURL.path) else { return false }
        if processingMode == .modify { return true }
        if batchSigningEnabled {
            guard !selectedBatchJobIDs.isEmpty,
                  selectedBatchJobIDs.allSatisfy({ id in batchIPAJobs.contains(where: { $0.id == id }) }) else { return false }
        }
        guard let certificate = signing.selectedCertificate,
              signing.password(for: certificate) != nil,
              FileManager.default.fileExists(atPath: signing.certificateURL(for: certificate).path) else { return false }
        let sourceBundleID = (try? PackageService.inspect(ipaURL))?.bundleID ?? job.app.bundleID
        let compatible = signing.compatibleProfiles(with: certificate)
        return resolvedSigningBundleID(for: sourceBundleID, profiles: compatible) != nil
    }

    // MARK: 结果

    private var resultSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text(processingMode == .sign ? "签名完成" : "修改完成（未签名）")
                        .font(.headline)
                }
                if batchOutputCount > 1 {
                    Text("本次批量签名已完成 \(batchOutputCount) 个 IPA，全部产物已保存到「已签名」分类。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let resultURL {
                    Text(verbatim: resultURL.lastPathComponent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button("分享", systemImage: "square.and.arrow.up") {
                            share(resultURL, kind: .share)
                        }
                        if processingMode == .sign {
                            Button("安装", systemImage: "arrow.down.circle") {
                                install(resultURL)
                            }
                            .disabled(installing)
                        } else {
                            Button("保存导出", systemImage: "folder") {
                                share(resultURL, kind: .save)
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    if !installProgress.isEmpty {
                        Text(verbatim: installProgress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: 签名执行

    /// 从相册 PhotosPickerItem 加载图片，转成 PNG 落盘，供签名时替换图标。
    private func loadPhotoIcon(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let uiImage = UIImage(data: data) else { return }
            let png: Data
            if let cg = uiImage.cgImage {
                let rendered = UIImage(cgImage: cg, scale: uiImage.scale, orientation: .up)
                png = rendered.pngData() ?? data
            } else {
                png = uiImage.pngData() ?? data
            }
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("ipazs-icons", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("icon-\(UUID().uuidString).png")
            try? fm.removeItem(at: dest)
            try png.write(to: dest)
            customAppIconURL = dest
        } catch {
            await MainActor.run { store.errorMessage = error.localizedDescription }
        }
    }

    private func startSigning() {
        if processingMode == .modify {
            startModificationOnly()
            return
        }
        guard let ipaURL = signingInputURL,
              let certificate = signing.selectedCertificate else {
            errorText = AppText.text("缺少证书，请先在「签名证书」中导入 p12。")
            return
        }
        let now = Date()
        if let startDate = certificate.notBefore, startDate > now {
            errorText = "所选证书尚未生效，请检查证书有效期。"
            return
        }
        if let expiry = certificate.expiresAt, expiry <= now {
            errorText = "所选证书已过期，请更换证书。"
            return
        }
        let compatibleProfiles = signing.compatibleProfiles(with: certificate)
        guard !compatibleProfiles.isEmpty else {
            errorText = "证书本身有效，但本机没有找到由该证书授权、且仍在有效期内的描述文件。请导入这张证书对应的描述文件；如果是企业通配证书，请导入企业通配描述文件。"
            return
        }
        guard let password = signing.password(for: certificate) else {
            errorText = "无法从钥匙串读取证书密码，请重新导入证书。"
            return
        }

        // 收集勾选的 dylib 插件注入。
        var injections: [SigningInjection] = []
        let orderedPluginIDs = pluginLoadOrder + injectablePlugins.map(\.id).filter {
            selectedPluginIDs.contains($0) && !pluginLoadOrder.contains($0)
        }
        for pluginID in orderedPluginIDs where selectedPluginIDs.contains(pluginID) {
            guard let plugin = injectablePlugins.first(where: { $0.id == pluginID }) else { continue }
            if let url = manager.fileURL(plugin) {
                injections.append(SigningInjection(
                    fileURL: url,
                    isFramework: url.pathExtension.lowercased() == "framework",
                    weak: false,
                    isResourceBundle: url.pathExtension.lowercased() == "bundle"
                ))
            }
        }

        let customBundleID = self.customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = customDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)

        var targets: [(url: URL, name: String, bundleID: String)] = []
        if batchSigningEnabled {
            let selected = batchIPAJobs.filter { selectedBatchJobIDs.contains($0.id) }
            guard !selected.isEmpty, selected.count == selectedBatchJobIDs.count else {
                errorText = "批量任务列表已变化，请重新选择 IPA。"
                return
            }
            for candidate in selected {
                guard let candidateURL = manager.fileURL(candidate),
                      let appInfo = try? PackageService.inspect(candidateURL) else {
                    errorText = "无法读取批量任务中的 IPA：\(candidate.app.name)"
                    return
                }
                targets.append((candidateURL, appInfo.name, appInfo.bundleID))
            }
        } else {
            let sourceBundleID = (try? PackageService.inspect(ipaURL))?.bundleID ?? job.app.bundleID
            targets.append((ipaURL, job.app.name, sourceBundleID))
        }

        do {
            let requests = try targets.map { target -> SigningRequest in
                let effectiveBundleID: String
                if batchSigningEnabled {
                    effectiveBundleID = target.bundleID
                } else {
                    guard let resolved = resolvedSigningBundleID(for: target.bundleID, profiles: compatibleProfiles) else {
                        throw NSError(domain: "SigningCenter", code: 32,
                                      userInfo: [NSLocalizedDescriptionKey: "所选证书没有可用于当前 IPA 的描述文件。请检查描述文件授权的 App ID，或在高级设置中填写受授权的 Bundle ID。"])
                    }
                    effectiveBundleID = resolved
                }
                let matchingMainProfiles = compatibleProfiles.filter { $0.covers(bundleID: effectiveBundleID) }.sorted {
                    let leftExact = $0.bundleIDPattern == effectiveBundleID
                    let rightExact = $1.bundleIDPattern == effectiveBundleID
                    if leftExact != rightExact { return leftExact }
                    let leftUniversal = $0.isEnterprise && $0.bundleIDPattern == "*"
                    let rightUniversal = $1.isEnterprise && $1.bundleIDPattern == "*"
                    if leftUniversal != rightUniversal { return leftUniversal }
                    return ($0.expiresAt ?? .distantFuture) > ($1.expiresAt ?? .distantFuture)
                }
                guard let mainProfile = matchingMainProfiles.first else {
                    throw NSError(domain: "SigningCenter", code: 31,
                                  userInfo: [NSLocalizedDescriptionKey:
                                    "证书有效，但没有找到覆盖 APP「\(effectiveBundleID)」的描述文件。若使用企业证书，请确认已导入企业通配描述文件。"])
                }

                // 自动填充的旧描述文件权限不应错误地套到新匹配的 profile；
                // 只有用户实际编辑过权限时，才按当前主 App profile 做授权范围校验。
                let editedEntitlements = customEntitlementsXML.trimmingCharacters(in: .whitespacesAndNewlines)
                let selectedProfileXML = signing.selectedProfile?.entitlementsData
                    .flatMap { String(data: $0, encoding: .utf8) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let customEntitlementsData: Data?
                if editedEntitlements.isEmpty || editedEntitlements == selectedProfileXML {
                    customEntitlementsData = nil
                } else {
                    customEntitlementsData = try validatedEntitlementsData(for: mainProfile)
                }

                let profileReferences = compatibleProfiles.map {
                    SigningProfileReference(
                        bundleIDPattern: $0.bundleIDPattern,
                        url: signing.profileURL(for: $0)
                    )
                }
                return SigningRequest(
                    ipaURL: target.url,
                    certificateURL: signing.certificateURL(for: certificate),
                    profileURL: signing.profileURL(for: mainProfile),
                    profileURLsByBundleIDPattern: profileReferences,
                    primaryProfileBundleIDPattern: mainProfile.bundleIDPattern,
                    password: password,
                    sourceName: target.name,
                    bundleIdentifier: batchSigningEnabled ? "" : (effectiveBundleID == target.bundleID ? customBundleID : effectiveBundleID),
                    displayName: batchSigningEnabled ? "" : displayName,
                    version: batchSigningEnabled ? "" : customVersion.trimmingCharacters(in: .whitespacesAndNewlines),
                    appIconURL: batchSigningEnabled ? nil : customAppIconURL,
                    embedProvision: true,
                    injections: injections,
                    // 批量任务不能套用当前 IPA 的相对路径，避免误删其他包内容。
                    embeddedPluginsToRemove: batchSigningEnabled ? [] : embeddedPluginPathsToRemove,
                    entitlementsData: customEntitlementsData,
                    outputDirectory: signing.signedOutputDirectory
                )
            }

            busy = true
            progress = 0
            phase = batchSigningEnabled ? "准备批量签名" : "准备"
            detail = ""
            signingLog = [batchSigningEnabled ? "开始批量签名：\(requests.count) 个 IPA" : "开始签名：\(job.app.name)"]
            errorText = nil
            resultURL = nil
            batchOutputCount = 0

            Task.detached(priority: .userInitiated) {
                do {
                    let outputs: [URL]
                    let progressHandler: @Sendable (SigningProgress) -> Void = { update in
                        Task { @MainActor in
                            progress = update.progress
                            phase = update.phase
                            detail = update.detail
                            signingLog.append([update.phase, update.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                            if signingLog.count > 100 { signingLog.removeFirst(signingLog.count - 100) }
                        }
                    }
                    if batchSigningEnabled {
                        outputs = try SigningEngine.signBatch(requests: requests, onUpdate: progressHandler)
                    } else if let request = requests.first {
                        outputs = [try SigningEngine.sign(request: request, onUpdate: progressHandler)]
                    } else {
                        throw SigningEngineError.missingInput("签名任务")
                    }
                    await MainActor.run {
                        busy = false
                        resultURL = outputs.last
                        batchOutputCount = batchSigningEnabled ? outputs.count : 0
                        progress = 1
                        for output in outputs {
                            signingLog.append("签名完成：\(output.lastPathComponent)")
                        }
                        if !batchSigningEnabled, let output = outputs.last {
                            if autoInstallAfterSign {
                                install(output)
                            } else if autoShareAfterSign {
                                share(output, kind: .share)
                            }
                        }
                    }
                } catch {
                    await MainActor.run {
                        busy = false
                        errorText = error.localizedDescription
                        signingLog.append("签名失败：\(error.localizedDescription)")
                        store.errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func entitlementsAreValid(for profile: SigningProfile?) -> Bool {
        guard let profile else { return false }
        do {
            _ = try validatedEntitlementsData(for: profile)
            return true
        } catch {
            return false
        }
    }

    private func validatedEntitlementsData(for profile: SigningProfile) throws -> Data? {
        let trimmed = customEntitlementsXML.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let originalData = profile.entitlementsData,
              let original = (try? PropertyListSerialization.propertyList(from: originalData, format: nil)) as? [String: Any],
              let editedData = trimmed.data(using: .utf8),
              let edited = (try? PropertyListSerialization.propertyList(from: editedData, format: nil)) as? [String: Any] else {
            throw NSError(domain: "SigningEntitlements", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Entitlements 格式无效，或描述文件没有可用的权限数据。"])
        }

        func isAuthorizedSubset(_ value: Any, of allowedValue: Any) -> Bool {
            if let values = value as? [Any], let allowedValues = allowedValue as? [Any] {
                return values.allSatisfy { item in
                    allowedValues.contains { allowedItem in
                        (item as? NSObject)?.isEqual(allowedItem) ?? false
                    }
                }
            }
            if let values = value as? [String: Any], let allowedValues = allowedValue as? [String: Any] {
                return values.allSatisfy { key, item in
                    guard let allowedItem = allowedValues[key] else { return false }
                    return isAuthorizedSubset(item, of: allowedItem)
                }
            }
            return (value as? NSObject)?.isEqual(allowedValue) ?? false
        }

        for (key, value) in edited {
            guard let allowedValue = original[key], isAuthorizedSubset(value, of: allowedValue) else {
                throw NSError(domain: "SigningEntitlements", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "权限项「\(key)」超出描述文件授权范围，已阻止签名。"])
            }
        }
        return try PropertyListSerialization.data(fromPropertyList: edited, format: .xml, options: 0)
    }

    private func startModificationOnly() {
        guard let ipaURL = signingInputURL else {
            errorText = "找不到原始 IPA 文件。"
            return
        }
        let bundleID = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = customDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = customVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        // 仅修改模式也收集当前勾选的插件；该路径只注入并重新打包，不执行签名。
        var injections: [SigningInjection] = []
        let orderedPluginIDs = pluginLoadOrder + injectablePlugins.map(\.id).filter {
            selectedPluginIDs.contains($0) && !pluginLoadOrder.contains($0)
        }
        for pluginID in orderedPluginIDs where selectedPluginIDs.contains(pluginID) {
            guard let plugin = injectablePlugins.first(where: { $0.id == pluginID }),
                  let url = manager.fileURL(plugin) else { continue }
            injections.append(SigningInjection(
                fileURL: url,
                isFramework: url.pathExtension.lowercased() == "framework",
                weak: false,
                isResourceBundle: url.pathExtension.lowercased() == "bundle"
            ))
        }
        busy = true; progress = 0; phase = "准备修改"; detail = ""; signingLog = ["开始仅修改模式：\(job.app.name)"]; errorText = nil; resultURL = nil; batchOutputCount = 0
        let outputDirectory = signing.signedOutputDirectory
        Task.detached(priority: .userInitiated) {
            do {
                let output = try SigningEngine.modifyOnly(
                    ipaURL: ipaURL, bundleIdentifier: bundleID, displayName: displayName,
                    version: version, appIconURL: customAppIconURL,
                    injections: injections,
                    embeddedPluginsToRemove: embeddedPluginPathsToRemove,
                    outputDirectory: outputDirectory,
                ) { update in
                    Task { @MainActor in
                        progress = update.progress
                        phase = update.phase
                        detail = update.detail
                        signingLog.append([update.phase, update.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                        if signingLog.count > 40 { signingLog.removeFirst(signingLog.count - 40) }
                    }
                }
                await MainActor.run {
                    busy = false; resultURL = output; progress = 1
                    signingLog.append("修改完成（未签名）：\(output.lastPathComponent)")
                    store.infoMessage = AppText.text("IPA 修改完成，未进行签名")
                }
            } catch {
                await MainActor.run {
                    busy = false
                    errorText = error.localizedDescription
                    signingLog.append("修改失败：\(error.localizedDescription)")
                    store.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func install(_ url: URL) {
        installing = true
        installProgress = "正在安装…"
        let finalBundleID = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? job.app.bundleID
            : customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do {
                // 签名完成后走本机 OTA 安装服务，不要求电脑配对或原生安装组件。
                try await InstallCoordinator.shared.accept(
                    package: url,
                    bundleID: finalBundleID,
                    source: .local,
                    method: .overTheAir,
                    installation: installation
                ) { text in
                    installProgress = text
                }
                installing = false
                store.infoMessage = AppText.text("安装已发起")
            } catch {
                installing = false
                installProgress = ""
                store.errorMessage = error.localizedDescription
            }        }
    }
    private func share(_ url: URL, kind: PackageFilePresentation.Kind) {        do {
            presentation = try PackageFileActions.prepare(url, name: url.lastPathComponent, kind: kind)        } catch {
            store.errorMessage = error.localizedDescription
        }
    }
}

/// 通用可点选行：选中显示 checkmark。
private func selectableRow(
    selected: Bool,
    title: String,
    subtitle: String?,
    action: @escaping () -> Void
) -> some View {
    Button {
        action()
    } label: {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(UX.tint)
            }
        }
    }
}

/// 高级签名设置：把较少使用的修改能力收纳到分类页面，避免主签名页过长。
private struct SigningAdvancedSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var loadingAppInfo = false
    @State private var appInfoReadMessage: String?
    @Binding var bundleID: String
    @Binding var displayName: String
    @Binding var version: String
    @Binding var iconURL: URL?
    @Binding var photoItem: PhotosPickerItem?
    @Binding var entitlementsXML: String
    @Binding var selectedPluginIDs: Set<UUID>
    @Binding var pluginLoadOrder: [UUID]
    let plugins: [DownloadJob]
    let selectedProfile: SigningProfile?
    let selectedCertificate: SigningCertificate?
    let sourceIPAURL: URL?
    let onReplaceSourceIPA: (URL) -> Void
    let signingEnabled: Bool
    let targetBundleID: String
    let certificateFileExists: Bool
    let profileFileExists: Bool
    let passwordAvailable: Bool
    let entitlementsValid: Bool
    let selectedPluginFilesValid: Bool
    @Binding var batchSigningEnabled: Bool
    @Binding var selectedBatchJobIDs: Set<UUID>
    let availableIPAs: [DownloadJob]
    let batchIPAURLs: [UUID: URL]
    let selectedCertificateID: UUID?
    let selectedProfileID: UUID?
    let onSelectPresetCredentials: (UUID?, UUID?) -> Void
    @Binding var signingLog: [String]
    @Binding var autoInstallAfterSign: Bool
    @Binding var autoShareAfterSign: Bool
    @AppStorage("signing_preset_exists") private var savedPresetExists = false
    @AppStorage("signing_preset_bundle_id") private var savedPresetBundleID = ""
    @AppStorage("signing_preset_display_name") private var savedPresetDisplayName = ""
    @AppStorage("signing_preset_version") private var savedPresetVersion = ""
    @AppStorage("signing_preset_plugin_ids") private var savedPresetPluginIDs = ""
    @AppStorage("signing_preset_auto_install") private var savedPresetAutoInstall = false
    @AppStorage("signing_preset_auto_share") private var savedPresetAutoShare = false
    @AppStorage("signing_preset_certificate_id") private var savedPresetCertificateID = ""
    @AppStorage("signing_preset_profile_id") private var savedPresetProfileID = ""
    let onAutoMatch: () -> Void
    var body: some View {
        NavigationStack {
            List {
                NavigationLink { fileManagementPage } label: { category("修改APP包内文件", "直接编辑 IPA 内部文件，保存后可用于当前 IPA 签名", "folder") }
                NavigationLink { appInfoPage } label: { category("应用信息修改", "名称、Bundle ID、版本、图标替换与缺失尺寸补齐", "app.badge") }
                NavigationLink { permissionsPage } label: { category("签名权限配置", "描述文件权限、Entitlements、App Groups 等", "lock.shield") }
                    .disabled(!signingEnabled)
                NavigationLink { signingPage } label: { category("签名处理", "自动匹配、嵌套签名、完整性检查和批量签名", "ipazs.signature") }
                    .disabled(!signingEnabled)
                NavigationLink { installPage } label: { category("安装配置", "安装名称、应用共存和签名后安装", "iphone") }
                    .disabled(!signingEnabled)
                NavigationLink { outputPage } label: { category("输出与预设", "保存、分享、原包保留和常用配置", "folder.badge.gearshape") }
                NavigationLink { checkPage } label: { category("签名前检查与日志", "证书、描述文件、权限、插件和错误记录", "checklist") }
                    .disabled(!signingEnabled)
                if !signingEnabled {
                    Section {
                        Text("当前为「仅修改不签名」模式。证书、权限、签名和安装设置不可用；插件注入与应用信息修改仍可使用。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("高级设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }

    private func category(_ title: String, _ subtitle: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Group {
                if symbol == "ipazs.signature" {
                    Image(uiImage: RevealIconView.makeSignatureImage())
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: symbol).font(.title3)
                }
            }
            .foregroundStyle(UX.tint)
            .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }

    private var fileManagementPage: some View {
        Group {
            if let sourceIPAURL {
                SigningFileManagerView(sourceIPAURL: sourceIPAURL, onChanged: onReplaceSourceIPA)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "doc.questionmark").font(.largeTitle).foregroundStyle(.secondary)
                    Text("找不到 IPA").font(.headline)
                    Text("无法打开当前 IPA 包内文件。").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("修改APP包内文件")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func loadIPAApplicationInfo() async {
        guard let sourceIPAURL else {
            appInfoReadMessage = "找不到当前 IPA，无法自动读取应用信息。"
            return
        }
        loadingAppInfo = true
        appInfoReadMessage = nil
        defer { loadingAppInfo = false }
        do {
            let ipaURL = sourceIPAURL
            let app = try await Task.detached(priority: .utility) {
                try PackageService.inspect(ipaURL, preferInfoPlistName: true)
            }.value
            // 只填充空字段，避免覆盖用户已经输入的自定义内容。
            if displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !app.name.isEmpty {
                displayName = app.name
            }
            if bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !app.bundleID.isEmpty {
                bundleID = app.bundleID
            }
            if version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !app.version.isEmpty {
                version = app.version
            }
            appInfoReadMessage = "已读取 IPA 信息，可按需修改。"
        } catch {
            appInfoReadMessage = "读取 IPA 信息失败：\(error.localizedDescription)"
        }
    }

    private var appInfoPage: some View {
        Form {
            Section("应用信息") {
                if loadingAppInfo {
                    ProgressView("正在读取 IPA 信息…")
                } else if let appInfoReadMessage {
                    Text(appInfoReadMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                TextField("应用名称", text: $displayName)
                TextField("Bundle ID", text: $bundleID).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("版本号", text: $version).textInputAutocapitalization(.never)
            }
            Section("应用图标") {
                PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                    Label(iconURL == nil ? "选择替换图标" : "更换已选图标", systemImage: "photo")
                }
                if iconURL != nil { Label("已选择图标", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Text("选择新图标后，会替换现有 PNG，并按 Contents.json 补齐缺失的图标尺寸。若应用只在 Assets.car 中保存图标，当前会明确提示暂不支持。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("应用信息修改")
        .task(id: sourceIPAURL) { await loadIPAApplicationInfo() }
    }

    @State private var permissionSearchText = ""
    @State private var selectedPermissionKeys: Set<String> = []
    @State private var permissionSelectionLoaded = false

    private var profilePermissionDictionary: [String: Any] {
        guard let data = selectedProfile?.entitlementsData,
              let value = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = value as? [String: Any] else { return [:] }
        return dictionary
    }

    private var visiblePermissionKeys: [String] {
        profilePermissionDictionary.keys.sorted().filter { key in
            permissionSearchText.isEmpty ||
            permissionDisplayName(for: key).localizedCaseInsensitiveContains(permissionSearchText) ||
            key.localizedCaseInsensitiveContains(permissionSearchText)
        }
    }

    private func permissionDisplayName(for key: String) -> String {
        let names: [String: String] = [
            "com.apple.developer.coremedia.hls.low-latency": "低延迟 HLS",
            "com.apple.developer.networking.multipath": "多路径访问",
            "com.apple.developer.networking.wifi-info": "访问 Wi-Fi 信息",
            "com.apple.developer.networking.vpn.api": "个人 VPN",
            "com.apple.developer.associated-domains": "关联域",
            "com.apple.developer.kernel.extended-virtual-addressing": "扩展虚拟寻址",
            "com.apple.developer.networking.HotspotConfiguration": "热点配置",
            "com.apple.developer.usernotifications.time-sensitive": "时间敏感通知",
            "com.apple.developer.applesignin": "使用 Apple 登录",
            "com.apple.developer.usernotifications.communication": "通讯通知",
            "com.apple.developer.ubiquity-kvstore-identifier": "通用键值储存标识符",
            "com.apple.developer.team-identifier": "团队标识符",
            "application-identifier": "应用标识符",
            "keychain-access-groups": "钥匙串访问组",
            "get-task-allow": "允许调试",
            "aps-environment": "推送通知环境",
            "com.apple.security.application-groups": "App Groups（应用组）",
            "com.apple.developer.icloud-container-identifiers": "iCloud 容器",
            "com.apple.developer.icloud-services": "iCloud 服务",
            "com.apple.developer.healthkit": "健康数据",
            "com.apple.developer.in-app-payments": "Apple Pay"
        ]
        return names[key] ?? key
    }

    private func loadPermissionSelection(useDefaults: Bool) {
        let allowed = profilePermissionDictionary
        guard !allowed.isEmpty else {
            selectedPermissionKeys = []
            permissionSelectionLoaded = true
            return
        }
        if useDefaults {
            selectedPermissionKeys = Set(allowed.keys)
        } else if let data = entitlementsXML.data(using: .utf8),
                  let current = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            selectedPermissionKeys = Set(current.keys.filter { allowed[$0] != nil })
        } else {
            selectedPermissionKeys = Set(allowed.keys)
        }
        permissionSelectionLoaded = true
    }

    private func applyPermissionSelection() {
        let filtered = profilePermissionDictionary.filter { selectedPermissionKeys.contains($0.key) }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: filtered, format: .xml, options: 0),
              let xml = String(data: data, encoding: .utf8) else { return }
        entitlementsXML = xml
    }

    private var permissionsPage: some View {
        Form {
            Section("当前描述文件") {
                if let selectedProfile {
                    LabeledContent("名称", value: selectedProfile.displayName)
                    LabeledContent("Team ID", value: selectedProfile.teamID.isEmpty ? "未提供" : selectedProfile.teamID)
                    LabeledContent("Bundle ID 范围", value: selectedProfile.bundleIDPattern)
                    if let expiry = selectedProfile.expiresAt {
                        LabeledContent("有效期", value: expiry.formatted(date: .abbreviated, time: .omitted))
                    }
                } else {
                    Text("尚未选择描述文件。").foregroundStyle(.secondary)
                }
            }
            Section {
                Text("选择此应用需要保留的权限。已勾选的项目会写入签名，取消勾选的项目会从签名权限中移除。列表只显示当前描述文件允许的权限；一般保持默认即可。")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button("全选") { selectedPermissionKeys = Set(profilePermissionDictionary.keys) }
                    Spacer()
                    Button("恢复默认") { loadPermissionSelection(useDefaults: true) }
                }
                .font(.subheadline)
                if profilePermissionDictionary.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.shield").font(.title2).foregroundStyle(.secondary)
                        Text("没有可配置的权限").font(.body.weight(.medium))
                        Text("请先选择包含权限数据的描述文件。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else {
                    TextField("搜索权限名称或标识符", text: $permissionSearchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    ForEach(visiblePermissionKeys, id: \.self) { key in
                        Button {
                            if selectedPermissionKeys.contains(key) {
                                selectedPermissionKeys.remove(key)
                            } else {
                                selectedPermissionKeys.insert(key)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selectedPermissionKeys.contains(key) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selectedPermissionKeys.contains(key) ? UX.tint : .secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(permissionDisplayName(for: key))
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(key)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                Text("证书权限列表（已选 \(selectedPermissionKeys.count) 项）")
            }
            Section {
                Text("权限选择会在确认后应用到本次签名。未获描述文件授权的权限不会出现在列表中，也不能通过这里新增。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("证书权限配置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("确定") { applyPermissionSelection() }
                    .disabled(profilePermissionDictionary.isEmpty)
            }
        }
        .onAppear {
            if !permissionSelectionLoaded { loadPermissionSelection(useDefaults: false) }
        }
        .onChange(of: selectedProfileID) { _ in
            permissionSelectionLoaded = false
            loadPermissionSelection(useDefaults: false)
        }
    }

    private var pluginPage: some View {
        Form {
            Section("注入加载顺序") {
                if orderedSelectedPlugins.isEmpty {
                    Text("尚未选择插件。").foregroundStyle(.secondary)
                } else {
                    ForEach(orderedSelectedPlugins) { plugin in
                        let index = pluginLoadOrder.firstIndex(of: plugin.id) ?? 0
                        HStack {
                            Text("\(index + 1).")
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .leading)
                            Text(PackageStage.displayName(plugin.app.name))
                                .lineLimit(1)
                            Spacer()
                            Button {
                                movePlugin(plugin.id, by: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .disabled(index == 0)
                            Button {
                                movePlugin(plugin.id, by: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .disabled(index >= orderedSelectedPlugins.count - 1)
                        }
                    }
                }
            }
            Section("选择要注入的插件") {
                if plugins.isEmpty {
                    Text("下载页或插件库中暂无可注入的 dylib、Framework、SO 或 Deb 文件。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(plugins) { plugin in
                        let selected = selectedPluginIDs.contains(plugin.id)
                        Button {
                            if selected {
                                selectedPluginIDs.remove(plugin.id)
                                pluginLoadOrder.removeAll { $0 == plugin.id }
                            } else {
                                selectedPluginIDs.insert(plugin.id)
                                if !pluginLoadOrder.contains(plugin.id) { pluginLoadOrder.append(plugin.id) }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? UX.tint : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(PackageStage.displayName(plugin.app.name))
                                        .foregroundStyle(.primary)
                                    Text(PackageKind(rawValue: plugin.packageKind ?? "")?.label ?? "插件")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Section {
                Text("此处选择与签名页插件列表同步。独立 Dylib 和 Mach-O SO 作为动态库注入；Framework 会复制到 Frameworks 并加入加载路径；Deb 支持 data.tar、data.tar.gz、data.tar.xz、data.tar.bz2 和 data.tar.lzma，会提取 MobileSubstrate、Frameworks 与 Application Support 白名单目录中的插件。不会执行 Deb 安装脚本，也会跳过符号链接和特殊文件。ZIP 容器内的嵌套插件需先解压后再选择；依赖 Substrate/ElleKit 的插件仍需要目标应用内有兼容运行时。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("插件注入")
    }

    private var orderedSelectedPlugins: [DownloadJob] {
        let ordered = pluginLoadOrder.compactMap { id in
            plugins.first(where: { $0.id == id && selectedPluginIDs.contains($0.id) })
        }
        let missing = plugins.filter { selectedPluginIDs.contains($0.id) && !pluginLoadOrder.contains($0.id) }
        return ordered + missing
    }

    private func movePlugin(_ id: UUID, by offset: Int) {
        guard let index = pluginLoadOrder.firstIndex(of: id) else { return }
        let destination = index + offset
        guard pluginLoadOrder.indices.contains(destination) else { return }
        pluginLoadOrder.swapAt(index, destination)
    }

    private var signingPage: some View {
        Form {
            Section("批量签名") {
                Toggle("启用批量签名", isOn: $batchSigningEnabled)
                if batchSigningEnabled {
                    Text("选择多个已下载 IPA，按列表顺序逐个签名。批量模式保留每个应用原有名称、Bundle ID、版本和图标；统一使用当前证书、描述文件与插件。描述文件必须授权每个应用的 Bundle ID。批量模式只生成签名包，不会自动安装；完成后到「已签名」分类查看。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if availableIPAs.isEmpty {
                        Text("没有可用于批量签名的已下载 IPA。").foregroundStyle(.secondary)
                    } else {
                        ForEach(availableIPAs) { ipa in
                            let selected = selectedBatchJobIDs.contains(ipa.id)
                            Button {
                                if selected { selectedBatchJobIDs.remove(ipa.id) }
                                else { selectedBatchJobIDs.insert(ipa.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? UX.tint : .secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(PackageStage.displayName(ipa.app.name)).foregroundStyle(.primary)
                                        Text(ipa.app.bundleID).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text("已选择 \(selectedBatchJobIDs.count) 个 IPA。").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("证书与描述文件") {
                Button("自动匹配当前 Bundle ID") { onAutoMatch() }
                if let selectedProfile {
                    LabeledContent("当前描述文件", value: selectedProfile.displayName)
                    LabeledContent("Team ID", value: selectedProfile.teamID)
                } else {
                    Text("尚未匹配描述文件。").foregroundStyle(.secondary)
                }
            }
            Section("签名检查") {
                Label("证书/描述文件有效期、Team ID、Bundle ID 和证书授权预检", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Label("主程序、嵌套 App/App Extension/Framework 和 dylib 签名结果验证", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Label("多 IPA 批量签名", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Label("扩展 target 独立签名", systemImage: "clock")
            }
            Section {
                Text("已接通自动匹配、IPA 结构与最低系统版本读取、签名前证书/描述文件及权限范围预检、签名后主程序和嵌套组件验证，以及顺序批量签名。扩展 target 独立签名仍未接通。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("签名处理")
    }

    @State private var installSourceBundleID = ""
    @State private var installPrefillMessage: String?

    private var installRelationDescription: String {
        guard !installSourceBundleID.isEmpty else { return "正在读取原始 IPA 信息…" }
        let target = targetBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.isEmpty || target == installSourceBundleID { return "覆盖安装（原应用）" }
        return "应用共存（多开，需描述文件授权）"
    }

    private func prefillInstallConfiguration() async {
        guard let sourceIPAURL else { installPrefillMessage = "找不到当前 IPA，无法自动预填。"; return }
        installPrefillMessage = "正在读取当前 IPA…"
        do {
            let app = try await Task.detached(priority: .utility) {
                try PackageService.inspect(sourceIPAURL, preferInfoPlistName: true)
            }.value
            installSourceBundleID = app.bundleID
            displayName = app.name
            bundleID = app.bundleID
            installPrefillMessage = "已根据当前 IPA 自动填入名称和 Bundle ID。"
        } catch {
            installPrefillMessage = "自动预填失败：" + error.localizedDescription
        }
    }

    private var installPage: some View {
        Form {
            Section("安装配置") {
                TextField("安装显示名称", text: $displayName)
                TextField("Bundle ID（共存/多开）", text: $bundleID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("自动预填", systemImage: "wand.and.stars") {
                    Task { await prefillInstallConfiguration() }
                }
                LabeledContent("安装方式", value: installRelationDescription)
                if let installPrefillMessage {
                    Text(installPrefillMessage).font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("签名完成后自动发起安装", isOn: $autoInstallAfterSign)
            }
            Section {
                Text("自动预填读取当前 IPA 的原始名称和 Bundle ID。保持原 Bundle ID 为覆盖安装；改成不同 Bundle ID 即为应用共存（多开），必须获得描述文件授权。安装名称和 Bundle ID 与「应用信息修改」共用设置；自动安装只作用于签名模式，批量签名不会自动安装。")
            }.font(.footnote).foregroundStyle(.secondary)
        }
        .navigationTitle("安装配置")
        .task(id: sourceIPAURL) {
            guard let sourceIPAURL else { return }
            if let app = try? await Task.detached(priority: .utility, operation: {
                try PackageService.inspect(sourceIPAURL, preferInfoPlistName: true)
            }).value { installSourceBundleID = app.bundleID }
        }
    }

    private var outputPage: some View {
        Form {
            Section("输出行为") {
                Label("签名产物自动保存到「已签名」", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Label("原始 IPA 保持不变", systemImage: "archivebox.fill")
                    .foregroundStyle(.green)
                Toggle("签名完成后自动分享", isOn: $autoShareAfterSign)
                Label("签名结果可手动分享或保存到文件", systemImage: "square.and.arrow.up")
                    .foregroundStyle(.green)
            }
            Section("常用签名配置") {
                Button("保存当前设置为预设") {
                    savedPresetBundleID = bundleID
                    savedPresetDisplayName = displayName
                    savedPresetVersion = version
                    savedPresetPluginIDs = pluginLoadOrder.filter { selectedPluginIDs.contains($0) }.map(\.uuidString).joined(separator: ",")
                    savedPresetAutoInstall = autoInstallAfterSign
                    savedPresetAutoShare = autoShareAfterSign
                    savedPresetCertificateID = selectedCertificateID?.uuidString ?? ""
                    savedPresetProfileID = selectedProfileID?.uuidString ?? ""
                    savedPresetExists = true
                }
                .disabled(bundleID.isEmpty && displayName.isEmpty && version.isEmpty && selectedPluginIDs.isEmpty && !autoInstallAfterSign && !autoShareAfterSign)
                Button("载入已保存的预设") {
                    bundleID = savedPresetBundleID
                    displayName = savedPresetDisplayName
                    version = savedPresetVersion
                    pluginLoadOrder = savedPresetPluginIDs.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
                    selectedPluginIDs = Set(pluginLoadOrder)
                    autoInstallAfterSign = savedPresetAutoInstall
                    autoShareAfterSign = savedPresetAutoShare
                    onSelectPresetCredentials(
                        UUID(uuidString: savedPresetCertificateID),
                        UUID(uuidString: savedPresetProfileID)
                    )
                }
                .disabled(!savedPresetExists)
                Button("恢复默认设置", role: .destructive) {
                    bundleID = ""
                    displayName = ""
                    version = ""
                    iconURL = nil
                    photoItem = nil
                    selectedPluginIDs = []
                    pluginLoadOrder = []
                    autoInstallAfterSign = false
                    autoShareAfterSign = false
                }
            }
            Section {
                Text("预设保存在本机设置中，不包含证书文件或证书密码。自动安装优先于自动分享；批量签名仅保存产物。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("输出与预设")
    }

    private var checkPage: some View {
        let certificate = selectedCertificate
        let profile = selectedProfile
        let certificateNotExpired = certificate.map { $0.expiresAt == nil || $0.expiresAt! > Date() } ?? false
        let profileNotExpired = profile.map { $0.expiresAt == nil || $0.expiresAt! > Date() } ?? false
        let teamMatches = certificate != nil && profile != nil &&
            (certificate!.teamID.isEmpty || profile!.teamID.isEmpty || certificate!.teamID == profile!.teamID)
        let ipaInfo = sourceIPAURL.flatMap { try? PackageService.inspect($0) }
        let certificateAllowed: Bool = {
            guard let certificate, let profile else { return false }
            guard let allowed = profile.certificates, !allowed.isEmpty else { return true }
            guard let fingerprint = certificate.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased() else { return false }
            let values = allowed.compactMap { $0.fingerprint?.replacingOccurrences(of: ":", with: "").uppercased() }
            return !values.isEmpty && values.contains(fingerprint)
        }()
        let ipaReady = ipaInfo != nil
        let osCompatible = ipaInfo.map {
            $0.minimumOS.isEmpty ||
                UIDevice.current.systemVersion.compare($0.minimumOS, options: .numeric) != .orderedAscending
        } ?? false

        return Form {
            Section {
                if batchSigningEnabled {
                }
                preflightRow("IPA 文件与结构", passed: ipaReady,
                             detail: ipaInfo.map { "\($0.name) · \($0.bundleID)" } ?? "无法读取 Payload/Info.plist")
                preflightRow("系统版本兼容", passed: osCompatible,
                             detail: ipaInfo.map { $0.minimumOS.isEmpty ? "IPA 未声明最低系统版本" : "最低需要 iOS \($0.minimumOS)" } ?? "无法读取 IPA")
                preflightRow("p12 证书文件", passed: certificate != nil && certificateFileExists,
                             detail: certificate?.displayName ?? "尚未选择证书")
                preflightRow("证书密码", passed: passwordAvailable,
                             detail: passwordAvailable ? "已从钥匙串读取" : "钥匙串中没有可用密码")
                preflightRow("证书有效期", passed: certificateNotExpired,
                             detail: certificate?.expiresAt?.formatted(date: .abbreviated, time: .omitted) ?? (certificate == nil ? "尚未选择证书" : "未提供到期时间"))
                preflightRow("描述文件文件", passed: profile != nil && profileFileExists,
                             detail: profile?.displayName ?? "尚未选择描述文件")
                preflightRow("描述文件有效期", passed: profileNotExpired,
                             detail: profile?.expiresAt?.formatted(date: .abbreviated, time: .omitted) ?? (profile == nil ? "尚未选择描述文件" : "未提供到期时间"))
                preflightRow("Team ID 匹配", passed: teamMatches,
                             detail: teamMatches ? "证书与描述文件一致" : "缺少证书/描述文件或 Team ID 不一致")
                preflightRow("证书在描述文件允许列表中", passed: certificateAllowed,
                             detail: certificateAllowed ? "匹配或描述文件未限制证书列表" : "当前证书不在允许列表")
                preflightRow("Entitlements 编辑内容", passed: entitlementsValid,
                             detail: entitlementsValid ? "格式正确且未超出描述文件授权" : "格式错误或包含未授权权限")
                preflightRow("插件文件", passed: selectedPluginFilesValid,
                             detail: selectedPluginFilesValid ? "所选插件文件路径均有效" : "有插件文件丢失")
            } header: {
                Text("本次签名预检")
            } footer: {
                Text("以上为签名前静态预检；真正签名后还会再次校验主程序、嵌套组件和动态库签名。")
            }
            Section("本次处理日志") {
                if signingLog.isEmpty {
                    Text("尚无处理记录。签名或仅修改后，阶段进度和失败原因会保存在本机。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(signingLog.indices, id: \.self) { index in
                        Text(signingLog[index]).font(.footnote).textSelection(.enabled)
                    }
                    Button("清空日志", role: .destructive) {
                        signingLog.removeAll()
                    }
                }
            }
        }.navigationTitle("检查与日志")
    }

    private func preflightRow(_ title: String, passed: Bool, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(passed ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}



/// 从 IPA 中按需读取图片文件，在文件列表显示真实缩略图。
private struct SigningArchiveImageThumbnail: View {
    let ipaURL: URL
    let relativePath: String
    @State private var thumbnail: UIImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 19))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemBackground))
            }
        }
        .task(id: ipaURL.path + "|" + relativePath) {
            thumbnail = nil
            let input = ipaURL
            let path = relativePath
            let data = try? await Task.detached(priority: .utility) {
                try SigningEngine.readAppFile(in: input,
                                              relativePath: path,
                                              maximumByteCount: 8 * 1024 * 1024)
            }.value
            guard let data, let image = UIImage(data: data) else { return }
            thumbnail = image
        }
    }
}

/// IPA 内部文件管理：采用逐层目录浏览，所有改动生成新的 IPA。
private struct SigningFileManagerView: View {
    let sourceIPAURL: URL
    let onChanged: (URL) -> Void
    @State private var workingIPAURL: URL
    @State private var files: [SigningEngine.AppArchiveFile] = []
    @State private var directories: [String] = []
    @State private var appDisplayName = ""
    @State private var currentDirectory = ""
    @State private var searchText = ""
    @State private var loading = false
    @State private var issue: String?
    @State private var editorPath: String?
    @State private var editorText = ""
    @State private var previewImage: UIImage?
    @State private var previewPath: String?
    @State private var previewPixelSize = CGSize.zero
    @State private var previewZoom: CGFloat = 1
    @State private var importing = false
    @State private var replacementTargetPath: String?
    @State private var saving = false

    init(sourceIPAURL: URL, onChanged: @escaping (URL) -> Void) {
        self.sourceIPAURL = sourceIPAURL
        self.onChanged = onChanged
        _workingIPAURL = State(initialValue: sourceIPAURL)
    }

    // 只显示当前目录的直接子项，按完整路径组件判断父目录，避免深层文件串入。
    private var visibleFiles: [SigningEngine.AppArchiveFile] {
        files.filter { file in
            let components = file.relativePath.split(separator: "/").map(String.init)
            guard !components.isEmpty else { return false }
            return components.dropLast().joined(separator: "/") == currentDirectory
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var visibleFolders: [String] {
        let currentComponents = currentDirectory.split(separator: "/").map(String.init)
        return directories.compactMap { path -> String? in
            let components = path.split(separator: "/").map(String.init)
            guard components.count == currentComponents.count + 1,
                  Array(components.prefix(currentComponents.count)) == currentComponents else { return nil }
            return components.last
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var filteredFiles: [SigningEngine.AppArchiveFile] {
        guard !searchText.isEmpty else { return visibleFiles }
        return visibleFiles.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    private var filteredFolders: [String] {
        guard !searchText.isEmpty else { return visibleFolders }
        return visibleFolders.filter { $0.localizedCaseInsensitiveContains(searchText) }
    }

    private var directoryTitle: String {
        currentDirectory.isEmpty ? "APP 根目录" : URL(fileURLWithPath: currentDirectory).lastPathComponent
    }

    private var breadcrumb: String {
        let suffix = currentDirectory.isEmpty ? "根目录" : currentDirectory.replacingOccurrences(of: "/", with: "  /  ")
        return "Payload  /  \(appDisplayName.isEmpty ? "APP" : appDisplayName)  /  \(suffix)"
    }

    @ViewBuilder
    private var directoryHeader: some View {
        Section {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(UX.tint.opacity(0.13))
                        .frame(width: 54, height: 54)
                    Image(systemName: "app")
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(UX.tint)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(appDisplayName.isEmpty ? workingIPAURL.deletingPathExtension().lastPathComponent : appDisplayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text("正在查看 IPA 内部文件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if saving || loading {
                    ProgressView()
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            .padding(.vertical, 5)
            Text(breadcrumb)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var directoryIssueSection: some View {
        if let issue {
            Section {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private var directoryLoadingSection: some View {
        if loading && files.isEmpty {
            Section {
                HStack {
                    Spacer()
                    ProgressView("正在读取目录…")
                    Spacer()
                }
                .padding(.vertical, 24)
            }
        }
    }

    @ViewBuilder
    private var folderSection: some View {
        if !loading || !files.isEmpty {
            if !filteredFolders.isEmpty {
                Section {
                    ForEach(filteredFolders, id: \.self) { folder in
                        folderRow(folder)
                    }
                } header: {
                    HStack {
                        Text("文件夹")
                        Spacer()
                        Text("\(filteredFolders.count) 项").textCase(nil)
                    }
                }
            }
        }
    }

    private func folderRow(_ folder: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                currentDirectory = currentDirectory.isEmpty ? folder : currentDirectory + "/" + folder
                searchText = ""
            }
        } label: {
            HStack(spacing: 13) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 25))
                    .foregroundStyle(Color(red: 0.91, green: 0.66, blue: 0.25))
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(folder)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("文件夹")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var filesSection: some View {
        if !loading || !files.isEmpty {
            Section {
                if filteredFiles.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: searchText.isEmpty ? "folder" : "magnifyingglass")
                            .font(.system(size: 30))
                            .foregroundStyle(.tertiary)
                        Text(searchText.isEmpty ? "此目录暂无文件" : "没有找到匹配文件")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text(searchText.isEmpty ? "当前目录没有直接文件，可以导入文件到这里。" : "试试其他文件名称。")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(filteredFiles) { file in
                        fileRow(file)
                    }
                }
            } header: {
                HStack {
                    Text("文件")
                    Spacer()
                    Text("\(filteredFiles.count) 项").textCase(nil)
                }
            }
        }
    }

    private func fileRow(_ file: SigningEngine.AppArchiveFile) -> some View {
        Button {
            openForEditing(file)
        } label: {
            HStack(spacing: 13) {
                if isImageFile(file.name) {
                    SigningArchiveImageThumbnail(ipaURL: workingIPAURL, relativePath: file.relativePath)
                        .frame(width: 38, height: 38)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    Image(systemName: fileSymbol(for: file.name))
                        .font(.system(size: 23))
                        .foregroundStyle(fileColor(for: file.name))
                        .frame(width: 38, height: 38)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(file.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(URL(fileURLWithPath: file.name).pathExtension.uppercased().isEmpty ? "文件" : URL(fileURLWithPath: file.name).pathExtension.uppercased())  ·  \(file.byteCount.byteLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("编辑 / 查看", systemImage: "pencil") { openForEditing(file) }
            Button("导入替换", systemImage: "arrow.triangle.2.circlepath") {
                replacementTargetPath = file.relativePath
                importing = true
            }
            Button("删除文件", systemImage: "trash", role: .destructive) {
                Task { await remove(file) }
            }
        }
        .swipeActions {
            Button("删除", systemImage: "trash", role: .destructive) {
                Task { await remove(file) }
            }
            Button("替换", systemImage: "arrow.triangle.2.circlepath") {
                replacementTargetPath = file.relativePath
                importing = true
            }
            .tint(UX.tint)
        }
    }

    var body: some View {
        List {
            directoryHeader
            directoryIssueSection
            directoryLoadingSection
            folderSection
            filesSection
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索当前目录")
        .navigationTitle(currentDirectory.isEmpty ? "修改 APP 包内文件" : directoryTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if !currentDirectory.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            currentDirectory = (currentDirectory as NSString).deletingLastPathComponent
                            searchText = ""
                        }
                    } label: {
                        Label("返回", systemImage: "chevron.left")
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("导入文件到当前目录", systemImage: "plus") {
                        replacementTargetPath = nil
                        importing = true
                    }
                    Button("刷新目录", systemImage: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                    .disabled(loading || saving)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body.weight(.medium))
                }
                .disabled(saving)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    replacementTargetPath = nil
                    importing = true
                } label: {
                    Label("导入文件", systemImage: "plus")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .disabled(loading || saving)

                Button {
                    Task { await refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body.weight(.semibold))
                        .frame(width: 46, height: 44)
                }
                .buttonStyle(.bordered)
                .disabled(loading || saving)
                .accessibilityLabel("刷新目录")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .background(.bar)
        }
        .overlay {
            if saving {
                ZStack {
                    Color.black.opacity(0.12).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在保存修改并重新打包 IPA…")
                            .font(.footnote.weight(.medium))
                    }
                    .padding(22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
        .task { await refresh() }
        .refreshable { await refresh() }
        .onChange(of: sourceIPAURL) { newURL in
            workingIPAURL = newURL
            currentDirectory = ""
            searchText = ""
            Task { await refresh() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let targetPath = replacementTargetPath
                replacementTargetPath = nil
                Task { await importReplacement(url, targetPath: targetPath) }
            case .failure(let error):
                issue = "导入失败：\(error.localizedDescription)"
            }
        }
        .sheet(isPresented: Binding(get: { previewPath != nil }, set: { if !$0 { previewPath = nil; previewImage = nil; previewZoom = 1 } })) {
            NavigationStack {
                VStack(spacing: 0) {
                    if let previewImage {
                        GeometryReader { geometry in
                            ScrollView([.horizontal, .vertical]) {
                                Image(uiImage: previewImage)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: max(geometry.size.width, 1) * previewZoom,
                                           height: max(geometry.size.height, 1) * previewZoom)
                                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                                    .gesture(MagnificationGesture().onChanged { previewZoom = min(max($0, 1), 5) })
                            }
                            .background(Color(uiColor: .systemBackground))
                        }
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                            Text("无法预览图片").font(.headline)
                            Text("图片格式不受支持或文件已损坏。").font(.footnote).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    HStack {
                        Label("\(Int(previewPixelSize.width)) × \(Int(previewPixelSize.height))", systemImage: "aspectratio")
                        Spacer()
                        Text(previewPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "")
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding()
                }
                .navigationTitle("图片预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            previewPath = nil
                            previewImage = nil
                            previewZoom = 1
                        } label: {
                            Label("关闭", systemImage: "xmark")
                                .foregroundStyle(.primary)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Menu {
                            Button("替换图片", systemImage: "arrow.triangle.2.circlepath") {
                                replacementTargetPath = previewPath
                                previewPath = nil
                                previewImage = nil
                                importing = true
                            }
                            Button("删除图片", systemImage: "trash", role: .destructive) {
                                guard let path = previewPath else { return }
                                previewPath = nil
                                previewImage = nil
                                Task { await applyChange(path: path, data: nil, source: nil, remove: true) }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.primary)
                                .padding(8)
                                .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                        }
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { editorPath != nil }, set: { if !$0 { editorPath = nil } })) {
            NavigationStack {
                VStack(spacing: 0) {
                    HStack {
                        Image(systemName: "doc.text")
                            .foregroundStyle(UX.tint)
                        Text(editorPath ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.secondary.opacity(0.08))
                    TextEditor(text: $editorText)
                        .font(.system(.body, design: .monospaced))
                        .padding(8)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .navigationTitle(editorPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "编辑文件")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { editorPath = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { Task { await saveTextFile() } }
                            .disabled(saving)
                    }
                }
            }
        }
    }

    private func isImageFile(_ name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "heic", "gif", "webp"].contains(ext)
    }

    private func fileSymbol(for name: String) -> String {
        switch name.lowercased().split(separator: ".").last.map(String.init) ?? "" {
        case "plist": return "list.bullet.rectangle"
        case "json", "xml", "yaml", "yml", "toml", "ini", "conf": return "doc.text"
        case "dylib", "so", "framework": return "gearshape.2"
        case "png", "jpg", "jpeg", "gif", "heic", "webp": return "photo"
        case "strings", "txt", "md", "html", "css", "js": return "doc.plaintext"
        default: return "doc"
        }
    }

    /// 按文件格式给图标着色，便于在目录中快速区分资源类型。
    private func fileColor(for name: String) -> Color {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        if name.lowercased() == "info.plist" { return .orange }
        switch ext {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg", "icns":
            return .black
        case "mp4", "mov", "m4v", "avi":
            return .pink
        case "mp3", "m4a", "wav", "aac", "caf":
            return .orange
        case "plist", "json", "xml", "yaml", "yml", "toml", "ini", "conf":
            return .orange
        case "strings", "txt", "md", "rtf", "html", "css":
            return .blue
        case "js", "ts", "swift", "m", "mm", "h", "c", "cpp", "py", "sh":
            return .green
        case "dylib", "so", "framework", "bundle", "deb":
            return .indigo
        case "zip", "ipa", "tar", "gz", "xz", "7z":
            return .brown
        case "ttf", "otf", "woff", "woff2":
            return .teal
        case "db", "sqlite", "sqlite3":
            return .cyan
        case "car":
            return .indigo
        default:
            return .secondary
        }
    }

    private func refresh() async {
        loading = true
        let inputURL = workingIPAURL
        do {
            let result = try await Task.detached(priority: .utility) {
                (try SigningEngine.listAppFiles(in: inputURL),
                 try SigningEngine.listAppDirectories(in: inputURL),
                 try SigningEngine.appDisplayName(in: inputURL))
            }.value
            files = result.0
            directories = result.1
            appDisplayName = result.2
            let components = currentDirectory.split(separator: "/").map(String.init)
            if !components.isEmpty {
                let directoryStillExists = directories.contains { path in
                    let pathComponents = path.split(separator: "/").map(String.init)
                    return pathComponents.count == components.count &&
                        pathComponents == components
                }
                if !directoryStillExists { currentDirectory = "" }
            }
            issue = nil
        } catch {
            issue = "读取失败：\(error.localizedDescription)"
        }
        loading = false
    }

    private func openForEditing(_ file: SigningEngine.AppArchiveFile) {
        let ext = URL(fileURLWithPath: file.name).pathExtension.lowercased()
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "gif"]
        if imageExtensions.contains(ext) {
            let inputURL = workingIPAURL
            Task {
                do {
                    let data = try await Task.detached(priority: .utility) {
                        try SigningEngine.readAppFile(in: inputURL,
                                                     relativePath: file.relativePath,
                                                     maximumByteCount: 30 * 1024 * 1024)
                    }.value
                    guard let image = UIImage(data: data) else {
                        issue = "图片数据无法解码，可能文件已损坏。"
                        return
                    }
                    previewImage = image
                    previewPath = file.relativePath
                    previewPixelSize = CGSize(width: image.size.width * image.scale,
                                              height: image.size.height * image.scale)
                    previewZoom = 1
                    issue = nil
                } catch {
                    issue = "图片读取失败：\(error.localizedDescription)"
                }
            }
            return
        }
        if ext == "car" {
            issue = "这是编译后的 Assets.car 资源目录，当前不能直接预览。请先查找同目录中的 PNG 图标；Assets.car 图标解析需要单独支持。"
            return
        }
        let inputURL = workingIPAURL
        Task {
            do {
                let data = try await Task.detached(priority: .utility) {
                    try SigningEngine.readAppFile(in: inputURL, relativePath: file.relativePath)
                }.value
                guard let text = String(data: data, encoding: .utf8) else {
                    issue = "该文件不是 UTF-8 文本，不能直接编辑。图片可直接点开预览；其他二进制文件可通过长按或左滑导入同名文件替换。"
                    return
                }
                editorPath = file.relativePath
                editorText = text
                issue = nil
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func saveTextFile() async {
        guard let path = editorPath else { return }
        await applyChange(path: path, data: Data(editorText.utf8), source: nil, remove: false)
        if issue == nil { editorPath = nil }
    }

    private func remove(_ file: SigningEngine.AppArchiveFile) async {
        await applyChange(path: file.relativePath, data: nil, source: nil, remove: true)
    }

    private func importReplacement(_ url: URL, targetPath: String?) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let path = targetPath ?? (currentDirectory.isEmpty ? url.lastPathComponent : currentDirectory + "/" + url.lastPathComponent)
        await applyChange(path: path, data: nil, source: url, remove: false)
    }

    private func applyChange(path: String, data: Data?, source: URL?, remove: Bool) async {
        saving = true
        issue = nil
        let inputURL = workingIPAURL
        do {
            let outputDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("ipazs-file-edits", isDirectory: true)
            let output = try await Task.detached(priority: .utility) {
                try SigningEngine.updateAppFile(
                    in: inputURL,
                    relativePath: path,
                    replacementData: data,
                    replacementSourceURL: source,
                    remove: remove,
                    outputDirectory: outputDirectory
                )
            }.value
            workingIPAURL = output
            onChanged(output)
            await refresh()
        } catch {
            issue = "保存修改失败：\(error.localizedDescription)"
        }
        saving = false
    }
}
