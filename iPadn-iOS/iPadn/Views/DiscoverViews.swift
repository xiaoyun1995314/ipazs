import SwiftUI

/// App Store-style recommendations and a live chart preview on the search landing page.
struct DiscoverSection: View {
    @EnvironmentObject private var store: ToolStore
    @State private var selectedChart: AppChart = .free
    @State private var apps: [StoreApp] = []
    @State private var loading = true
    @State private var issue: String?

    private var platform: AppPlatform { store.settings.store.platform }
    private var country: String { store.settings.store.country }

    var body: some View {
        if store.settings.showDiscover, AppChart.free.feed(platform) != nil {
            Section {
                HStack(spacing: 10) {
                    categoryCard(
                        title: "今日",
                        subtitle: "今日热门趋势",
                        symbol: "sparkles",
                        tint: Color(red: 0.98, green: 0.48, blue: 0.25),
                        section: "today",
                        identifier: "today"
                    )
                    categoryCard(
                        title: "应用",
                        subtitle: "发现好应用",
                        symbol: "square.grid.2x2.fill",
                        tint: Color(red: 0.20, green: 0.55, blue: 0.92),
                        section: "apps",
                        identifier: "apps"
                    )
                    categoryCard(
                        title: "游戏",
                        subtitle: "畅玩精品游戏",
                        symbol: "gamecontroller.fill",
                        tint: Color(red: 0.48, green: 0.42, blue: 0.88),
                        section: "games",
                        identifier: "games"
                    )
                }
                .padding(.vertical, 5)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 12, trailing: 0))
            } header: {
                Text("App Store")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }

