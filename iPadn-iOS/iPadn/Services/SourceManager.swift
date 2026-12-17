// 软件源运行时管理器：增删源、同步、聚合应用、触发下载入队。
// 源列表持久化在 ToolSettings.sources（随 settings 自动存 UserDefaults）。

import SwiftUI
import Foundation

@MainActor
final class SourceManager: ObservableObject {
    @Published var sources: [AppStoreSource] = []
    /// 所有源拉到的应用（聚合），按 sourceID 分组缓存。
    @Published var appsBySource: [String: [SourceApp]] = [:]
    @Published var syncing: Set<String> = []
    @Published var searchText = ""
    @Published private(set) var lastSyncedAt: Date?

    // MARK: - 内置软件源（置顶，开关控制）
    static let builtinID = "builtin-source"
    @Published var builtin: AppStoreSource?
    @Published var builtinApps: [SourceApp] = []
    /// 各源的公告/banner/分类等附加元信息，按 sourceID 索引。
    @Published var sourceExtras: [String: SourceExtra] = [:]

    private weak var store: ToolStore?
    /// 防止搜索页与软件源搜索页同时触发整批同步。
    private var isSyncingAll = false

    func attach(_ store: ToolStore) {
        self.store = store
        self.sources = store.settings.sources
        reloadBuiltin()
    }

    /// 根据 settings 重建内置源占位（标题/地址来自设置，应用靠同步填充）。
    func reloadBuiltin() {
        guard let store else { return }
        if store.settings.builtinSourceEnabled {
            var b = AppStoreSource(id: Self.builtinID, title: builtin?.title ?? "内置软件源", url: store.settings.builtinSourceURL)
            // 保留上次同步到的图标/时间，避免重开瞬间空白；应用缓存也保留。
            b.iconURL = builtin?.iconURL
            b.lastSynced = builtin?.lastSynced
            b.syncError = builtin?.syncError
            b.appCount = builtinApps.count
            builtin = b
            // 重新开启且尚未同步过时，后台拉一次。
            if builtinApps.isEmpty {
                Task { await syncBuiltin() }
            }
        } else {
            builtin = nil
            // 保留 builtinApps 缓存，下次开启不必空窗。
        }
    }

    private func persist() {
        guard let store else { return }
        store.settings.sources = sources
    }

    // MARK: - 增删

    func addSource(urlString: String) async throws -> AppStoreSource {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
            throw SourceCatalogError.invalidURL
        }
        // 去重：同主机+路径不重复添加
        if sources.contains(where: { $0.normalizedURL?.absoluteString == url.absoluteString }) {
            throw SourceCatalogError.decode("该软件源已添加")
        }
        var source = AppStoreSource(title: host, url: trimmed)
        sources.append(source)
        persist()
        // 立即同步一次以拿到标题/图标/应用
        await sync(sourceID: source.id)
        guard let refreshed = sources.first(where: { $0.id == source.id }) else { throw SourceCatalogError.noApps }
        return refreshed
    }

    func removeSource(_ id: String) {
        sources.removeAll { $0.id == id }
        appsBySource.removeValue(forKey: id)
        persist()
    }

    // MARK: - 同步

    func sync(sourceID: String) async {
        // 同一来源已有请求时直接复用现有同步，避免重复网络请求。
        guard !syncing.contains(sourceID),
              let index = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        syncing.insert(sourceID)
        defer { syncing.remove(sourceID) }
        let url = sources[index].url
        do {
            let result = try await SourceCatalog.fetch(urlString: url, sourceInstanceID: sourceID)
            // 网络请求期间来源可能已被删除或列表顺序已变化，必须按稳定 ID 重新定位。
            guard let currentIndex = sources.firstIndex(where: { $0.id == sourceID }) else { return }
            sources[currentIndex].title = result.title
            sources[currentIndex].iconURL = result.iconURL
            sources[currentIndex].lastSynced = Date()
            sources[currentIndex].syncError = nil
            sources[currentIndex].appCount = result.apps.count
            appsBySource[sourceID] = result.apps
            sourceExtras[sourceID] = SourceExtra(message: result.message, banners: result.banners, categories: result.categories)
            lastSyncedAt = Date()
        } catch {
            // 来源在请求期间被删除时，不再写入已失效来源的错误状态。
            guard let currentIndex = sources.firstIndex(where: { $0.id == sourceID }) else { return }
            sources[currentIndex].syncError = error.localizedDescription
        }
        persist()
    }

    func syncAll() async {
        // 两个搜索页面可能在相近时间进入；整批同步只允许同时运行一份。
        guard !isSyncingAll else { return }
        isSyncingAll = true
        defer { isSyncingAll = false }
        await withTaskGroup(of: Void.self) { group in
            if store?.settings.builtinSourceEnabled == true {
                group.addTask { await self.syncBuiltin() }
            }
            for s in sources {
                group.addTask { await self.sync(sourceID: s.id) }
            }
        }
    }

    /// 同步内置软件源。
    func syncBuiltin() async {
        // reloadBuiltin 与 syncAll 可能同时请求内置源。
        guard !syncing.contains(Self.builtinID),
              let store, store.settings.builtinSourceEnabled else { return }
        let url = store.settings.builtinSourceURL
        syncing.insert(Self.builtinID)
        defer { syncing.remove(Self.builtinID) }
        do {
            let result = try await SourceCatalog.fetch(urlString: url, sourceInstanceID: Self.builtinID)
            var b = AppStoreSource(id: Self.builtinID, title: result.title, url: url)
            b.iconURL = result.iconURL
            b.lastSynced = Date()
            b.appCount = result.apps.count
            builtin = b
            builtinApps = result.apps
            sourceExtras[Self.builtinID] = SourceExtra(message: result.message, banners: result.banners, categories: result.categories)
            lastSyncedAt = Date()
        } catch {
            var b = AppStoreSource(id: Self.builtinID, title: "内置软件源", url: url)
            b.syncError = error.localizedDescription
            builtin = b
        }
    }

    // MARK: - 聚合

    var allApps: [SourceApp] {
        builtinApps + appsBySource.values.flatMap { $0 }
    }

    /// 指定源（外部源 source.id 或内置 builtinID）下的应用列表。
    func apps(forSourceID id: String) -> [SourceApp] {
        if id == Self.builtinID { return builtinApps }
        return appsBySource[id] ?? []
    }

    /// 指定源的附加元信息（公告/banner/分类）。
    func extras(forSourceID id: String) -> SourceExtra? {
        sourceExtras[id]
    }

    var filteredApps: [SourceApp] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = allApps
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.name.lowercased().contains(q) ||
            $0.bundleID.lowercased().contains(q) ||
            $0.developer.lowercased().contains(q) ||
            $0.subtitle.lowercased().contains(q)
        }
    }

    // MARK: - 下载入队

    func enqueue(_ app: SourceApp) {
        guard let store else { return }
        do {
            try store.downloads.enqueueURL(app.downloadURL, origin: "source")
            store.selectTab(.downloads)
            store.infoMessage = "已开始下载 \(app.name)"
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }
}
