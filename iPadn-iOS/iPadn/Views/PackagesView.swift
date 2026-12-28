import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation

private struct EmbeddedPluginSource: Identifiable, Hashable {
    let url: URL
    let name: String
    let detail: String
    var id: String { url.standardizedFileURL.path }
}

struct PackagesView: View {
    /// Dedicated ZIP and plugin library workspaces reuse the original package actions.
    var isZIPLibrary = false
    var isPluginLibrary = false
    /// true when the package library is embedded as the IPA workspace in SigningCenterView.
    var isSigningCenterEmbedded = false
    @EnvironmentObject private var store: ToolStore
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var ui = FairPlayPresentation.shared
    @ObservedObject private var service = FairPlayHub.shared.service
    @ObservedObject private var records = DecryptRecordStore.shared
    @ObservedObject private var packageRemovals = PackageFileRemovalStore.shared

    @State private var products = false
    /// 插件库 / 压缩包库分组默认收起，点标题行展开。
    @State private var pluginsExpanded = false
    @State private var zipsExpanded = false
    /// 当前正在查看的 ZIP 插件清单。
    @State private var selectedZIPForPlugins: DownloadJob?
    @State private var pendingPluginFolderAssignment: DownloadJob?
    @StateObject private var pluginFolderStore = PluginLibraryFolderStore()
    @State private var selectedPluginFolder: String?
    @State private var isViewingPluginFolder = false
    @State private var folderNameInput = ""
    @State private var showingFolderPrompt = false
    @State private var pendingFolderRename: String?
    @State private var picking = false
    @State private var importing = false
    @State private var term = ""
    @State private var sort = 0
    @State private var standalone: [URL] = []
    @State private var orphanedOutputs: [URL] = []
    @State private var importedIDs: Set<UUID> = []
    @AppStorage("signing_managed_plugin_ids") private var managedPluginIDsJSON = "[]"
    @State private var importTotal = 0
    @State private var importProcessed = 0
    @State private var importSucceeded = 0
    @State private var importIssue: String?
    @State private var duplicateImportName: String?
    @State private var duplicateImportContinuation: CheckedContinuation<DuplicateImportChoice, Never>?
    @State private var presentation: PackageFilePresentation?
    @State private var pendingDelete: PendingDelete?
    @State private var swipingDeleteJobs = Set<UUID>()
    @State private var editing = false
    @State private var selection = Set<SelectionItem>()
    @State private var confirmingBatchDelete = false
    @State private var showingSigningCertificates = false
    @State private var showingPluginInjection = false
    @State private var pluginExtractionSourceURL: URL?
    @State private var signingJob: DownloadJob?
    @State private var signingSourceURL: URL?
    #if canImport(TestFlightKit)
    @ObservedObject private var tfProducts = TFProductIndex.shared
    @ObservedObject private var tfModel = TFHomeModel.shared
    @State private var installingTFItem: TFProductItem?
    #endif
    @Environment(\.openURL) private var openURL
    /// 本地独立 IPA 一键安装的进行中文件。
    @State private var installingStandalone: URL?

    private enum DuplicateImportChoice { case replace, keepBoth, skip }

    private enum SelectionItem: Hashable {
        case job(UUID)
        case standalone(URL)
        case output(UUID)
        case orphan(URL)
        #if canImport(TestFlightKit)
        case tf(String)
        #endif
    }

    private enum PendingDelete: Identifiable {
        case originalJob(DownloadJob)
        case standaloneFile(URL)
        case outputRecord(DecryptRecord, URL)
        case unlinkedFile(URL)
        #if canImport(TestFlightKit)
        case tfProduct(TFProductItem)
        #endif

        var id: String {
            switch self {
            case .originalJob(let job): return "job-\(job.id.uuidString)"
            case .standaloneFile(let url): return "file-\(url.path)"
            case .outputRecord(let record, _): return "rec-\(record.id.uuidString)"
            case .unlinkedFile(let url): return "orphan-\(url.path)"
            #if canImport(TestFlightKit)
            case .tfProduct(let item): return "tf-\(item.bundleID)"
            #endif
            }
        }
    }

    private var managedPluginIDs: Set<UUID> {
        guard let data = managedPluginIDsJSON.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(values.compactMap { UUID(uuidString: $0) })
    }

    private func saveManagedPluginIDs(_ ids: Set<UUID>) {
        let values = ids.map(\.uuidString).sorted()
        guard let data = try? JSONEncoder().encode(values),
              let value = String(data: data, encoding: .utf8) else { return }
        managedPluginIDsJSON = value
    }