            Section {
                HStack(spacing: 8) {
                    ForEach(AppChart.allCases) { chart in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { selectedChart = chart }
                            UX.feedback()
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: chart.symbol).font(.subheadline.weight(.semibold))
                                Text(chart.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .foregroundStyle(selectedChart == chart ? Color.accentColor : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(
                                selectedChart == chart ? Color.accentColor.opacity(0.11) : Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 12)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(selectedChart == chart ? Color.accentColor.opacity(0.45) : Color(.separator).opacity(0.35), lineWidth: 0.7)
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("discover.chart." + chart.rawValue)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))

                if loading && apps.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取排行榜…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                } else if let issue, apps.isEmpty {
                    InlineIssue(message: issue) { Task { await load() } }
                        .listRowBackground(Color.clear)
                } else if apps.isEmpty {
                    Text("这个排行榜暂时没有内容。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(Array(apps.prefix(6).enumerated()), id: \.element.id) { index, app in
                        NavigationLink { AppDetailView(app: app) } label: {
                            AppRow(app: app, subtitle: ["第\(index + 1)名", app.displayCategory].filter { !$0.isEmpty }.joined(separator: " · ")) {
                                StoreDownloadActionButton(
                                    app: app,
                                    idleTitle: platform.supportsIPA ? (app.isFree ? "获取" : app.priceLabel) : "获取 PKG",
                                    filled: false,
                                    insideNavigationLink: true,
                                    alignment: .center,
                                    idleAccessibilityLabel: AppText.text("获取 \(app.name)")
                                )
                            }
                        }
                        .contextMenu {
                            Button(store.isFavorite(app) ? "取消关注" : "关注", systemImage: store.isFavorite(app) ? "bell.slash" : "bell") {
                                store.toggleFavorite(app)
                                UX.feedback()
                            }
                        }
                    }
                    NavigationLink {
                        ChartView(chart: selectedChart)
                    } label: {
                        HStack {
                            Spacer()
                            Text("查看全部").font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            Spacer()
                        }
                        .foregroundStyle(.tint)
                        .frame(minHeight: 36)
                    }
                    .listRowBackground(Color.clear)
                }
            } header: {
                HStack(alignment: .firstTextBaseline) {
                    Text("排行榜")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .textCase(nil)
                    Spacer()
                    Text("\(StoreRegions.flag(country.uppercased())) \(StoreRegions.name(country.uppercased())) · \(platform.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            }
            .task(id: "\(selectedChart.rawValue)-\(country)-\(platform.rawValue)") {
                await load()
            }
        }
    }

    private func categoryCard(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        section: String,
        identifier: String
    ) -> some View {
        let storePath: String
        switch platform {
        case .iOS: storePath = "iphone"
        case .iPadOS: storePath = "ipad"
        case .tvOS: storePath = "appletv"
        case .macOS: storePath = "mac"
        }
        let url = URL(string: "https://apps.apple.com/\(country.lowercased())/\(storePath)/\(section)")!
        return NavigationLink {
            WebBrowserView(url: url, embedded: true)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                Spacer(minLength: 2)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            .padding(11)
            .background(
                LinearGradient(
                    colors: [tint.opacity(0.10), Color(.secondarySystemGroupedBackground)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 15)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 15)
                    .stroke(tint.opacity(0.22), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("discover.category." + identifier)
    }

    @MainActor
    private func load() async {
        loading = true
        issue = nil
        apps = []
        defer { loading = false }
        do {
            let result = try await ChartService.apps(selectedChart, platform: platform, country: country)
            guard !Task.isCancelled else { return }
            apps = result
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled {
                issue = error.localizedDescription
                apps = []
            }
        }
    }
}

/// One top chart in the current storefront and platform.
struct ChartView: View {
    @EnvironmentObject private var store: ToolStore
    @State var chart: AppChart
    @State private var genre: ChartGenre
    @State private var apps: [StoreApp] = []
    @State private var loading = true
    @State private var issue: String?

    init(chart: AppChart, initialGenre: ChartGenre = .all) {
        _chart = State(initialValue: chart)
        _genre = State(initialValue: initialGenre)
    }

    private var platform: AppPlatform { store.settings.store.platform }
    /// Another storefront picked on this page; nil follows the search page.
    @State private var region: String?
    private var country: String { region ?? store.settings.store.country }
    private var regions: [String] {
        var list = [store.settings.store.country.uppercased()]
        for code in store.settings.priceRegions.map({ $0.uppercased() }) where !list.contains(code) { list.append(code) }
        return list
    }

    var body: some View {
        List {
            Section {
                Picker("排行榜", selection: $chart) {
                    ForEach(AppChart.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            } footer: {
                Text(verbatim: "\(StoreRegions.flag(country.uppercased())) \(StoreRegions.name(country.uppercased())) · \(platform.title) · \(genre.title)")
            }
            if let issue, apps.isEmpty {
                Section { InlineIssue(message: issue) { Task { await load() } } }
            } else if loading && apps.isEmpty {
                Section {
                    HStack(spacing: 10) { ProgressView(); Text("正在读取排行榜…").foregroundStyle(.secondary) }
                    AppSkeleton(); AppSkeleton(); AppSkeleton()
                }
            } else if apps.isEmpty {
                Section { Text("这个排行榜暂时没有内容。").foregroundStyle(.secondary) }
            }
            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                Section {
                    NavigationLink { AppDetailView(app: app) } label: {
                        // The rank leads the category line, so the name keeps the full width.
                        AppRow(app: app, subtitle: ["\(index + 1)", app.displayCategory].filter { !$0.isEmpty }.joined(separator: " · ")) {
                            StoreDownloadActionButton(
                                app: app,
                                idleTitle: store.settings.store.platform.supportsIPA ? (app.isFree ? "获取" : app.priceLabel) : "获取 PKG",
                                filled: false,
                                insideNavigationLink: true,
                                alignment: .center,
                                idleAccessibilityLabel: AppText.text("获取 \(app.name)")
                            )
                        }
                    }
                    .contextMenu {
                        Button(store.isFavorite(app) ? "取消关注" : "关注", systemImage: store.isFavorite(app) ? "bell.slash" : "bell") {
                            store.toggleFavorite(app); UX.feedback()
                        }
                    }
                }
            }
        }
        .toolPage().navigationTitle(chart.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatibleTopBarTrailing) {
                Menu {
                    ForEach(regions, id: \.self) { code in
                        Button { region = code == store.settings.store.country.uppercased() ? nil : code } label: {
                            if code == country.uppercased() { Label(StoreRegions.flag(code) + " " + StoreRegions.name(code), systemImage: "checkmark") }
                            else { Text(StoreRegions.flag(code) + " " + StoreRegions.name(code)) }
                        }
                    }
                } label: {
                    Text(verbatim: StoreRegions.flag(country.uppercased())).font(.title3).frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(AppText.text("榜单地区：\(StoreRegions.name(country.uppercased()))"))
                .accessibilityIdentifier("chart.region")
            }
            if platform != .macOS {
                ToolbarItem(placement: .compatibleTopBarTrailing) {
                    Menu {
                        Picker("分类", selection: $genre) {
                            ForEach(ChartGenre.allCases) { Text(verbatim: $0.title).tag($0) }
                        }
                    } label: {
                        Image(systemName: genre == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(AppText.text("分类：\(genre.title)"))
                }
            }
        }
        .task(id: "\(chart.rawValue)-\(genre.rawValue)-\(country)-\(platform.rawValue)") { await load() }
    }

    private func load() async {
        loading = true; issue = nil; apps = []
        defer { loading = false }
        do {
            let next = try await ChartService.apps(chart, platform: platform, country: country, genre: genre)
            guard !Task.isCancelled else { return }
            apps = next
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription; apps = [] }
        }
    }
}