    private var managedPlugins: [DownloadJob] {
        pluginJobs.filter { managedPluginIDs.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var importFailures: [DownloadJob] {
        manager.jobs.filter { job in importedIDs.contains(job.id) && job.status == .failed }
    }

    private var allOriginals: [DownloadJob] {
        manager.jobs.filter { $0.rawFormat == nil && $0.status == .completed && manager.fileURL($0) != nil }
    }

    /// 当前任务嗅探出的文件种类；未识别时按应用处理。
    private func kind(of job: DownloadJob) -> PackageKind {
        PackageKind(rawValue: job.packageKind ?? "") ?? .app
    }

    /// 插件库按实际本地文件扩展名识别，避免任务中的 packageKind 缺失或过期时整库被过滤为空。
    /// DEB 原始包仍单独留在插件提取页，不列入可注入插件库。
    private var pluginJobs: [DownloadJob] {
        allOriginals.filter { job in
            guard let url = manager.fileURL(job) else { return false }
            return ["dylib", "framework", "so", "bundle"].contains(url.pathExtension.lowercased())
        }
    }

    /// 原始 DEB 仅作为提取来源管理，不进入插件分类或签名注入列表。
    private var debJobs: [DownloadJob] {
        allOriginals.filter { kind(of: $0) == .deb }
    }

    /// 普通 zip 压缩包，归入压缩包库分组。
    private var zipJobs: [DownloadJob] {
        allOriginals.filter { kind(of: $0) == .zip }
    }

    /// IPA 应用列表；DEB 和 ZIP 分别由插件提取、ZIP 库管理。
    private var appJobs: [DownloadJob] {
        allOriginals.filter { !kind(of: $0).isPlugin && kind(of: $0) != .zip && kind(of: $0) != .deb }
    }

    /// 包内插件只在用户点选 IPA 后按需扫描，不自动解包。
    private var embeddedPluginSources: [EmbeddedPluginSource] {
        var sources = appJobs.compactMap { job -> EmbeddedPluginSource? in
            guard let url = manager.fileURL(job), url.pathExtension.lowercased() == "ipa" else { return nil }
            let version = job.conciseVersionLabel
            return EmbeddedPluginSource(url: url,
                                          name: PackageStage.displayName(job.app.name),
                                          detail: [version, job.app.bundleID].filter { !$0.isEmpty }.joined(separator: " │ "))
        }
        sources.append(contentsOf: standalone.compactMap { url -> EmbeddedPluginSource? in
            guard url.pathExtension.lowercased() == "ipa" else { return nil }
            let meta = ui.localMetadata[url]
            let name = PackageStage.displayName(meta?.name ?? url.deletingPathExtension().lastPathComponent)
            let detail = [meta?.version, meta?.bundleID].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " │ ")
            return EmbeddedPluginSource(url: url, name: name, detail: detail)
        })
        var seen = Set<String>()
        return sources.filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 提取入口列出 IPA 项目和独立 DEB 原始包；DEB 不再依赖插件库的管理勾选状态。
    private var pluginExtractionSources: [EmbeddedPluginSource] {
        var sources = embeddedPluginSources
        sources.append(contentsOf: debJobs.compactMap { job -> EmbeddedPluginSource? in
            guard let url = manager.fileURL(job), url.pathExtension.lowercased() == "deb" else { return nil }
            return EmbeddedPluginSource(url: url,
                                        name: PackageStage.displayName(job.app.name),
                                        detail: "原始 DEB │ \(job.app.size.byteLabel)")
        })
        var seen = Set<String>()
        return sources.filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var originals: [DownloadJob] {
        appJobs.filter {
            matches([$0.app.name, $0.app.version, $0.app.bundleID, $0.localFilename ?? ""])
        }.sorted {
            sort == 1 ? $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending
                : sort == 2 ? $0.app.size > $1.app.size
                : $0.createdAt > $1.createdAt
        }
    }

    /// 插件库列表（按搜索词过滤、同排序）。
    private var filteredPlugins: [DownloadJob] {
        pluginJobs.filter {
            matches([$0.app.name, $0.app.version, $0.app.bundleID, $0.localFilename ?? "", kind(of: $0).label])
        }.sorted {
            sort == 1 ? $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending
                : sort == 2 ? $0.app.size > $1.app.size
                : $0.createdAt > $1.createdAt
        }
    }

    /// 压缩包库列表（按搜索词过滤、同排序）。
    private var filteredZips: [DownloadJob] {
        zipJobs.filter {
            matches([$0.app.name, $0.app.version, $0.app.bundleID, $0.localFilename ?? "", kind(of: $0).label])
        }.sorted {
            sort == 1 ? $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending
                : sort == 2 ? $0.app.size > $1.app.size
                : $0.createdAt > $1.createdAt
        }
    }

    private var filteredStandalone: [URL] {
        standalone.filter { url in
            let meta = ui.localMetadata[url]
            return matches([meta?.name ?? "", meta?.version ?? "", meta?.bundleID ?? "", url.lastPathComponent])
        }.sorted { lhs, rhs in
            let lMeta = ui.localMetadata[lhs], rMeta = ui.localMetadata[rhs]
            let lName = PackageStage.displayName(lMeta?.name ?? lhs.deletingPathExtension().lastPathComponent)
            let rName = PackageStage.displayName(rMeta?.name ?? rhs.deletingPathExtension().lastPathComponent)
            if sort == 1 { return lName.localizedStandardCompare(rName) == .orderedAscending }
            if sort == 2 { return (lMeta?.bytes ?? 0) > (rMeta?.bytes ?? 0) }
            return lName.localizedStandardCompare(rName) == .orderedAscending
        }
    }

    private var allOutputs: [DecryptRecord] {
        records.records.filter { ui.currentOutput($0) != nil && $0.state != .plain }
    }

    private var outputs: [DecryptRecord] {
        allOutputs.filter { record in
            #if canImport(TestFlightKit)
            let source = ui.source(for: record, manager: manager)
            let tfItem = source.flatMap { tfProducts.item(forFile: $0) }
            let isTF = record.isTestFlight == true || tfItem != nil || source?.path.contains("/TestFlight/") == true
            var fields = [record.appName, tfItem?.displayName ?? "", record.version ?? "", record.bundleID ?? "", record.outputName ?? ""]
            if isTF { fields.append(contentsOf: ["TestFlight", "TF"]) }
            return matches(fields)
            #else
            var fields = [record.appName, record.version ?? "", record.bundleID ?? "", record.outputName ?? ""]
            if record.isTestFlight == true { fields.append(contentsOf: ["TestFlight", "TF"]) }
            return matches(fields)
            #endif
        }.sorted {
            sort == 1 ? $0.appName.localizedStandardCompare($1.appName) == .orderedAscending
                : sort == 2 ? ($0.outputBytes ?? 0) > ($1.outputBytes ?? 0)
                : $0.startedAt > $1.startedAt
        }
    }

    private var filteredOrphans: [URL] {
        orphanedOutputs.filter { matches([$0.lastPathComponent]) }
    }

    #if canImport(TestFlightKit)
    private var filteredTFItems: [TFProductItem] {
        tfProducts.items.filter { item in
            matches([item.displayName, item.shortVersion, item.buildVersion, item.bundleID, "TestFlight", "TF"])
        }.sorted { lhs, rhs in
            if sort == 1 { return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending }
            if sort == 2 { return lhs.fileSize > rhs.fileSize }
            return lhs.modifiedAt > rhs.modifiedAt
        }
    }
    private var tfCount: Int { tfProducts.items.count }
    #else
    private var tfCount: Int { 0 }
    #endif

    private var originalCount: Int { appJobs.count + standalone.count + tfCount }
    private var outputCount: Int { allOutputs.count + orphanedOutputs.count }
    private var allEmpty: Bool { originalCount == 0 && outputCount == 0 && !service.isRunning && !importing && importedIDs.isEmpty }
    private var hasVisibleItems: Bool {
        if isZIPLibrary { return !filteredZips.isEmpty }
        if isPluginLibrary { return !filteredPlugins.filter { $0.pluginFolder == selectedPluginFolder }.isEmpty }
        if products { return !(outputs.isEmpty && filteredOrphans.isEmpty) }
        #if canImport(TestFlightKit)
        return !(originals.isEmpty && filteredStandalone.isEmpty && filteredTFItems.isEmpty)
        #else
        return !(originals.isEmpty && filteredStandalone.isEmpty)
        #endif
    }
    private var selectableItems: [SelectionItem] {
        if isZIPLibrary {
            return filteredZips.map { .job($0.id) }
        }
        if isPluginLibrary {
            guard isViewingPluginFolder else { return [] }
            return filteredPlugins.filter { $0.pluginFolder == selectedPluginFolder }.map { .job($0.id) }
        }
        if products {
            return outputs.compactMap { !service.isRunning ? .output($0.id) : nil }
                + filteredOrphans.compactMap { !service.isRunning ? .orphan($0) : nil }
        }
        var items: [SelectionItem] = originals.compactMap { !ui.protects($0.id) ? .job($0.id) : nil }
            + filteredStandalone.compactMap { !ui.protects(url: $0) ? .standalone($0) : nil }
        #if canImport(TestFlightKit)
        items.append(contentsOf: filteredTFItems.compactMap { !ui.protects(url: $0.fileURL) ? .tf($0.id) : nil })
        #endif
        return items
    }

    var body: some View {
        library
            .toolPage()
            .navigationTitle(editing ? "已选 \(selection.count) 项" : (isZIPLibrary ? "ZIP库" : (isPluginLibrary ? (isViewingPluginFolder ? (selectedPluginFolder ?? "默认插件库") : "文件夹") : (isSigningCenterEmbedded ? "签名中心" : "应用包"))))
            .navigationBarTitleDisplayMode(isZIPLibrary || isPluginLibrary || isSigningCenterEmbedded ? .inline : .large)
            .toolbar { libraryToolbar }
            .packageFilePresenter($presentation)
            .confirmationDialog("发现同名 IPA", isPresented: Binding(
                get: { duplicateImportName != nil },
                set: { if !$0 { resolveDuplicateImport(.skip) } }
            ), titleVisibility: .visible) {
                Button("覆盖原文件", role: .destructive) { resolveDuplicateImport(.replace) }
                Button("不覆盖，保留副本") { resolveDuplicateImport(.keepBoth) }
                Button("跳过导入", role: .cancel) { resolveDuplicateImport(.skip) }
            } message: {
                Text("已存在同名 IPA：\(duplicateImportName ?? "")。选择覆盖、保留副本或跳过。")
            }
            #if canImport(TestFlightKit)
            .sheet(item: $installingTFItem) { item in
                PackageInstallationView(
                    job: item.makeInstallJob(),
                    packageFileURL: item.fileURL,
                    packageIconURL: item.iconURL,
                    isTestFlight: true
                )
                .sheetNotice()
                .environmentObject(store)
                .environmentObject(store.downloads)
            }
            #endif
            .sheet(isPresented: $picking) {
                PackageDocumentPicker(
                    contentTypes: isZIPLibrary ? [.zip] : (isPluginLibrary ? [.data, .folder, .package] : [.data, .archive])
                ) { result in
                    switch result {
                    case .success(let urls):
                        importFiles(urls)
                    case .failure(let error):
                        importIssue = error.localizedDescription
                    }
                }
                .ignoresSafeArea()
            }
            .sheet(item: $pendingPluginFolderAssignment) { job in
                PluginFolderAssignmentSheet(job: job, folders: pluginFolderStore.folders) { folder in
                    do { try manager.setPluginFolder(folder, for: job.id) }
                    catch { store.errorMessage = error.localizedDescription }
                }
                .environmentObject(manager)
                .sheetNotice()
            }
            .sheet(item: $selectedZIPForPlugins) { job in
                ZIPPluginSelectionSheet(job: job, folders: pluginFolderStore.folders) { folder in
                    selectedPluginFolder = folder
                }
                .environmentObject(manager)
                .sheetNotice()
            }
            .sheet(isPresented: $showingPluginInjection) {
                PluginInjectionExtractionView(sources: pluginExtractionSources, sourceIPAURL: pluginExtractionSourceURL)
                    .environmentObject(manager)
                    .sheetNotice()
            }
            .sheet(isPresented: $showingSigningCertificates) {
                SigningCertificatesView()
                    .sheetNotice()
                    .environmentObject(store)
                    .environmentObject(store.downloads)
            }
            .sheet(item: $signingJob) { job in
                SigningSignView(job: job, sourceIPAURL: signingSourceURL)
                    .sheetNotice()
                    .environmentObject(store)
                    .environmentObject(store.downloads)
            }
            .actionConfirmation(
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                title: deleteTitle,
                message: deleteMessage,
                confirmTitle: deleteConfirmTitle
            ) {
                if let item = pendingDelete { executeDelete(item) }
                pendingDelete = nil
            }
            .actionConfirmation(
                isPresented: $confirmingBatchDelete,
                title: "删除 \(selection.count) 个文件？",
                message: isPluginLibrary || isZIPLibrary
                    ? "将删除所选文件及对应下载任务。"
                    : (products
                        ? "只删除所选产物和未关联文件，原始 IPA 和处理记录保留。"
                        : "将删除所选原始 IPA 及对应下载任务，解密产物和处理记录保留。"),
                confirmTitle: "删除所选"
            ) {
                executeBatchDelete()
            }
            .safeAreaInset(edge: .bottom) {
                if editing {
                    HStack(spacing: 0) {
                        let items = Set(selectableItems)
                        let all = !items.isEmpty && items.isSubset(of: selection)
                        Button(all ? "取消全选" : "全选") {
                            if all { selection.subtract(items) } else { selection.formUnion(items) }
                            UX.feedback()
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .disabled(items.isEmpty)

                        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 24)

                        Button("删除 (\(selection.count))", systemImage: "trash", role: .destructive) {
                            confirmingBatchDelete = true
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .fontWeight(.semibold)
                        .disabled(selection.isEmpty)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isPluginLibrary && !isViewingPluginFolder && !importing {
                    Menu {
                        Button {
                            pendingFolderRename = nil
                            folderNameInput = ""
                            showingFolderPrompt = true
                        } label: {
                            Label("新建文件夹", systemImage: "folder.badge.plus")
                        }
                    } label: {
                        Text("选择")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(UX.tint)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 13)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    }
                    .padding(.trailing, 20)
                    .padding(.bottom, 20)
                    .accessibilityIdentifier("packages.selection.folderMenu")
                } else if !selectableItems.isEmpty && !importing {
                    Button(editing ? "取消" : "选择") {
                        withAnimation(UX.motion(reduceMotion)) {
                            if editing {
                                editing = false
                                selection.removeAll()
                            } else {
                                editing = true
                                selection.removeAll()
                            }
                        }
                        UX.feedback()
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(UX.tint)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 13)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    .padding(.trailing, 20)
                    .padding(.bottom, editing ? 78 : 20)
                    .accessibilityIdentifier(editing ? "packages.selection.cancel" : "packages.selection.start")
                }
            }
            .compatibleOnChange(of: products) { _ in selection.removeAll() }
            .compatibleOnChange(of: term) { _ in
                guard !selection.isEmpty else { return }
                selection.formIntersection(Set(selectableItems))
            }
            .compatibleOnChange(of: sort) { _ in UX.feedback() }
            .task { await refreshFiles() }
            .task(id: pluginAssignmentPromptKey) {
                guard isPluginLibrary else { return }
                await manager.loaded()
                if let job = manager.jobs.first(where: { $0.status == .completed && ["download", "source"].contains($0.origin) && PackageKind(rawValue: $0.packageKind ?? "")?.isPlugin == true && $0.pluginFolderConfirmed == false }) {
                    pendingPluginFolderAssignment = job
                }
            }
            .task(id: completionKey) { await refreshFiles(); finishImports() }
            .task(id: ui.fileRevision) { await refreshFiles() }
            .compatibleOnChange(of: service.phase) { _ in Task { await refreshFiles() } }
            .compatibleOnChange(of: outputRevision) { _ in Task { await refreshFiles() } }
            .compatibleOnChange(of: scenePhase) { phase in if phase == .active { Task { await refreshFiles() } } }
            .refreshable { await refreshFiles() }
    }

    private var completionKey: [String] { manager.jobs.map { "\($0.id):\($0.status.rawValue)" } }
    private var pluginAssignmentPromptKey: [String] {
        manager.jobs.filter { $0.status == .completed && ["download", "source"].contains($0.origin) && PackageKind(rawValue: $0.packageKind ?? "")?.isPlugin == true && $0.pluginFolderConfirmed == false }.map { $0.id.uuidString }
    }

    private var outputRevision: [String] {
        records.records.map { "\($0.id):\($0.state.rawValue):\($0.outputName ?? ""):\($0.outputIdentity ?? "")" }
    }

    private var library: some View {
        List {
            if !isZIPLibrary && !isPluginLibrary { DecryptLiveSummary() }
            if importing || !importedIDs.isEmpty { importProgress }
            if let importIssue {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        InlineIssue(message: importIssue)
                        Spacer(minLength: 4)
                        Button {
                            withAnimation(UX.motion(reduceMotion)) {
                                self.importIssue = nil
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                                .frame(minWidth: 32, minHeight: 32)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭错误提示")
                    }
                }
            }
            if isZIPLibrary {
                zipLibrarySections
            } else if isPluginLibrary {
                pluginLibrarySections
            } else {
                if allEmpty && term.isEmpty {
                    Section {
                        VStack(spacing: 4) {
                            EmptyState(
                                title: "添加你的第一个 IPA",
                                message: "导入安装包，或在下载完成后到这里处理和管理。",
                                symbol: "shippingbox",
                                actionTitle: "导入 IPA"
                            ) { picking = true }
                            Button("前往下载") { store.selectTab(.downloads) }
                                .font(.subheadline.weight(.medium))
                                .buttonStyle(.borderless)
                                .frame(minHeight: 44)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("点击应用查看详情，向左滑动可快速安装或签名。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text("未加密的 IPA 可直接签名；已加密的 IPA 需解密成功后才显示签名入口。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    
                    Section {
                        SearchInput(text: $term, placeholder: "搜索名称、版本或 Bundle ID", capsule: true)
                        categoryPicker
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    
                    if products { productSections } else { originalSections }
                }
            }
        }
    }

    @ViewBuilder private var zipLibrarySections: some View {
        Section {
            SearchInput(text: $term, placeholder: "搜索 ZIP 名称", capsule: true)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

        if filteredZips.isEmpty {
            Section {
                EmptyState(
                    title: term.isEmpty ? "ZIP库还是空的" : "没有匹配的 ZIP",
                    message: term.isEmpty ? "导入 ZIP 压缩包；需要提取插件时可打开清单并勾选要导入的项目。" : "试试换个关键词，或清除搜索条件。",
                    symbol: "doc.zipper",
                    actionTitle: term.isEmpty ? "导入 ZIP" : "清除搜索"
                ) {
                    if term.isEmpty { picking = true } else { term = "" }
                }
            }
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(filteredZips, id: \.id) { job in
                    zipRow(job)
                }
            } footer: {
                Text("打开 ZIP 可查看插件清单并选择性导入；原 ZIP 始终保留在 ZIP 库。")
            }
        }
    }

    @ViewBuilder private var pluginLibrarySections: some View {
        Section {
            Button {
                pluginExtractionSourceURL = nil
                showingPluginInjection = true
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("插件提取").font(.body.weight(.medium))
                        Text("从 IPA / DEB 选择安装包，扫描并提取需要的插件")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "puzzlepiece.extension").foregroundStyle(UX.tint)
                }
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(Color.clear)

        Section {
            SearchInput(text: $term, placeholder: "搜索插件名称", capsule: true)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

        Group {
            if !isViewingPluginFolder {
                Section("文件夹") {
                    Button {
                        selectedPluginFolder = nil
                        isViewingPluginFolder = true
                    } label: {
                        pluginFolderSummaryRow(title: "默认插件库", folder: nil)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("新建文件夹", systemImage: "folder.badge.plus") {
                            pendingFolderRename = nil
                            folderNameInput = ""
                            showingFolderPrompt = true
                        }
                    }
                    ForEach(pluginFolderStore.folders, id: \.self) { folder in
                        Button {
                            selectedPluginFolder = folder
                            isViewingPluginFolder = true
                        } label: {
                            pluginFolderSummaryRow(title: folder, folder: folder)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("重命名文件夹", systemImage: "pencil") {
                                pendingFolderRename = folder
                                folderNameInput = folder
                                showingFolderPrompt = true
                            }
                            Button("删除文件夹", systemImage: "trash", role: .destructive) {
                                pluginFolderStore.remove(folder)
                                for job in pluginJobs where job.pluginFolder == folder {
                                    try? manager.setPluginFolder(nil, for: job.id)
                                }
                            }
                        }
                    }
                }
            } else {
                Section {
                    SearchInput(text: $term, placeholder: "搜索插件名称", capsule: true)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                if filteredPlugins.filter({ $0.pluginFolder == selectedPluginFolder }).isEmpty {
                    Section {
                        EmptyState(
                            title: term.isEmpty ? "插件库还是空的" : "没有匹配的插件",
                            message: term.isEmpty ? "导入 dylib、framework 或 so 插件；DEB 请在上方插件提取中扫描并提取。" : "试试换个关键词，或清除搜索条件。",
                            symbol: "puzzlepiece.extension",
                            actionTitle: term.isEmpty ? "导入插件" : "清除搜索"
                        ) {
                            if term.isEmpty { picking = true } else { term = "" }
                        }
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(filteredPlugins.filter { $0.pluginFolder == selectedPluginFolder }, id: \.id) { job in
                            pluginRow(job)
                        }
                    } footer: {
                        Text("插件按文件夹归类；默认库和自建文件夹均可用于管理。dylib / framework / so 可在签名时选择，deb 暂不支持直接注入。")
                    }
                }
            }
        }
        .sheet(isPresented: $showingFolderPrompt) {
            NavigationStack {
                Form {
                    Section("文件夹名称") {
                        TextField("请输入文件夹名称", text: $folderNameInput)
                            .padding(.vertical, 8)
                    }
                    Section {
                        Text("名称不能为空；重命名后，原文件夹中的插件会一起移动到新名称下。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle(pendingFolderRename == nil ? "新建插件文件夹" : "重命名插件文件夹")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            showingFolderPrompt = false
                            pendingFolderRename = nil
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            let value = folderNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !value.isEmpty else { return }
                            if let old = pendingFolderRename {
                                pluginFolderStore.rename(old, to: value)
                                for job in pluginJobs where job.pluginFolder == old {
                                    try? manager.setPluginFolder(value, for: job.id)
                                }
                                selectedPluginFolder = value
                            } else {
                                pluginFolderStore.add(value)
                            }
                            showingFolderPrompt = false
                            pendingFolderRename = nil
                        }
                        .disabled(folderNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.height(320)])
            .presentationDragIndicator(.visible)
        }

        if filteredPlugins.filter({ $0.pluginFolder == selectedPluginFolder }).isEmpty {
            Section {
                EmptyState(
                    title: term.isEmpty ? "插件库还是空的" : "没有匹配的插件",
                    message: term.isEmpty ? "导入 dylib、framework 或 so 插件；DEB 请在上方插件提取中扫描并提取。" : "试试换个关键词，或清除搜索条件。",
                    symbol: "puzzlepiece.extension",
                    actionTitle: term.isEmpty ? "导入插件" : "清除搜索"
                ) {
                    if term.isEmpty { picking = true } else { term = "" }
                }
            }
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(filteredPlugins.filter { $0.pluginFolder == selectedPluginFolder }, id: \.id) { job in
                    pluginRow(job)
                }
            } footer: {
                Text("插件按文件夹归类；默认库和自建文件夹均可用于管理。dylib / framework / so 可在签名时选择，deb 暂不支持直接注入。")
            }
        }
    }

    @ViewBuilder private var categoryPicker: some View {
        let originalLabel = AppText.text("原始 IPA（\(originalCount)）")
        let outputLabel = AppText.text("已解密（\(outputCount)）")
        if typeSize.isAccessibilitySize {
            Picker("应用包分类", selection: $products) {
                Text(verbatim: originalLabel).tag(false)
                Text(verbatim: outputLabel).tag(true)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("应用包分类")
        } else {
            Picker("应用包分类", selection: $products) {
                Text(verbatim: originalLabel).tag(false)
                Text(verbatim: outputLabel).tag(true)
            }.pickerStyle(.segmented).labelsHidden()
        }
    }

    private var importProgress: some View {
        Section {
            HStack(spacing: 10) {
                ProgressView()
                if importTotal > 1 {
                    Text("正在添加安装包（\(min(importProcessed, importTotal))/\(importTotal)）…")
                        .monospacedDigit()
                } else {
                    Text("正在添加安装包…")
                }
            }
            ForEach(importFailures) { job in
                Text(verbatim: job.error ?? AppText.text("安装包未能添加"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
        if isPluginLibrary && isViewingPluginFolder {
            ToolbarItem(placement: .compatibleTopBarLeading) {
                Button("文件夹", systemImage: "chevron.left") {
                    withAnimation(UX.motion(reduceMotion)) {
                        editing = false
                        selection.removeAll()
                        isViewingPluginFolder = false
                    }
                }
            }
        }
        ToolbarItemGroup(placement: .compatibleTopBarTrailing) {
            if !editing {
                Button("导入", systemImage: "plus") { picking = true }
                    .disabled(importing)
                    .accessibilityIdentifier("packages.choose")
                moreMenu
            }
        }
    }

    private var sortSubtitle: String {
        switch sort {
        case 1: return AppText.text("名称")
        case 2: return AppText.text("大小")
        default: return AppText.text("添加时间")
        }
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button { ui.push(.history) } label: {
                    Label(
                        records.records.isEmpty
                            ? AppText.text("处理记录")
                            : AppText.text("处理记录（\(records.records.count)）"),
                        systemImage: "clock"
                    )
                }
                Button { ui.push(.options) } label: {
                    Label("处理选项", systemImage: "slider.horizontal.3")
                }
                Button { ui.push(.help) } label: {
                    Label("使用说明与兼容性", systemImage: "questionmark.circle")
                }
            }

            Section {
                Menu {
                    Picker("排序", selection: $sort) {
                        Text("添加时间").tag(0)
                        Text("名称").tag(1)
                        Text("大小").tag(2)
                    }
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                    Text(verbatim: sortSubtitle)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("更多操作")
    }

    private func finishImports() {
        let existingIDs = Set(manager.jobs.map(\.id))
        importedIDs.formIntersection(existingIDs)
        var finished = Set<UUID>()
        for job in manager.jobs {
            guard importedIDs.contains(job.id) else { continue }
            if job.status == .completed {
                if isPluginLibrary,
                   let url = manager.fileURL(job),
                   ["dylib", "framework", "so", "bundle"].contains(url.pathExtension.lowercased()) {
                    // 以已完成导入的实际文件扩展名登记，避免 packageKind 未及时更新时插件未加入签名可选列表。
                    var ids = managedPluginIDs
                    ids.insert(job.id)
                    saveManagedPluginIDs(ids)
                }
                importSucceeded += 1
                finished.insert(job.id)
            } else if job.status == .failed {
                importIssue = (importIssue.map { $0 + "\n" } ?? "") + (job.error ?? AppText.text("安装包未能添加"))
                finished.insert(job.id)
            }
        }
        importedIDs.subtract(finished)
        if !importing && importedIDs.isEmpty && importTotal > 0 {
            let succeeded = importSucceeded
            importTotal = 0
            importProcessed = 0
            importSucceeded = 0
            if succeeded > 0 {
                let message: String
                if isPluginLibrary {
                    message = "添加成功"
                } else if isZIPLibrary {
                    message = "添加成功"
                } else {
                    message = "添加成功"
                }
                store.infoMessage = AppText.text(message)
            }
        }
    }

    private enum UnifiedOriginalEntry: Identifiable {
        case job(DownloadJob)
        #if canImport(TestFlightKit)
        case tf(TFProductItem)
        #endif

        var id: String {
            switch self {
            case .job(let job): return "job:" + job.id.uuidString
            #if canImport(TestFlightKit)
            case .tf(let item): return "tf:" + item.id
            #endif
            }
        }

        var sortName: String {
            switch self {
            case .job(let job): return job.app.name
            #if canImport(TestFlightKit)
            case .tf(let item): return item.displayName
            #endif
            }
        }

        var sortSize: Int64 {
            switch self {
            case .job(let job): return job.app.size
            #if canImport(TestFlightKit)
            case .tf(let item): return item.fileSize
            #endif
            }
        }

        var sortDate: Date {
            switch self {
            case .job(let job): return job.createdAt
            #if canImport(TestFlightKit)
            case .tf(let item): return item.modifiedAt
            #endif
            }
        }
    }

    @ViewBuilder private var originalSections: some View {
        let currentOriginals = originals
        let currentStandalone = filteredStandalone
        #if canImport(TestFlightKit)
        let tfItems = filteredTFItems
        #endif
        let unifiedOriginals: [UnifiedOriginalEntry] = {
            var entries: [UnifiedOriginalEntry] = currentOriginals.map { .job($0) }
            #if canImport(TestFlightKit)
            entries.append(contentsOf: tfItems.map { .tf($0) })
            #endif
            entries.sort { lhs, rhs in
                if sort == 1 { return lhs.sortName.localizedStandardCompare(rhs.sortName) == .orderedAscending }
                if sort == 2 { return lhs.sortSize > rhs.sortSize }
                return lhs.sortDate > rhs.sortDate
            }
            return entries
        }()
        if unifiedOriginals.isEmpty && currentStandalone.isEmpty {
            Section {
                if term.isEmpty {
                    EmptyState(
                        title: "还没有原始 IPA",
                        message: "点右上角导入安装包，或从下载页获取应用。",
                        symbol: "shippingbox",
                        actionTitle: "导入 IPA"
                    ) { picking = true }
                } else {
                    EmptyState(
                        title: "没有匹配的应用包",
                        message: "试试换个关键词，或清除搜索条件。",
                        symbol: "magnifyingglass",
                        actionTitle: "清除搜索"
                    ) { term = "" }
                }
            }.listRowBackground(Color.clear)
        } else {
            if !unifiedOriginals.isEmpty {
                Section {
                    ForEach(unifiedOriginals) { entry in
                        switch entry {
                        case .job(let job):
                            originalJobRow(job)
                        #if canImport(TestFlightKit)
                        case .tf(let item):
                            tfProductRow(item)
                        #endif
                        }
                    }
                } footer: {
                    if currentStandalone.isEmpty {
                        Text("原始 IPA 是处理来源，可能已加密，也可能本来就未加密。")
                    }
                }
            }
            if !currentStandalone.isEmpty {
                Section {
                    ForEach(currentStandalone, id: \.self) { url in
                        standaloneRow(url)
                    }
                } header: {
                    if !unifiedOriginals.isEmpty { Text("本地文件") }
                } footer: {
                    Text("原始 IPA 是处理来源，可能已加密，也可能本来就未加密。")
                }
            }

        }
    }

    #if canImport(TestFlightKit)
    private func tfProductRow(_ item: TFProductItem) -> some View {
        let result = ui.attempts(url: item.fileURL).first
        let hasOutput = result.flatMap { ui.currentOutput($0) } != nil
        let status = PackageStage.sourceSummary(
            checking: ui.detecting.contains(item.fileURL),
            detection: ui.detections[item.fileURL],
            latest: result,
            hasOutput: hasOutput
        )
        let sizeText = item.fileSize > 0 ? item.fileSize.byteLabel : ""
        let metadata = [item.versionBuildLabel, sizeText].filter { !$0.isEmpty }.joined(separator: " │ ")
        let row = PackageLibraryRow(
            name: item.displayName,
            icon: item.iconURL,
            metadata: metadata,
            status: status.text,
            symbol: status.symbol,
            color: status.color,
            compact: isSigningCenterEmbedded,
            isTestFlight: true,
            platform: item.nonPhonePlatformBadge
        )

        return selectableRow(.tf(item.id), disabled: ui.protects(url: item.fileURL), content: { row }) {
            packageNavRow(route: .file(item.fileURL)) { row }
                .accessibilityIdentifier("packages.tf." + item.id)
                .revealActions(
                    id: "pkg.tf." + item.id,
                    enabled: !ui.protects(url: item.fileURL),
                    restored: tfProducts.recentlyRestoredBundleIDs.contains(item.id),
                    [
                        .delete(fills: true) {
                            guard !ui.protects(url: item.fileURL) else {
                                store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
                                return
                            }
                            do {
                                try store.removeTFProductWithUndo(item, fromPackages: true)
                            } catch {
                                store.errorMessage = error.localizedDescription
                            }
                        },
                        RevealAction(title: "分享", systemImage: "square.and.arrow.up", tint: .blue, role: nil) {
                            exportFile(item.fileURL, suggestedName: item.fileURL.lastPathComponent, kind: .share)
                        }
                    ]
                )
                .contextMenu {
                    if item.canInstallOnCurrentDevice {
                        Button("安装", systemImage: "square.and.arrow.down") {
                            installingTFItem = item
                        }
                    }
                    if let output = result, DecryptOutcomeStyle(output) == .success, ui.currentOutput(output) != nil {
                        Button("查看解密结果", systemImage: "checkmark.circle") { ui.navigate(.record(output.id)) }
                        Button("重新解密", systemImage: "arrow.clockwise") { ui.requestStart(url: item.fileURL) }
                    } else if ui.detections[item.fileURL]?.state != .plain {
                        Button("解密 IPA", systemImage: "lock.open") { ui.requestStart(url: item.fileURL) }
                    }
                    Button("保存原始 IPA", systemImage: "folder") { exportFile(item.fileURL, suggestedName: item.fileURL.lastPathComponent, kind: .save) }
                    Button("分享原始 IPA", systemImage: "square.and.arrow.up") { exportFile(item.fileURL, suggestedName: item.fileURL.lastPathComponent, kind: .share) }
                    Button("重新检查", systemImage: "arrow.triangle.2.circlepath") { Task { await ui.detect(item.fileURL, force: true) } }
                    Button("删除原始 IPA", systemImage: "trash", role: .destructive) { requestDeleteTFProduct(item) }
                        .disabled(ui.protects(url: item.fileURL))
                }
        }
    }

    private func requestDeleteTFProduct(_ item: TFProductItem) {
        guard !ui.protects(url: item.fileURL) else {
            store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
            return
        }
        pendingDelete = .tfProduct(item)
    }
    #endif

    private func packageNavRow<Content: View>(route: PackageRoute, @ViewBuilder content: () -> Content) -> some View {
        Button {
            ui.push(route)
        } label: {
            HStack(spacing: 10) {
                content()
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RevealRowButtonStyle())
        .listRowInsets(isSigningCenterEmbedded ? EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16) : nil)
    }

    /// 不可点的普通行（插件 / zip）：非 IPA 没有详情页，只展示，不提供跳转。
    @ViewBuilder private func plainPackageRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            content()
        }
        .contentShape(Rectangle())
        .listRowInsets(isPluginLibrary ? EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16) : nil)
    }

    @ViewBuilder private func selectableRow<Content: View, Active: View>(
        _ item: SelectionItem,
        disabled: Bool,
        @ViewBuilder content: () -> Content,
        @ViewBuilder active: () -> Active
    ) -> some View {
        if editing {
            let selected = selection.contains(item)
            Button {
                if !selection.insert(item).inserted { selection.remove(item) }
                UX.feedback()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .compatibleSymbolReplacement()
                    content()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .disabled(disabled)
        } else {
            active()
        }
    }

    @ViewBuilder
    private func originalJobRow(_ job: DownloadJob) -> some View {
        if let url = manager.fileURL(job) {
            let result = ui.attempts(url: url, jobID: job.id).first
            let hasOutput = result.flatMap { ui.currentOutput($0) } != nil
            let status = PackageStage.sourceListStatus(
                checking: ui.detecting.contains(url),
                detection: ui.detections[url],
                latest: result,
                hasOutput: hasOutput
            )
            let isIPA = url.pathExtension.lowercased() == "ipa"
            let metadataParts = isIPA
                ? [job.conciseVersionLabel, job.app.bundleID]
                : [job.conciseVersionLabel, job.app.size > 0 ? job.app.size.byteLabel : "", job.app.bundleID]
            let metadata = metadataParts.filter { !$0.isEmpty }.joined(separator: " │ ")
            let sourceFilename = job.originalFilename ?? job.sourceURL?.lastPathComponent ?? url.lastPathComponent
            let originalFilename = sourceFilename.lowercased().hasSuffix(".ipa") ? sourceFilename : sourceFilename + ".ipa"
            let rowName = PackageStage.displayName(job.app.name)
            let encryptionInfo: (badge: String, tint: Color) = {
                switch ui.detections[url]?.state {
                case .encrypted:
                    return ("已加密", .orange)
                case .plain:
                    return ("未加密", .green)
                case .unknown:
                    return ("未知", .secondary)
                case nil:
                    return (ui.detecting.contains(url) ? "检测中" : "未检查", .secondary)
                }
            }()
            let row = PackageLibraryRow(
                name: rowName,
                icon: manager.packageIconURL(job) ?? job.app.iconURL,
                metadata: metadata,
                status: status.text,
                filename: originalFilename,
                symbol: status.symbol,
                color: status.color,
                compact: isSigningCenterEmbedded,
                badge: isIPA ? encryptionInfo.badge : nil,
                badgeTint: encryptionInfo.tint,
                ipaProjectStyle: isIPA
            )
            let jobActions: [RevealAction] = {
                var actions: [RevealAction] = [
                    .delete(fills: true) { swipeDeleteOriginalJob(job) },
                    RevealAction(title: "分享", systemImage: "square.and.arrow.up", tint: .blue, role: nil) {
                        exportFile(url, suggestedName: originalFilename, kind: .share)
                    }
                ]
                if ui.detections[url]?.state != .encrypted {
                    actions.append(RevealAction(title: "安装", systemImage: "square.and.arrow.down", tint: .green, role: nil) {
                        installStandaloneIPA(url)
                    })
                }
                if (ui.detections[url]?.state == .plain || ui.detections[url]?.state == .unknown) {
                    actions.append(RevealAction(title: "签名", systemImage: "ipazs.signature", tint: .purple, role: nil) {
                        signingSourceURL = url
                        signingJob = job
                        UX.feedback()
                    })
                } else if let output = result,
                          DecryptOutcomeStyle(output) == .success,
                          let decryptedURL = ui.currentOutput(output) {
                    actions.append(RevealAction(title: "签名", systemImage: "ipazs.signature", tint: .purple, role: nil) {
                        signingSourceURL = decryptedURL
                        signingJob = job
                        UX.feedback()
                    })
                }
                return actions
            }()
            selectableRow(.job(job.id), disabled: ui.protects(job.id), content: { row }) {
                packageNavRow(route: .source(job.id)) { row }
                    .revealActions(
                        id: "pkg.job." + job.id.uuidString,
                        enabled: !ui.protects(job.id) && !swipingDeleteJobs.contains(job.id),
                        restored: manager.recentlyRestoredIDs.contains(job.id),
                        jobActions
                    )
                    .contextMenu {
                        if ui.detections[url]?.state != .encrypted {
                            if installingStandalone == url {
                                ProgressView()
                            } else {
                                Button("安装", systemImage: "square.and.arrow.down") { installStandaloneIPA(url) }
                            }
                        }
                        if let active = result, active.id == service.activeRecordID, service.isRunning {
                            Button("查看解密进度", systemImage: "circle.dotted") { ui.navigate(.record(active.id)) }
                        } else if let output = result, DecryptOutcomeStyle(output) == .success, ui.currentOutput(output) != nil {
                            Button("查看解密结果", systemImage: "checkmark.circle") { ui.navigate(.record(output.id)) }
                            Button("重新解密", systemImage: "arrow.clockwise") { ui.requestStart(url: url, job: job) }
                        } else if ui.detections[url]?.state != .plain {
                            Button("解密 IPA", systemImage: "lock.open") { ui.requestStart(url: url, job: job) }
                        }
                        if (ui.detections[url]?.state == .plain || ui.detections[url]?.state == .unknown) {
                            Button {
                                signingSourceURL = url
                                signingJob = job
                                UX.feedback()
                            } label: {
                                SigningActionLabel()
                            }
                        } else if let output = result,
                                  DecryptOutcomeStyle(output) == .success,
                                  let decryptedURL = ui.currentOutput(output) {
                            Button {
                                signingSourceURL = decryptedURL
                                signingJob = job
                                UX.feedback()
                            } label: {
                                SigningActionLabel()
                            }
                        }
                        Button("保存原始 IPA", systemImage: "folder") { exportFile(url, suggestedName: originalFilename, kind: .save) }
                        Button("分享原始 IPA", systemImage: "square.and.arrow.up") { exportFile(url, suggestedName: originalFilename, kind: .share) }
                        Button("重新检查", systemImage: "arrow.triangle.2.circlepath") { Task { await ui.detect(url, force: true) } }
                        Button("删除原始 IPA", systemImage: "trash", role: .destructive) { requestDeleteOriginalJob(job) }
                            .disabled(ui.protects(job.id))
                    }
            }
        }
    }

    /// 分组标题行：点击展开/收起，带数量与箭头。
    @ViewBuilder private func groupToggleRow(expanded: Binding<Bool>, count: Int, title: String, symbol: String) -> some View {
        Button {
            expanded.wrappedValue.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                Text(title).font(.headline)
                Spacer()
                Text("\(count) 个")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Image(systemName: expanded.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func pluginFolderSummaryRow(title: String, folder: String?) -> some View {
        let items = pluginJobs.filter { $0.pluginFolder == folder }
        let totalBytes = items.reduce(Int64(0)) { $0 + max(0, $1.app.size) }
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.title2)
                .foregroundStyle(UX.tint)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium))
                Text("含 \(items.count) 个动态库 · \(totalBytes.byteLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 5)
    }

    /// 插件库行：dylib / deb 插件，只做查看、分享、删除，不走解密。
    @ViewBuilder
    private func pluginRow(_ job: DownloadJob) -> some View {
        let kind = kind(of: job)
        if let url = manager.fileURL(job) {
            let sizeText = job.app.size > 0 ? job.app.size.byteLabel : ""
            let ext = url.pathExtension.lowercased()
            let metadata = [job.conciseVersionLabel, sizeText, ext.isEmpty ? "" : ext.uppercased()]
                .filter { !$0.isEmpty }.joined(separator: " │ ")
            let archiveFilename = job.originalFilename ?? (PackageStage.displayName(job.app.name) + ".\(ext)")
            let rowName = PackageStage.displayName((archiveFilename as NSString).deletingPathExtension)
            let row = PackageLibraryRow(
                name: rowName,
                icon: manager.packageIconURL(job) ?? job.app.iconURL,
                metadata: metadata,
                status: kind.label,
                filename: archiveFilename,
                symbol: kind == .dylib ? "puzzlepiece" : "doc.zipper",
                color: .purple,
                compact: isPluginLibrary,
                pluginLibraryStyle: isPluginLibrary
            )
            selectableRow(.job(job.id), disabled: ui.protects(job.id), content: { row }) {
                plainPackageRow { row }
            }
                .revealActions(
                    id: "pkg.plugin." + job.id.uuidString,
                    enabled: !ui.protects(job.id) && !swipingDeleteJobs.contains(job.id),
                    restored: manager.recentlyRestoredIDs.contains(job.id),
                    [
                        .delete(fills: true) { swipeDeleteOriginalJob(job) },
                        RevealAction(title: "分享", systemImage: "square.and.arrow.up", tint: .blue, role: nil) {
                            exportFile(url, suggestedName: archiveFilename, kind: .share)
                        }
                    ]
                )
                .contextMenu {
                    Button("选择保存文件夹", systemImage: "folder.badge.gearshape") { pendingPluginFolderAssignment = job }
                    Button("保存插件", systemImage: "folder") {
                        exportFile(url, suggestedName: archiveFilename, kind: .save)
                    }
                    Button("分享插件", systemImage: "square.and.arrow.up") {
                        exportFile(url, suggestedName: archiveFilename, kind: .share)
                    }
                    Button("删除插件", systemImage: "trash", role: .destructive) { requestDeleteOriginalJob(job) }
                        .disabled(ui.protects(job.id))
                }
        }
    }

    /// ZIP 库行：点击查看插件清单，选择性导入；原 ZIP 不会被删除。
    @ViewBuilder
    private func zipRow(_ job: DownloadJob) -> some View {
        let kind = kind(of: job)
        if let url = manager.fileURL(job) {
            let sizeText = job.app.size > 0 ? job.app.size.byteLabel : ""
            let formatText = url.pathExtension.isEmpty ? "ZIP" : url.pathExtension.uppercased()
            let metadata = [sizeText, formatText].filter { !$0.isEmpty }.joined(separator: " │ ")
            let archiveFilename = job.originalFilename ?? (PackageStage.displayName(job.app.name) + ".zip")
            let rowName = PackageStage.displayName((archiveFilename as NSString).deletingPathExtension)
            let row = PackageLibraryRow(
                name: rowName,
                icon: manager.packageIconURL(job) ?? job.app.iconURL,
                metadata: metadata,
                status: kind.label,
                filename: archiveFilename,
                symbol: "doc.zipper",
                color: .teal,
                compact: isZIPLibrary,
                pluginLibraryStyle: isZIPLibrary
            )
            selectableRow(.job(job.id), disabled: ui.protects(job.id), content: { row }) {
                Button { selectedZIPForPlugins = job } label: { row }
                    .buttonStyle(.plain)
                    .listRowInsets(isZIPLibrary ? EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16) : nil)
            }
                .revealActions(
                    id: "pkg.zip." + job.id.uuidString,
                    enabled: !ui.protects(job.id) && !swipingDeleteJobs.contains(job.id),
                    restored: manager.recentlyRestoredIDs.contains(job.id),
                    [
                        .delete(fills: true) { swipeDeleteOriginalJob(job) },
                        RevealAction(title: "分享", systemImage: "square.and.arrow.up", tint: .blue, role: nil) {
                            exportFile(url, suggestedName: archiveFilename, kind: .share)
                        }
                    ]
                )
                .contextMenu {
                    Button("查看插件清单并解压", systemImage: "list.bullet.rectangle") { selectedZIPForPlugins = job }
                        .disabled(ui.protects(job.id))
                    Button("保存压缩包", systemImage: "folder") {
                        exportFile(url, suggestedName: archiveFilename, kind: .save)
                    }
                    Button("分享压缩包", systemImage: "square.and.arrow.up") {
                        exportFile(url, suggestedName: archiveFilename, kind: .share)
                    }
                    Button("删除压缩包", systemImage: "trash", role: .destructive) { requestDeleteOriginalJob(job) }
                        .disabled(ui.protects(job.id))
                }
        }
    }

    /// 本地独立 IPA 一键安装：inspect 出元信息后起本地 manifest 服务，把安装链接交给系统。
    private func installStandaloneIPA(_ url: URL) {
        installingStandalone = url
        Task { @MainActor in
            do {
                let app = try await Task.detached(priority: .utility) {
                    try PackageService.inspect(url, preferInfoPlistName: true)
                }.value
                let job = DownloadJob(app: StoreApp(
                    id: app.id, name: app.name, bundleID: app.bundleID, version: app.version
                ), status: .completed)
                let link = try await store.installation.automaticInstallURL(job: job, file: url)
                try Task.checkCancellation()
                installingStandalone = nil
                store.infoMessage = AppText.text("安装已发起")
                openURL(link)
            } catch {
                installingStandalone = nil
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func standaloneRow(_ url: URL) -> some View {
        let meta = ui.localMetadata[url]
        let displayName = PackageStage.displayName(meta?.name ?? url.deletingPathExtension().lastPathComponent)
        let result = ui.attempts(url: url).first
        let hasOutput = result.flatMap { ui.currentOutput($0) } != nil
        let status = PackageStage.sourceListStatus(
            checking: ui.detecting.contains(url),
            detection: ui.detections[url],
            latest: result,
            hasOutput: hasOutput
        )
        let version = (meta?.version ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = meta?.bytes ?? 0
        let sizeText = bytes > 0 ? bytes.byteLabel : ""
        let metadata = [version.isEmpty ? "" : "v\(version)", sizeText, meta?.bundleID ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " │ ")
        let sourceFilename = url.lastPathComponent
        let originalFilename = sourceFilename.lowercased().hasSuffix(".ipa") ? sourceFilename : sourceFilename + ".ipa"
        let row = PackageLibraryRow(
            name: displayName,
            icon: meta?.iconURL,
            metadata: metadata,
            status: status.text,
            filename: originalFilename,
            symbol: status.symbol,
            color: status.color,
            compact: isSigningCenterEmbedded
        )

        let swipeActions: [RevealAction] = {
            var actions: [RevealAction] = [
                .delete(fills: true) { swipeDeleteStandaloneFile(url) },
                RevealAction(title: "分享", systemImage: "square.and.arrow.up", tint: .blue, role: nil) {
                    exportFile(url, suggestedName: originalFilename, kind: .share)
                }
            ]
            if url.pathExtension.lowercased() == "ipa" {
                actions.append(RevealAction(title: "安装", systemImage: "square.and.arrow.down", tint: .green, role: nil) {
                    installStandaloneIPA(url)
                })
            }
            return actions
        }()

        return selectableRow(.standalone(url), disabled: ui.protects(url: url), content: { row }) {
            packageNavRow(route: .file(url)) { row }
                .revealActions(
                    id: "pkg.file." + PackageOutputPolicy.canonicalPath(url),
                    enabled: !ui.protects(url: url),
                    restored: packageRemovals.recentlyRestoredPaths.contains(PackageOutputPolicy.canonicalPath(url)),
                    swipeActions
                )
                .contextMenu {
                    if url.pathExtension.lowercased() == "ipa" {
                        if installingStandalone == url {
                            ProgressView()
                        } else {
                            Button("安装", systemImage: "square.and.arrow.down") { installStandaloneIPA(url) }
                        }
                    }
                    if let output = result, DecryptOutcomeStyle(output) == .success, ui.currentOutput(output) != nil {
                        Button("查看解密结果", systemImage: "checkmark.circle") { ui.navigate(.record(output.id)) }
                        Button("重新解密", systemImage: "arrow.clockwise") { ui.requestStart(url: url) }
                    } else if ui.detections[url]?.state != .plain {
                        Button("解密 IPA", systemImage: "lock.open") { ui.requestStart(url: url) }
                    }
                    Button("保存原始 IPA", systemImage: "folder") { exportFile(url, suggestedName: originalFilename, kind: .save) }
                    Button("分享原始 IPA", systemImage: "square.and.arrow.up") { exportFile(url, suggestedName: originalFilename, kind: .share) }
                    Button("重新检查", systemImage: "arrow.triangle.2.circlepath") { Task { await ui.detect(url, force: true) } }
                    Button("删除文件", systemImage: "trash", role: .destructive) { requestDeleteStandaloneFile(url) }
                        .disabled(ui.protects(url: url))
                }
        }
    }

    @ViewBuilder private var productSections: some View {
        let currentOutputs = outputs
        let currentOrphans = filteredOrphans
        let partitioned: (verified: [DecryptRecord], review: [DecryptRecord]) = {
            var verified: [DecryptRecord] = []
            var review: [DecryptRecord] = []
            for record in currentOutputs {
                if DecryptOutcomeStyle(record) == .success { verified.append(record) }
                else { review.append(record) }
            }
            return (verified, review)
        }()
        let verified = partitioned.verified
        let review = partitioned.review
        if verified.isEmpty && review.isEmpty && currentOrphans.isEmpty {
            Section {
                if term.isEmpty {
                    EmptyState(
                        title: "还没有解密产物",
                        message: "在「原始 IPA」中选择应用发起解密，完成后产物会出现在这里。",
                        symbol: "lock.open",
                        actionTitle: "查看原始 IPA"
                    ) { products = false }
                } else {
                    EmptyState(
                        title: "没有匹配的应用包",
                        message: "试试换个关键词，或清除搜索条件。",
                        symbol: "magnifyingglass",
                        actionTitle: "清除搜索"
                    ) { term = "" }
                }
            }.listRowBackground(Color.clear)
        } else {
            if !verified.isEmpty {
                Section("校验通过") {
                    ForEach(verified) { record in productRow(record) }
                }
            }
            if !review.isEmpty {
                Section("需要检查") {
                    ForEach(review) { record in productRow(record) }
                }
            }
            if !currentOrphans.isEmpty {
                Section {
                    ForEach(currentOrphans, id: \.self) { url in
                        let row = PackageLibraryRow(
                            name: url.deletingPathExtension().lastPathComponent,
                            icon: nil,
                            metadata: AppText.text("缺少处理记录"),
                            status: AppText.text("尚未确认校验结果"),
                            symbol: "questionmark.circle",
                            compact: isSigningCenterEmbedded
                        )
                        selectableRow(.orphan(url), disabled: service.isRunning, content: { row }) {
                            packageNavRow(route: .unlinked(url)) { row }
                                .revealActions(
                                    id: "pkg.orphan." + url.lastPathComponent,
                                    enabled: !service.isRunning,
                                    restored: packageRemovals.recentlyRestoredPaths.contains(PackageOutputPolicy.canonicalPath(url)),
                                    [
                                        .delete(fills: true) { swipeDeleteUnlinkedFile(url) },
                                        RevealAction(title: "分享", systemImage: "square.and.arrow.up", tint: .blue, role: nil) {
                                            exportFile(url, suggestedName: url.lastPathComponent, kind: .share)
                                        }
                                    ]
                                )
                                .contextMenu {
                                    Button("保存未验证的 IPA…", systemImage: "folder") { exportFile(url, suggestedName: url.lastPathComponent, kind: .save) }
                                    Button("分享未验证的 IPA…", systemImage: "square.and.arrow.up") { exportFile(url, suggestedName: url.lastPathComponent, kind: .share) }
                                    Button("删除文件", systemImage: "trash", role: .destructive) { pendingDelete = .unlinkedFile(url) }
                                        .disabled(service.isRunning)
                                }
                        }
                    }
                } header: { Text("未关联文件") } footer: { Text("记录移除后文件仍会保留，不能据此确认过去的解密和校验结果。") }
            }
        }
    }

    private func productRow(_ record: DecryptRecord) -> some View {
        let style = DecryptOutcomeStyle(record)
        let job = ui.job(for: record, manager: manager)
        let source = ui.source(for: record, manager: manager)
        #if canImport(TestFlightKit)
        let tfItem = source.flatMap { tfProducts.item(forFile: $0) }
        let resolvedName = job?.app.name ?? tfItem?.displayName ?? record.appName
        let isTF = record.isTestFlight == true || tfItem != nil || source?.path.contains("/TestFlight/") == true
        let tfVersionLabel = tfItem?.versionBuildLabel ?? ""
        #else
        let resolvedName = job?.app.name ?? record.appName
        let isTF = record.isTestFlight == true
        let tfVersionLabel = ""
        #endif
        let cleanName = PackageStage.displayName(resolvedName)
        let rawVersion = (record.version ?? job?.app.version ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let versionLabel = !tfVersionLabel.isEmpty ? tfVersionLabel : (rawVersion.isEmpty ? "" : "v\(rawVersion)")
        let sizeText = record.outputBytes.map { Int64($0).byteLabel } ?? ""
        let metadata = [versionLabel, sizeText].filter { !$0.isEmpty }.joined(separator: " │ ")
        let outputURL = ui.currentOutput(record)
        let suggestedName = [cleanName, record.version].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "_")
            + (record.verification == .clean ? "_decrypted.ipa" : "_PARTIAL.ipa")
        let productPlatform: String? = {
            #if canImport(TestFlightKit)
            if let badge = tfItem?.nonPhonePlatformBadge { return badge }
            #endif
            if let label = job?.platformLabel, label == "tvOS" || label == "iPad" { return label }
            return nil
        }()
        let row = PackageLibraryRow(
            name: cleanName,
            icon: ui.iconURL(for: record, manager: manager),
            metadata: metadata,
            status: style.title,
            symbol: style.symbol,
            color: style.color,
            compact: isSigningCenterEmbedded,
            trailingNote: record.finishedAt?.formatted(date: .omitted, time: .shortened),
            isTestFlight: isTF,
            platform: productPlatform
        )

        return selectableRow(.output(record.id), disabled: service.isRunning, content: { row }) {
            packageNavRow(route: .record(record.id)) { row }
                .revealActions(
                    id: "pkg.out." + record.id.uuidString,
                    enabled: !service.isRunning && outputURL != nil,
                    restored: packageRemovals.recentlyRestoredRecordIDs.contains(record.id),
                    [
                        .delete(fills: true) {
                            if let url = outputURL { swipeDeleteOutput(record: record, url: url) }
                        },
                        RevealAction(title: "分享", systemImage: "square.and.arrow.up", tint: .blue, role: nil) {
                            if let url = outputURL, style == .success {
                                exportFile(url, suggestedName: suggestedName, kind: .share)
                            } else {
                                ui.navigate(.record(record.id))
                            }
                        }
                    ]
                )
                .contextMenu {
                    if let url = outputURL {
                        if style == .success {
                            Button("保存到文件", systemImage: "folder") { exportFile(url, suggestedName: suggestedName, kind: .save) }
                            Button("分享 IPA", systemImage: "square.and.arrow.up") { exportFile(url, suggestedName: suggestedName, kind: .share) }
                        } else {
                            Button("查看详情并导出…", systemImage: "exclamationmark.triangle") { ui.navigate(.record(record.id)) }
                        }
                    }
                    if let source {
                        Button("重新解密", systemImage: "arrow.clockwise") { ui.requestStart(url: source, job: job) }
                    }
                    Button("删除产物文件", systemImage: "trash", role: .destructive) {
                        if let url = outputURL { pendingDelete = .outputRecord(record, url) }
                    }.disabled(service.isRunning || outputURL == nil)
                    Button("移除处理记录", systemImage: "clock.badge.xmark", role: .destructive) {
                        records.remove(id: record.id)
                        ui.markFilesChanged()
                    }.disabled(service.activeRecordID == record.id && service.isRunning)
                }
        }
    }

    // MARK: - Deletion & Export Helpers

    private var deleteTitle: LocalizedStringKey {
        if isPluginLibrary { return "移除插件？" }
        switch pendingDelete {
        case .originalJob: return "删除原始 IPA？"
        case .standaloneFile, .unlinkedFile: return "删除这个文件？"
        case .outputRecord: return "删除产物文件？"
        #if canImport(TestFlightKit)
        case .tfProduct: return "删除 TestFlight 安装包？"
        #endif
        case nil: return "删除？"
        }
    }

    private var deleteMessage: LocalizedStringKey? {
        if isPluginLibrary { return "将从本机移除这个插件文件及其管理记录，不会修改任何 IPA。" }
        switch pendingDelete {
        case .originalJob: return "对应下载任务和原始文件会一并移除。解密产物和处理记录保留。"
        case .standaloneFile: return "将从设备删除这个 IPA 文件，处理记录保留。"
        case .outputRecord: return "只删除当前产物，原始 IPA 和处理记录保留。"
        case .unlinkedFile: return "将从设备删除这个未关联文件。"
        #if canImport(TestFlightKit)
        case .tfProduct: return "已下载的 TestFlight 安装包会被删除，TestFlight 页对应应用将同步恢复为「获取」。"
        #endif
        case nil: return nil
        }
    }

    private var deleteConfirmTitle: LocalizedStringKey {
        if isPluginLibrary { return "移除插件" }
        switch pendingDelete {
        case .originalJob: return "删除原始 IPA"
        case .outputRecord: return "删除产物文件"
        #if canImport(TestFlightKit)
        case .tfProduct: return "删除文件"
        #endif
        case .standaloneFile, .unlinkedFile, nil: return "删除文件"
        }
    }

    private func swipeDeleteOriginalJob(_ job: DownloadJob) {
        guard !swipingDeleteJobs.contains(job.id) else { return }
        guard !ui.protects(job.id) else {
            store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
            return
        }
        withAnimation(UX.motion(reduceMotion)) { _ = swipingDeleteJobs.insert(job.id) }
        Task { @MainActor in
            defer { _ = withAnimation(UX.motion(reduceMotion)) { swipingDeleteJobs.remove(job.id) } }
            do {
                try await SAPSigner.$userInitiated.withValue(true) {
                    try await store.removeDownloadWithUndo(job.id, fromPackages: true)
                }
            } catch is CancellationError {
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func swipeDeleteStandaloneFile(_ url: URL) {
        guard !ui.protects(url: url) else {
            store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
            return
        }
        do {
            try store.removePackageFileWithUndo(url)
            let target = PackageOutputPolicy.canonicalPath(url)
            withAnimation(UX.motion(reduceMotion)) {
                standalone.removeAll { PackageOutputPolicy.canonicalPath($0) == target }
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func swipeDeleteOutput(record: DecryptRecord, url: URL) {
        guard !service.isRunning else {
            store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
            return
        }
        do {
            try store.removeDecryptOutputWithUndo(recordID: record.id, fileURL: url)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func swipeDeleteUnlinkedFile(_ url: URL) {
        guard !service.isRunning else {
            store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
            return
        }
        do {
            try store.removePackageFileWithUndo(url)
            let target = PackageOutputPolicy.canonicalPath(url)
            withAnimation(UX.motion(reduceMotion)) {
                orphanedOutputs.removeAll { PackageOutputPolicy.canonicalPath($0) == target }
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func requestDeleteOriginalJob(_ job: DownloadJob) {
        guard !ui.protects(job.id) else {
            store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
            return
        }
        pendingDelete = .originalJob(job)
    }

    private func requestDeleteStandaloneFile(_ url: URL) {
        guard !ui.protects(url: url) else {
            store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
            return
        }
        pendingDelete = .standaloneFile(url)
    }

    private func executeDelete(_ item: PendingDelete) {
        switch item {
        case .originalJob(let job):
            guard !ui.protects(job.id) else {
                store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
                return
            }
            Task { @MainActor in
                do {
                    _ = try await manager.removeBatch([job.id])
                    ui.markFilesChanged()
                    store.infoMessage = AppText.text("已删除原始 IPA")
                } catch { store.errorMessage = error.localizedDescription }
            }
        case .standaloneFile(let url):
            guard !ui.protects(url: url) else {
                store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
                return
            }
            do {
                try FileManager.default.removeItem(at: url)
                ui.markFilesChanged()
                store.infoMessage = AppText.text("已删除文件")
            } catch { store.errorMessage = error.localizedDescription }
        case .outputRecord(let record, let url):
            guard !service.isRunning else {
                store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
                return
            }
            do {
                try FileManager.default.removeItem(at: url)
                records.update(id: record.id) { $0.outputIdentity = "removed" }
                ui.markFilesChanged()
                store.infoMessage = AppText.text("已删除产物文件")
            } catch { store.errorMessage = error.localizedDescription }
        case .unlinkedFile(let url):
            guard !service.isRunning else {
                store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
                return
            }
            do {
                try FileManager.default.removeItem(at: url)
                ui.markFilesChanged()
                store.infoMessage = AppText.text("已删除文件")
            } catch { store.errorMessage = error.localizedDescription }
        #if canImport(TestFlightKit)
        case .tfProduct(let item):
            guard !ui.protects(url: item.fileURL) else {
                store.errorMessage = AppText.text("安装包正在解密，请等待处理结束后再删除。")
                return
            }
            tfProducts.delete(item)
            ui.markFilesChanged()
            store.infoMessage = AppText.text("已删除原始 IPA")
        #endif
        }
    }

    private func executeBatchDelete() {
        let targets = selection
        selection.removeAll()
        editing = false
        guard !targets.isEmpty else { return }

        var jobIDs: [UUID] = []
        var fileURLs: [URL] = []
        var outputRecordIDs: [UUID] = []
        #if canImport(TestFlightKit)
        var tfBundles: [String] = []
        #endif
        for item in targets {
            switch item {
            case .job(let id):
                if !ui.protects(id) { jobIDs.append(id) }
            case .standalone(let url):
                if !ui.protects(url: url) { fileURLs.append(url) }
            case .output(let id):
                if !service.isRunning { outputRecordIDs.append(id) }
            case .orphan(let url):
                if !service.isRunning { fileURLs.append(url) }
            #if canImport(TestFlightKit)
            case .tf(let bundle):
                tfBundles.append(bundle)
            #endif
            }
        }

        Task { @MainActor in
            var removed = 0
            var firstError: Error?
            if !jobIDs.isEmpty {
                do { removed += try await manager.removeBatch(Set(jobIDs)) }
                catch { firstError = firstError ?? error }
            }
            #if canImport(TestFlightKit)
            for tfID in tfBundles {
                if let item = tfProducts.items.first(where: { $0.id == tfID || $0.bundleID == tfID }),
                   !ui.protects(url: item.fileURL) {
                    tfProducts.delete(item)
                    removed += 1
                }
            }
            #endif
            for url in fileURLs {
                do {
                    try FileManager.default.removeItem(at: url)
                    removed += 1
                } catch { firstError = firstError ?? error }
            }
            for id in outputRecordIDs {
                guard !service.isRunning,
                      let record = records.records.first(where: { $0.id == id }),
                      let url = ui.currentOutput(record) else { continue }
                do {
                    try FileManager.default.removeItem(at: url)
                    records.update(id: id) { $0.outputIdentity = "removed" }
                    removed += 1
                } catch { firstError = firstError ?? error }
            }
            if removed > 0 {
                ui.markFilesChanged()
                store.infoMessage = AppText.text("已删除 \(removed) 个应用包")
            }
            if let firstError {
                store.errorMessage = firstError.localizedDescription
            }
        }
    }

    private func exportFile(_ url: URL, suggestedName: String, kind: PackageFilePresentation.Kind) {
        do { presentation = try PackageFileActions.prepare(url, name: suggestedName, kind: kind) }
        catch { store.errorMessage = error.localizedDescription }
    }

    // MARK: - Search & Scanning

    private func matches(_ values: [String]) -> Bool {
        term.isEmpty || values.contains { $0.localizedCaseInsensitiveContains(term) }
    }

    private func refreshFiles() async {
        records.invalidateFileCaches()
        let sourcePaths = Set(manager.jobs.compactMap { manager.fileURL($0).map(PackageOutputPolicy.canonicalPath) })
        let knownOutputPaths = Set(records.records.compactMap { ui.currentOutput($0).map(PackageOutputPolicy.canonicalPath) })
        let docs = FairPlayEnvironment.documentsDirectory
        let output = records.outputDirectory
        let scanned = await Task.detached(priority: .utility) { () -> ([URL], [URL]) in
            let fm = FileManager.default
            let sources = [docs, docs.appendingPathComponent("Packages")].flatMap {
                (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? []
            }.filter {
                $0.pathExtension.lowercased() == "ipa"
                    && !sourcePaths.contains(PackageOutputPolicy.canonicalPath($0))
            }
            let outputs = PackageOutputPolicy.unlinkedOutputs(in: output, knownOutputPaths: knownOutputPaths, fileManager: fm)
            return (sources.sorted { $0.lastPathComponent < $1.lastPathComponent }, outputs)
        }.value
        standalone = scanned.0
        orphanedOutputs = scanned.1
        #if canImport(TestFlightKit)
        tfProducts.refresh()
        #endif
        for job in appJobs {
            if let url = manager.fileURL(job) { await ui.detect(url) }
        }
        #if canImport(TestFlightKit)
        for item in tfProducts.items {
            await ui.detect(item.fileURL)
        }
        #endif
        for url in standalone {
            await ui.loadMetadata(for: url)
            await ui.detect(url)
        }
    }

    private func resolveDuplicateImport(_ choice: DuplicateImportChoice) {
        let continuation = duplicateImportContinuation
        duplicateImportContinuation = nil
        duplicateImportName = nil
        continuation?.resume(returning: choice)
    }

    private func uniqueIPAImportName(_ proposed: String) -> String {
        let ext = (proposed as NSString).pathExtension
        let stem = ext.isEmpty ? proposed : (proposed as NSString).deletingPathExtension
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        var used = Set(manager.jobs.compactMap { $0.originalFilename?.folding(options: [.caseInsensitive], locale: .current) })
        used.formUnion(standalone.map { $0.lastPathComponent.folding(options: [.caseInsensitive], locale: .current) })
        if !used.contains(proposed.folding(options: [.caseInsensitive], locale: .current)) { return proposed }
        var index = 1
        while true {
            let candidate = "\(stem)(\(index))\(suffix)"
            if !used.contains(candidate.folding(options: [.caseInsensitive], locale: .current)) { return candidate }
            index += 1
        }
    }

    private func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let supportedURLs = isZIPLibrary
            ? urls.filter { $0.pathExtension.lowercased() == "zip" }
            : (isPluginLibrary
                ? urls.filter { ["dylib", "framework", "so", "bundle"].contains($0.pathExtension.lowercased()) }
                : urls)
        for rejected in urls where !supportedURLs.contains(rejected) {
            if rejected.resolvingSymlinksInPath().path.hasPrefix(temporary) { try? FileManager.default.removeItem(at: rejected) }
        }
        guard !supportedURLs.isEmpty else {
            importIssue = isZIPLibrary ? "ZIP库只接受 .zip 文件。" : (isPluginLibrary ? "插件库只接受 .dylib 或 .framework；DEB 请到插件提取中导入。" : "没有可导入的文件。")
            return
        }
        importIssue = supportedURLs.count != urls.count ? (isZIPLibrary ? "已跳过非 ZIP 文件。" : (isPluginLibrary ? "已跳过非插件文件；插件库只接受 dylib 和 framework。" : "已跳过不支持的文件。")) : nil
        importing = true
        importTotal = supportedURLs.count
        importProcessed = 0
        importSucceeded = 0
        products = false
        term = ""
        Task { @MainActor in
            for url in supportedURLs {
                let before = Set(manager.jobs.map(\.id))
                do {
                    var chosenFilename: String?
                    if url.pathExtension.lowercased() == "ipa" {
                        let filename = url.lastPathComponent
                        let key = filename.folding(options: [.caseInsensitive], locale: .current)
                        let duplicateJobs = manager.jobs.filter {
                            $0.status == .completed && ($0.originalFilename ?? $0.sourceURL?.lastPathComponent ?? "").folding(options: [.caseInsensitive], locale: .current) == key
                        }
                        let duplicateFiles = standalone.filter { $0.lastPathComponent.folding(options: [.caseInsensitive], locale: .current) == key }
                        if !duplicateJobs.isEmpty || !duplicateFiles.isEmpty {
                            let choice = await withCheckedContinuation { continuation in
                                duplicateImportName = filename
                                duplicateImportContinuation = continuation
                            }
                            switch choice {
                            case .replace:
                                for job in duplicateJobs { try manager.remove(job.id) }
                                for file in duplicateFiles { try FileManager.default.removeItem(at: file) }
                                standalone.removeAll { duplicateFiles.contains($0) }
                            case .keepBoth:
                                chosenFilename = uniqueIPAImportName(filename)
                            case .skip:
                                importProcessed += 1
                                if url.resolvingSymlinksInPath().path.hasPrefix(temporary) { try? FileManager.default.removeItem(at: url) }
                                continue
                            }
                        }
                    }
                    try await manager.importFile(url, originalFilename: chosenFilename)
                    let newlyImportedIDs = Set(manager.jobs.map(\.id)).subtracting(before)
                    importedIDs.formUnion(newlyImportedIDs)
                    if isPluginLibrary {
                        var ids = managedPluginIDs
                        ids.formUnion(newlyImportedIDs)
                        saveManagedPluginIDs(ids)
                    }
                } catch {
                    importIssue = (importIssue.map { $0 + "\n" } ?? "") + url.lastPathComponent + ": " + error.localizedDescription
                }
                importProcessed += 1
                if url.resolvingSymlinksInPath().path.hasPrefix(temporary) { try? FileManager.default.removeItem(at: url) }
            }
            importing = false
            finishImports()
            await refreshFiles()
        }
    }
}


/// 从 IPA 或独立 DEB 扫描、提取用户勾选的插件，并统一保存为 ZIP。
private struct PluginInjectionExtractionView: View {
    init(sources: [EmbeddedPluginSource], sourceIPAURL: URL? = nil) {
        self.sources = sources
        _sourceIPAURL = State(initialValue: sourceIPAURL)
    }

    let sources: [EmbeddedPluginSource]
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var manager: DownloadManager
    @State private var sourceIPAURL: URL?
    @State private var embeddedPlugins: [SigningEngine.EmbeddedPlugin] = []
    @State private var selectedPaths = Set<String>()
    @State private var scanning = false
    @State private var extracting = false
    @State private var pickingDEB = false
    @State private var pendingDeleteDEB: EmbeddedPluginSource?
    @State private var showingExtractionChoices = false
    @State private var showingPluginDestination = false
    @StateObject private var extractionFolderStore = PluginLibraryFolderStore()
    @State private var message = "请选择一个 IPA 项目或导入 DEB 原始包。"
    @State private var issue: String?

    /// IPA 来源由应用包页传入；DEB 来源始终从独立原始包任务动态读取。
    private var availableSources: [EmbeddedPluginSource] {
        var result = sources.filter { $0.url.pathExtension.lowercased() != "deb" }
        result.append(contentsOf: manager.jobs.compactMap { job -> EmbeddedPluginSource? in
            guard job.status == .completed,
                  PackageKind(rawValue: job.packageKind ?? "") == .deb,
                  let url = manager.fileURL(job),
                  url.pathExtension.lowercased() == "deb" else { return nil }
            return EmbeddedPluginSource(url: url,
                                        name: PackageStage.displayName(job.app.name),
                                        detail: "原始 DEB │ \(job.app.size.byteLabel)")
        })
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var selectedSource: EmbeddedPluginSource? {
        guard let sourceIPAURL else { return nil }
        return availableSources.first { $0.url.standardizedFileURL == sourceIPAURL.standardizedFileURL }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("提取来源") {
                    Button {
                        pickingDEB = true
                    } label: {
                        Label("导入 DEB 原始包", systemImage: "square.and.arrow.down")
                    }
                    .disabled(scanning || extracting)

                    if let selectedSource {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(selectedSource.name).foregroundStyle(.primary)
                                if !selectedSource.detail.isEmpty {
                                    Text(selectedSource.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(selectedSource.url.lastPathComponent)
                                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                            }
                        } icon: {
                            Image(systemName: selectedSource.url.pathExtension.lowercased() == "deb" ? "shippingbox" : "app")
                                .foregroundStyle(UX.tint)
                        }
                        Button("更换来源", systemImage: "arrow.left.arrow.right") {
                            sourceIPAURL = nil
                            embeddedPlugins = []
                            selectedPaths = []
                            issue = nil
                            message = "请选择一个 IPA 项目或 DEB 原始包。"
                        }
                        .disabled(scanning || extracting)
                        if selectedSource.url.pathExtension.lowercased() == "deb" {
                            Button("删除原始 DEB", systemImage: "trash", role: .destructive) {
                                pendingDeleteDEB = selectedSource
                            }
                            .disabled(scanning || extracting)
                        }
                    } else if availableSources.isEmpty {
                        Text("目前没有可提取的来源。可导入 DEB 原始包，或先在 IPA 项目中添加 IPA。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(availableSources) { source in
                            HStack(spacing: 10) {
                                Button {
                                    sourceIPAURL = source.url
                                    embeddedPlugins = []
                                    selectedPaths = []
                                    issue = nil
                                    message = "已选择来源，点击重新扫描。"
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: source.url.pathExtension.lowercased() == "deb" ? "shippingbox" : "app")
                                            .foregroundStyle(UX.tint)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(source.name).foregroundStyle(.primary)
                                            Text(source.detail).font(.caption).foregroundStyle(.secondary)
                                            Text(source.url.lastPathComponent).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                        }
                                        Spacer(minLength: 6)
                                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if source.url.pathExtension.lowercased() == "deb" {
                                    Button(role: .destructive) {
                                        pendingDeleteDEB = source
                                    } label: {
                                        Image(systemName: "trash").foregroundStyle(.red)
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(scanning || extracting)
                                }
                            }
                        }
                    }

                    Button("重新扫描", systemImage: "arrow.clockwise") {
                        Task { await scanPlugins() }
                    }
                    .disabled(sourceIPAURL == nil || scanning || extracting)
                }

                Section("扫描结果") {
                    if scanning {
                        ProgressView(sourceIPAURL?.pathExtension.lowercased() == "deb" ? "正在扫描 DEB 中的插件…" : "正在扫描 APP 内嵌插件…")
                    } else if embeddedPlugins.isEmpty {
                        Text(message).foregroundStyle(.secondary)
                    } else {
                        ForEach(embeddedPlugins) { plugin in
                            Button {
                                if selectedPaths.contains(plugin.relativePath) {
                                    selectedPaths.remove(plugin.relativePath)
                                } else {
                                    selectedPaths.insert(plugin.relativePath)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selectedPaths.contains(plugin.relativePath) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedPaths.contains(plugin.relativePath) ? UX.tint : .secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(plugin.displayName).foregroundStyle(.primary).lineLimit(1)
                                        Text(plugin.relativePath).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer(minLength: 8)
                                    Text(plugin.kind).font(.caption2).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text("提取保存说明")
                                .font(.caption.weight(.semibold))
                            Text("勾选需要提取的插件后，点击「提取并导入」，可选择直接导入插件库文件夹，或打包保存到 ZIP 库。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 8)

                        HStack {
                            Text("已选 \(selectedPaths.count) / \(embeddedPlugins.count)")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("提取并导入", systemImage: "square.and.arrow.down") {
                                showingExtractionChoices = true
                            }
                            .disabled(selectedPaths.isEmpty || extracting)
                        }
                    }
                }

                if extracting { ProgressView("正在提取并保存 ZIP…") }
                if let issue {
                    Section("提示") {
                        Text(issue).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("插件提取")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .sheet(isPresented: $pickingDEB) {
                PackageDocumentPicker(contentTypes: [.data]) { result in
                    switch result {
                    case .success(let urls):
                        let debURLs = urls.filter { $0.pathExtension.lowercased() == "deb" }
                        guard !debURLs.isEmpty else {
                            issue = "请选择 .deb 文件。"
                            return
                        }
                        Task { @MainActor in
                            for url in debURLs {
                                do {
                                    _ = try await manager.importFile(url)
                                } catch {
                                    issue = "导入 \(url.lastPathComponent) 失败：\(error.localizedDescription)"
                                }
                            }
                            message = "DEB 已加入原始包列表；处理完成后可选择并扫描。"
                        }
                    case .failure(let error):
                        issue = "导入失败：\(error.localizedDescription)"
                    }
                }
                .ignoresSafeArea()
            }
            .confirmationDialog("提取后如何保存？", isPresented: $showingExtractionChoices, titleVisibility: .visible) {
                Button("提取到插件") { showingPluginDestination = true }
                Button("保存到 ZIP") { Task { await extractSelectedPlugins(to: .zip) } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("选择插件库文件夹，或将本次勾选的插件打包保存到 ZIP 库。")
            }
            .sheet(isPresented: $showingPluginDestination) {
                PluginExtractionDestinationSheet(
                    folders: extractionFolderStore.folders,
                    onCreateFolder: { extractionFolderStore.add($0) },
                    onSelect: { folder in
                        showingPluginDestination = false
                        Task { await extractSelectedPlugins(to: .plugin(folder)) }
                    }
                )
                .presentationDetents([.medium, .large])
            }
            .confirmationDialog("删除原始 DEB？", isPresented: Binding(
                get: { pendingDeleteDEB != nil },
                set: { if !$0 { pendingDeleteDEB = nil } }
            ), titleVisibility: .visible) {
                Button("删除 DEB", role: .destructive) {
                    deletePendingDEB()
                }
                Button("取消", role: .cancel) { pendingDeleteDEB = nil }
            } message: {
                Text("只删除这个原始 DEB 文件，不会删除已经提取并保存到 ZIP 库的插件。")
            }
        }
    }

    private func deletePendingDEB() {
        guard let source = pendingDeleteDEB else { return }
        pendingDeleteDEB = nil
        guard let job = manager.jobs.first(where: {
            manager.fileURL($0)?.standardizedFileURL == source.url.standardizedFileURL
        }) else {
            issue = "找不到对应的原始 DEB 记录。"
            return
        }
        Task { @MainActor in
            do {
                _ = try await manager.removeBatch([job.id])
                if sourceIPAURL?.standardizedFileURL == source.url.standardizedFileURL {
                    sourceIPAURL = nil
                    embeddedPlugins = []
                    selectedPaths = []
                }
                message = "已删除原始 DEB；已提取的 ZIP 保留。"
            } catch {
                issue = "删除失败：\(error.localizedDescription)"
            }
        }
    }

    private func scanPlugins() async {
        guard let sourceIPAURL else { return }
        scanning = true
        issue = nil
        message = sourceIPAURL.pathExtension.lowercased() == "deb" ? "正在扫描 DEB 中的插件…" : "正在扫描 APP 内嵌插件…"
        do {
            let isDeb = sourceIPAURL.pathExtension.lowercased() == "deb"
            let found = try await Task.detached(priority: .utility) {
                if isDeb {
                    return try SigningEngine.inspectDebPlugins(at: sourceIPAURL)
                }
                return try SigningEngine.inspectEmbeddedPlugins(in: sourceIPAURL)
            }.value
            embeddedPlugins = found
            selectedPaths = []
            message = found.isEmpty ? "未发现可提取的 Framework 或 dylib。" : "扫描完成，请手动勾选需要提取的 Framework 或 dylib。"
        } catch {
            embeddedPlugins = []
            selectedPaths = []
            message = "扫描失败。"
            issue = error.localizedDescription
        }
        scanning = false
    }

    private enum ExtractionDestination {
        case plugin(String?)
        case zip
    }

    private func extractSelectedPlugins(to destination: ExtractionDestination) async {
        guard let sourceIPAURL, !selectedPaths.isEmpty else { return }
        extracting = true
        issue = nil
        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipazs-plugin-extract-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outputDirectory) }
        do {
            let paths = selectedPaths
            let isDeb = sourceIPAURL.pathExtension.lowercased() == "deb"
            let urls = try await Task.detached(priority: .userInitiated) {
                if isDeb {
                    return try SigningEngine.extractDebPlugins(from: sourceIPAURL,
                                                               relativePaths: paths,
                                                               outputDirectory: outputDirectory)
                }
                return try SigningEngine.extractEmbeddedPlugins(from: sourceIPAURL,
                                                                relativePaths: paths,
                                                                outputDirectory: outputDirectory)
            }.value
            guard let archiveURL = urls.first else {
                message = "没有生成插件 ZIP。"
                extracting = false
                return
            }
            defer { try? FileManager.default.removeItem(at: archiveURL) }

            switch destination {
            case .zip:
                _ = try await manager.importFile(archiveURL)
                message = "已将本次勾选的 \(paths.count) 个插件打包保存到 ZIP 库。"
            case .plugin(let folder):
                let unpackDirectory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("ipazs-plugin-import-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: unpackDirectory) }
                try FileManager.default.createDirectory(at: unpackDirectory, withIntermediateDirectories: true)
                try FileManager.default.unzipItem(at: archiveURL, to: unpackDirectory)

                guard let enumerator = FileManager.default.enumerator(
                    at: unpackDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else {
                    throw NSError(domain: "ipazs.plugin.extract", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "无法读取提取后的插件文件。"])
                }

                var pluginURLs: [URL] = []
                for case let url as URL in enumerator {
                    let ext = url.pathExtension.lowercased()
                    let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    if ["framework", "bundle"].contains(ext), isDirectory {
                        pluginURLs.append(url)
                        enumerator.skipDescendants()
                    } else if ["dylib", "so"].contains(ext), !isDirectory {
                        pluginURLs.append(url)
                    }
                }

                var succeeded = 0
                var failures: [String] = []
                for pluginURL in pluginURLs {
                    do {
                        let importedID = try await manager.importFile(pluginURL)
                        try manager.setPluginFolder(folder, for: importedID)
                        succeeded += 1
                    } catch {
                        failures.append("\(pluginURL.lastPathComponent)：\(error.localizedDescription)")
                    }
                }
                if failures.isEmpty {
                    message = "已成功提取并导入 \(succeeded) 个插件\(folder.map { "到「\($0)」文件夹" } ?? "到默认插件库")。"
                } else {
                    message = "成功导入 \(succeeded) 个插件，失败 \(failures.count) 个。"
                    issue = failures.joined(separator: "\n")
                }
            }
        } catch {
            issue = "提取失败：\(error.localizedDescription)"
        }
        extracting = false
    }
}

/// Persistent folder names for the plugin library. nil assignment is the built-in default library.
@MainActor
private final class PluginLibraryFolderStore: ObservableObject {
    @Published private(set) var folders: [String] = []
    private let key = "pluginLibrary.folderNames.v1"
    init() { folders = UserDefaults.standard.stringArray(forKey: key) ?? [] }
    func add(_ name: String) {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !folders.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) else { return }
        folders.append(value); save()
    }
    func rename(_ old: String, to new: String) {
        let value = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !folders.contains(where: { $0 != old && $0.caseInsensitiveCompare(value) == .orderedSame }),
              let index = folders.firstIndex(of: old) else { return }
        folders[index] = value; save()
    }
    func remove(_ name: String) { folders.removeAll { $0 == name }; save() }
    private func save() { UserDefaults.standard.set(folders, forKey: key) }
}


/// 选择插件提取后的目标文件夹，并允许在此处新建插件库文件夹。
private struct PluginExtractionDestinationSheet: View {
    let folders: [String]
    let onCreateFolder: (String) -> Void
    let onSelect: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showingCreateFolder = false
    @State private var folderName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("保存位置") {
                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        Label("默认插件库", systemImage: "folder")
                    }
                    ForEach(folders, id: \.self) { folder in
                        Button {
                            onSelect(folder)
                            dismiss()
                        } label: {
                            Label(folder, systemImage: "folder")
                        }
                    }
                }
                Section {
                    Button {
                        folderName = ""
                        showingCreateFolder = true
                    } label: {
                        Label("新建插件库文件夹", systemImage: "folder.badge.plus")
                    }
                } footer: {
                    Text("选择文件夹后，本次勾选的插件会直接导入该位置。")
                }
            }
            .navigationTitle("选择插件库文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .alert("新建插件库文件夹", isPresented: $showingCreateFolder) {
                TextField("文件夹名称", text: $folderName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty,
                          !folders.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
                    onCreateFolder(name)
                }
            } message: {
                Text("创建后会自动显示在上方文件夹列表中，请再点选它作为保存位置。")
            }
        }
    }
}


/// Downloaded plugins pause for an explicit destination choice: the built-in default library or a named folder.
private struct PluginFolderAssignmentSheet: View {
    let job: DownloadJob
    let folders: [String]
    let onAssign: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(job.app.name).font(.headline)
                    Text("选择此插件在插件库中的保存位置。").font(.caption).foregroundStyle(.secondary)
                }
                Section("保存位置") {
                    Button { onAssign(nil); dismiss() } label: {
                        Label("默认插件库", systemImage: "folder")
                    }
                    ForEach(folders, id: \.self) { folder in
                        Button { onAssign(folder); dismiss() } label: {
                            Label(folder, systemImage: "folder")
                        }
                    }
                }
            }
            .navigationTitle("插件保存位置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("稍后") { dismiss() } } }
        }
    }
}

/// Shows only plugin entries from a ZIP. The archive itself remains in ZIP Library.
private struct ZIPPluginSelectionSheet: View {
    let job: DownloadJob
    let folders: [String]
    let onFolderSelected: (String?) -> Void
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @State private var root: URL?
    @State private var files: [URL] = []
    @State private var selected = Set<String>()
    @State private var destination: String?
    @State private var loading = true
    @State private var importing = false
    @State private var issue: String?
    @State private var pendingCertificateData: Data?
    @State private var pendingCertificateName = "证书.p12"
    @State private var certificatePassword = ""
    @State private var showingCertificatePassword = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(job.app.name).font(.headline)
                    Text("自动扫描 ZIP 内的 IPA 安装包、插件、证书和描述文件。勾选后可分别导入应用包库、插件库或签名中心；原 ZIP 保留。")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("插件保存到", selection: Binding(get: { destination ?? "" }, set: { destination = $0.isEmpty ? nil : $0 })) {
                        Text("默认插件库").tag("")
                        ForEach(folders, id: \.self) { Text($0).tag($0) }
                    }
                }
                Section("ZIP 文件清单（\(files.count)）") {
                    if loading { ProgressView("正在读取 ZIP…") }
                    else if files.isEmpty { Text("没有找到可识别的文件").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 24) }
                    else {
                        Button(selected.count == files.count ? "取消全选" : "全选") {
                            selected = selected.count == files.count ? [] : Set(files.map { $0.path })
                        }
                        ForEach(files, id: \.path) { file in
                            Button {
                                if selected.contains(file.path) { selected.remove(file.path) } else { selected.insert(file.path) }
                            } label: {
                                HStack {
                                    Image(systemName: selected.contains(file.path) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(file.path) ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(file.lastPathComponent).lineLimit(1)
                                        Text(file.path.replacingOccurrences(of: root?.path ?? "", with: ""))
                                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(Self.fileTypeLabel(file)).font(.caption2).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if let issue { Section { Text(issue).foregroundStyle(.red) } }
            }
            .navigationTitle("ZIP 文件清单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(importing ? "处理中…" : "解压/导入所选（\(selected.count)）") { importSelected() }
                        .disabled(importing || loading || selected.isEmpty)
                }
            }
            .sheet(isPresented: $showingCertificatePassword) {
                NavigationStack {
                    Form {
                        Section {
                            SecureField("输入 p12 / pfx 密码", text: $certificatePassword)
                        } header: {
                            Text("证书密码")
                        } footer: {
                            Text("证书密码仅用于本机导入，不会上传。")
                        }
                        if let issue { Section { Text(issue).foregroundStyle(.red) } }
                    }
                    .navigationTitle("导入证书")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") {
                                pendingCertificateData = nil
                                certificatePassword = ""
                                showingCertificatePassword = false
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("导入") { importPendingCertificate() }
                                .disabled(importing || pendingCertificateData == nil)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .task { loadArchive() }
            .onDisappear { if let root { try? FileManager.default.removeItem(at: root) } }
        }
    }

    private func loadArchive() {
        guard let archiveURL = manager.fileURL(job) else { loading = false; issue = "找不到 ZIP 文件"; return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zip-plugin-select-\(job.id.uuidString)", isDirectory: true)
        do {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.unzipItem(at: archiveURL, to: folder)
            root = folder
            let found = Self.collectPlugins(in: folder)
            files = found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            selected = Set(files.map(\.path))
        } catch { issue = error.localizedDescription }
        loading = false
    }

    private static func fileTypeLabel(_ file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "p12", "pfx": return "证书"
        case "mobileprovision": return "描述文件"
        case "ipa": return "安装包"
        case "framework", "bundle", "dylib", "deb", "so": return "插件"
        default: return "文件"
        }
    }

    private static func collectPlugins(in root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if ["framework", "bundle"].contains(ext), isDirectory { result.append(url); enumerator.skipDescendants(); continue }
            if ["ipa", "deb", "dylib", "so", "p12", "pfx", "mobileprovision"].contains(ext), !isDirectory { result.append(url) }
        }
        return result
    }

    private func importSelected() {
        guard root != nil else { return }
        let selectedCertificateCount = files.filter {
            selected.contains($0.path) && ["p12", "pfx"].contains($0.pathExtension.lowercased())
        }.count
        guard selectedCertificateCount <= 1 else {
            issue = "每个 ZIP 最多选择一个 p12 / pfx 证书，请分开导入。"
            return
        }
        importing = true
        issue = nil
        Task { @MainActor in
            var importedCount = 0
            for file in files where selected.contains(file.path) {
                let ext = file.pathExtension.lowercased()
                do {
                    if ext == "mobileprovision" {
                        do {
                            try await SigningStore.shared.importProfile(data: Data(contentsOf: file),
                                                                         originalFileName: file.lastPathComponent)
                            importedCount += 1
                        } catch SigningStoreError.profileAlreadyExists {
                            issue = "描述文件已存在，已跳过：\(file.lastPathComponent)"
                        }
                    } else if ext == "p12" || ext == "pfx" {
                        pendingCertificateData = try Data(contentsOf: file)
                        pendingCertificateName = file.lastPathComponent
                        certificatePassword = ""
                        showingCertificatePassword = true
                        break
                    } else {
                        let importedID = try await manager.importFile(file)
                        if ["deb", "dylib", "so", "framework", "bundle"].contains(ext) {
                            try manager.setPluginFolder(destination, for: importedID)
                        }
                        importedCount += 1
                    }
                } catch {
                    issue = file.lastPathComponent + "：" + error.localizedDescription
                }
            }
            importing = false
            if pendingCertificateData == nil && importedCount > 0 {
                onFolderSelected(destination)
                dismiss()
            }
        }
    }

    private func importPendingCertificate() {
        guard let data = pendingCertificateData else { return }
        importing = true
        let password = certificatePassword
        let fileName = pendingCertificateName
        Task { @MainActor in
            defer { importing = false }
            do {
                _ = try await SigningStore.shared.importCertificate(data: data,
                                                                     originalFileName: fileName,
                                                                     password: password,
                                                                     displayName: "")
                pendingCertificateData = nil
                certificatePassword = ""
                showingCertificatePassword = false
                onFolderSelected(destination)
                dismiss()
            } catch SigningStoreError.certificateAlreadyExists {
                issue = "证书已存在，无需重复导入。"
                pendingCertificateData = nil
                showingCertificatePassword = false
                onFolderSelected(destination)
                dismiss()
            } catch {
                issue = error.localizedDescription
            }
        }
    }
}

struct DecryptOptionsView: View {
    @ObservedObject private var service = FairPlayHub.shared.service
    var body: some View {
        Form {
            Section {
                Toggle("下载完成后自动解密", isOn: $service.autoDecryptOnComplete)
            } footer: {
                Text("仅在专业模式开启时生效。同一时间处理一份 IPA；已有产物或其他任务正在运行时不会自动开始，也不会排队或覆盖文件。")
            }
        }
        .toolPage()
        .navigationTitle("处理选项")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct UnlinkedPackageView: View {
    let url: URL
    @EnvironmentObject private var store: ToolStore
    @ObservedObject private var service = FairPlayHub.shared.service
    @ObservedObject private var ui = FairPlayPresentation.shared
    @State private var presentation: PackageFilePresentation?
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section {
                Text(verbatim: url.lastPathComponent).font(.body.weight(.medium)).textSelection(.enabled)
                Text("缺少处理记录，尚未确认校验结果。").foregroundStyle(.secondary)
            }
            Section {
                NavigationLink { PackageInfoView(file: url) } label: { Label("安装包信息", systemImage: "info.circle") }
                Button("保存未验证的 IPA…", systemImage: "folder") { export(.save) }.disabled(service.isRunning)
                Button("分享未验证的 IPA…", systemImage: "square.and.arrow.up") { export(.share) }.disabled(service.isRunning)
            }
            Section {
                Button("删除文件", systemImage: "trash", role: .destructive) { deleting = true }.disabled(service.isRunning)
            }
        }
        .toolPage()
        .navigationTitle("未关联文件")
        .navigationBarTitleDisplayMode(.inline)
        .packageFilePresenter($presentation)
        .actionConfirmation(isPresented: $deleting, title: "删除这个文件？", message: "将从设备删除这个未关联文件。", confirmTitle: "删除文件") {
            guard !service.isRunning else { return }
            do {
                try FileManager.default.removeItem(at: url)
                ui.markFilesChanged()
                store.infoMessage = AppText.text("已删除文件")
                dismiss()
            } catch { store.errorMessage = error.localizedDescription }
        }
    }
    private func export(_ kind: PackageFilePresentation.Kind) {
        do { presentation = try PackageFileActions.prepare(url, kind: kind) }
        catch { store.errorMessage = error.localizedDescription }
    }
}
