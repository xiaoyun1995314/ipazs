import SwiftUI

enum DiscoverCategory: Hashable {
    case today
    case apps
    case games
}

/// App Store-style recommendations and a live chart preview on the search landing page.
struct DiscoverSection: View {
    @EnvironmentObject private var store: ToolStore
    @Binding var selectedCategory: DiscoverCategory?
    @State private var selectedChart: AppChart = .free
    @State private var selectedApp: StoreApp?
    @State private var apps: [StoreApp] = []
    @State private var ranks: [String: Int] = [:]
    @State private var loading = true
    @State private var issue: String?

    private var platform: AppPlatform { store.settings.store.platform }
    private var country: String { store.settings.store.country }

    var body: some View {
        if store.settings.showDiscover, AppChart.free.feed(platform) != nil {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    Text("App Store")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.primary)

                    HStack(spacing: 10) {
                        categoryCard(title: "今日", subtitle: "提升生产力", symbol: "sparkles",
                                     tint: Color(red: 0.78, green: 0.25, blue: 0.88),
                                     identifier: "today") { selectedCategory = .today }
                        categoryCard(title: "应用", subtitle: "精选好应用", symbol: "square.grid.2x2.fill",
                                     tint: Color(red: 0.12, green: 0.52, blue: 0.98),
                                     identifier: "apps") { selectedCategory = .apps }
                        categoryCard(title: "游戏", subtitle: "畅玩精品大作", symbol: "gamecontroller.fill",
                                     tint: Color(red: 0.98, green: 0.27, blue: 0.42),
                                     identifier: "games") { selectedCategory = .games }
                    }
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }
            .compatibleNavigationDestination(item: $selectedApp) { app in AppDetailView(app: app) }

            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("排行榜")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)
                        Spacer()
                        NavigationLink {
                            ChartView(chart: selectedChart)
                        } label: {
                            HStack(spacing: 4) {
                                Text("查看全部")
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 0) {
                        ForEach(AppChart.allCases) { chart in
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { selectedChart = chart }
                                UX.feedback()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: chart.symbol).font(.subheadline.weight(.semibold))
                                    Text(chart.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                }
                                .foregroundStyle(selectedChart == chart ? Color.primary : Color.secondary)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(selectedChart == chart ? Color(.tertiarySystemFill) : Color.clear,
                                            in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("discover.chart." + chart.rawValue)
                        }
                    }
                    .padding(3)
                    .background(Color(.systemBackground), in: Capsule())
                    .overlay(Capsule().stroke(Color(.separator).opacity(0.22), lineWidth: 0.7))

                    if loading && apps.isEmpty {
                        VStack(spacing: 12) {
                            AppSkeleton()
                            AppSkeleton()
                            AppSkeleton()
                        }
                    } else if let issue, apps.isEmpty {
                        InlineIssue(message: issue) { Task { await load() } }
                    } else if apps.isEmpty {
                        Text("这个排行榜暂时没有内容。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(apps.prefix(3).enumerated()), id: \.element.id) { index, app in
                                Button { selectedApp = app } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "crown.fill")
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(rankColor(index))
                                            .frame(width: 26)
                                        AppIcon(url: app.iconURL, size: 58)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(app.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(app.displayCategory)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 6)
                                        Text("查看")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 17)
                                            .frame(height: 34)
                                            .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                                    }
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(store.isFavorite(app) ? "取消关注" : "关注",
                                           systemImage: store.isFavorite(app) ? "bell.slash" : "bell") {
                                        store.toggleFavorite(app)
                                        UX.feedback()
                                    }
                                }
                                if index != min(apps.count, 3) - 1 {
                                    Divider().padding(.leading, 96)
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }
            .task(id: "\(selectedChart.rawValue)-\(country)-\(platform.rawValue)") {
                await load()
            }
        }
    }

    private func rankColor(_ index: Int) -> Color {
        switch index {
        case 0: return Color(red: 0.98, green: 0.72, blue: 0.08)
        case 1: return Color(red: 0.62, green: 0.64, blue: 0.68)
        default: return Color(red: 0.88, green: 0.48, blue: 0.20)
        }
    }

    private func categoryCard(title: String, subtitle: String, symbol: String, tint: Color,
                              identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 40)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                Spacer(minLength: 0)
                Text(title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            .padding(10)
            .background(Color(.systemBackground),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(tint.opacity(0.35), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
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
    @State private var selectedApp: StoreApp?
    @State private var apps: [StoreApp] = []
    @State private var ranks: [String: Int] = [:]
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
                rankedAppRow(app, index: index)
            }
        }
        .compatibleNavigationDestination(item: $selectedApp) { app in AppDetailView(app: app) }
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

    private func rankedAppRow(_ app: StoreApp, index: Int) -> some View {
        let rank = ranks[app.id] ?? (index + 1)
        let subtitle = app.displayCategory.isEmpty
            ? "\(rank)"
            : "\(rank) · \(app.displayCategory)"

        return Section {
            HStack(spacing: 8) {
                Button { selectedApp = app } label: {
                    AppRow(app: app, subtitle: subtitle)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)

                StoreDownloadActionButton(
                    app: app,
                    idleTitle: store.settings.store.platform.supportsIPA ? (app.isFree ? "获取" : app.priceLabel) : "获取 PKG",
                    filled: false,
                    insideNavigationLink: false,
                    alignment: .center,
                    idleAccessibilityLabel: AppText.text("获取 \(app.name)")
                )
            }
            .contextMenu {
                Button(store.isFavorite(app) ? "取消关注" : "关注", systemImage: store.isFavorite(app) ? "bell.slash" : "bell") {
                    store.toggleFavorite(app)
                    UX.feedback()
                }
            }
        }
    }

    private func load() async {
        loading = true; issue = nil; apps = []; ranks = [:]
        defer { loading = false }
        do {
            let next = try await ChartService.rankedApps(chart, platform: platform, country: country, genre: genre)
            guard !Task.isCancelled else { return }
            apps = next.apps
            ranks = next.ranks
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription; apps = [] }
        }
    }
}


// MARK: - Native Apps and Games collections

/// Native App Store-style collection pages. They reuse the existing RSS chart
/// service and the app detail/download/favorite flows instead of embedding
/// Apple's website or creating a second app-detail implementation.
struct StoreEditorialCollectionView: View {
    @EnvironmentObject private var store: ToolStore
    let title: String
    let subtitle: String
    let country: String
    let initialGenre: ChartGenre

    @State private var chart: AppChart = .free
    @State private var genre: ChartGenre
    @State private var apps: [StoreApp] = []
    @State private var loading = true
    @State private var issue: String?

    init(title: String, subtitle: String, country: String, initialGenre: ChartGenre) {
        self.title = title
        self.subtitle = subtitle
        self.country = country
        self.initialGenre = initialGenre
        _genre = State(initialValue: initialGenre)
    }

    private var platform: AppPlatform { store.settings.store.platform }
    private var isGames: Bool { initialGenre == .games }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(title)
                        .font(.largeTitle.weight(.bold))
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\(StoreRegions.flag(country.uppercased())) \(StoreRegions.name(country.uppercased())) · \(platform.title)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 12)

                if !isGames {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 9) {
                            ForEach(ChartGenre.allCases.filter { $0 != .games }) { item in
                                Button {
                                    genre = item
                                    UX.feedback()
                                } label: {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(genre == item ? Color.white : Color.primary)
                                        .padding(.horizontal, 15)
                                        .frame(height: 36)
                                        .background(genre == item ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("探索游戏")
                            .font(.title2.weight(.bold))
                        HStack(spacing: 10) {
                            collectionTile("免费游戏", symbol: "gamecontroller.fill", chart: .free)
                            collectionTile("付费游戏", symbol: "dollarsign.circle.fill", chart: .paid)
                            collectionTile("畅销游戏", symbol: "chart.line.uptrend.xyaxis", chart: .grossing)
                        }
                    }
                    .padding(.horizontal, 20)
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(isGames ? "热门游戏" : "热门应用")
                            .font(.title2.weight(.bold))
                        Spacer()
                    }
                    .padding(.horizontal, 20)

                    if loading && apps.isEmpty {
                        VStack(spacing: 14) {
                            ForEach(0..<4, id: \.self) { _ in AppSkeleton() }
                        }
                        .padding(.horizontal, 20)
                    } else if let issue, apps.isEmpty {
                        InlineIssue(message: issue) { Task { await load() } }
                            .padding(.horizontal, 20)
                    } else if apps.isEmpty {
                        Text("暂时没有可显示的内容。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 20)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(Array(apps.prefix(4))) { app in
                                    NavigationLink { AppDetailView(app: app) } label: {
                                        VStack(alignment: .leading, spacing: 7) {
                                            AppIcon(url: app.iconURL, size: 88)
                                            Text(app.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                            Text(app.displayCategory)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 112, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 20)
                        }

                        HStack(alignment: .firstTextBaseline) {
                            Text("排行榜")
                                .font(.title3.weight(.bold))
                            Spacer()
                            NavigationLink {
                                ChartView(chart: chart, initialGenre: genre)
                            } label: {
                                HStack(spacing: 4) {
                                    Text("查看全部")
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.tint)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 2)

                        LazyVStack(spacing: 0) {
                            ForEach(Array(apps.dropFirst(4).enumerated()), id: \.element.id) { offset, app in
                                let index = offset + 4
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
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(store.isFavorite(app) ? "取消关注" : "关注", systemImage: store.isFavorite(app) ? "bell.slash" : "bell") {
                                        store.toggleFavorite(app)
                                        UX.feedback()
                                    }
                                }
                                if index != apps.count - 1 {
                                    Divider().padding(.leading, 92)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }
            .padding(.bottom, 28)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatibleTopBarTrailing) {
                Menu {
                    ForEach(AppChart.allCases) { item in
                        Button {
                            chart = item
                        } label: {
                            if chart == item { Label(item.title, systemImage: "checkmark") }
                            else { Text(item.title) }
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("选择榜单")
            }
        }
        .task(id: "\(chart.rawValue)-\(genre.rawValue)-\(country)-\(platform.rawValue)") {
            await load()
        }
    }

    private func collectionTile(_ title: String, symbol: String, chart value: AppChart) -> some View {
        Button {
            chart = value
            UX.feedback()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(chart == value ? Color.accentColor : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(chart == value ? Color.accentColor.opacity(0.45) : Color(.separator).opacity(0.2), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    @MainActor
    private func load() async {
        loading = true
        issue = nil
        apps = []
        defer { loading = false }
        do {
            let result = try await ChartService.apps(chart, platform: platform, country: country, genre: genre)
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

// MARK: - Native Today editorial feed

private struct TodayEditorialApp: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let developer: String
    let iconURL: URL?
    let appURL: URL?
}

private struct TodayEditorialStory: Identifiable {
    let id: String
    let title: String
    let summary: String
    let label: String
    let kind: String
    let artworkURL: URL?
    let destinationURL: URL?
    let apps: [TodayEditorialApp]
}

private enum TodayEditorialService {
    static func load(country: String) async throws -> [TodayEditorialStory] {
        let storefront = country.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard storefront.count == 2, storefront.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            throw ToolError.message(AppText.text("商店地区代码无效，无法加载今日推荐"))
        }
        // Apple App Store issues public storefront API tokens independently of
        // Apple ID sign-in. Do not scrape the website's short-lived HTML meta token:
        // it is not the App Store client's API token and can be rejected with 401.
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        var tokenComponents = URLComponents(string: "https://sf-api-token-service.itunes.apple.com/apiToken")!
        tokenComponents.queryItems = [
            URLQueryItem(name: "clientClass", value: "apple"),
            URLQueryItem(name: "clientId", value: "appstore"),
            URLQueryItem(name: "os", value: "iOS"),
            URLQueryItem(name: "osVersion", value: osVersion),
            URLQueryItem(name: "productVersion", value: "3.0"),
            URLQueryItem(name: "version", value: "2")
        ]
        let tokenHeaders = [
            "Accept": "application/json",
            "User-Agent": "AppStore/3.0 iOS/\(osVersion) model/iPhone",
            "X-Apple-Client-Application": "com.apple.AppStore"
        ]
        let (tokenData, _) = try await HTTPClient.shared.request(
            tokenComponents.url!,
            headers: tokenHeaders
        )
        guard let tokenObject = try JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
              let token = tokenObject["token"] as? String, !token.isEmpty else {
            throw ToolError.message(AppText.text("无法获取 Apple 今日推荐授权令牌"))
        }
        var components = URLComponents(string: "https://amp-api-edge.apps.apple.com/v1/editorial/\(storefront)/today")!
        components.queryItems = [
            URLQueryItem(name: "l", value: country.uppercased() == "CN" ? "zh-Hans" : Locale.current.language.languageCode?.identifier ?? "en"),
            URLQueryItem(name: "platform", value: "iphone"),
            URLQueryItem(name: "additionalPlatforms", value: "appletv,ipad,mac,watch"),
            URLQueryItem(name: "extend", value: "editorialArtwork,editorialVideo,minimumOSVersion"),
            URLQueryItem(name: "include[editorial-items]", value: "upsell")
        ]
        let (data, _) = try await HTTPClient.shared.request(
            components.url!,
            headers: ["Origin": "https://www.apple.com", "Authorization": "Bearer " + token,
                      "Accept": "application/json",
                      "User-Agent": "AppStore/3.0",
                      "X-Apple-Client-Application": "com.apple.AppStore"]
        )
        let root = try JSONSerialization.jsonObject(with: data)
        guard let rootObject = root as? [String: Any],
              let results = rootObject["results"] as? [String: Any],
              let days = results["data"] as? [[String: Any]] else {
            throw ToolError.message(AppText.text("Apple 今日推荐数据格式不正确"))
        }

        var stories: [TodayEditorialStory] = []
        for (index, item) in days.flatMap({ ($0["contents"] as? [[String: Any]]) ?? [] }).enumerated() {
            guard let attributes = item["attributes"] as? [String: Any] else { continue }
            let notes = attributes["editorialNotes"] as? [String: Any] ?? [:]
            let title = (notes["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { continue }

            let artwork = attributes["editorialArtwork"] as? [String: Any] ?? [:]
            let card = (artwork["generalCard"] as? [String: Any])
                ?? (artwork["dayCard"] as? [String: Any])
                ?? (artwork["storyCenteredStatic16x9"] as? [String: Any])
            let cover = imageURL(card?["url"] as? String, width: 1440, height: 1800)

            let relationship = item["relationships"] as? [String: Any] ?? [:]
            let cardContents = relationship["card-contents"] as? [String: Any] ?? [:]
            let appRows = cardContents["data"] as? [[String: Any]] ?? []
            let editorialApps = appRows.compactMap { raw -> TodayEditorialApp? in
                guard let appAttributes = raw["attributes"] as? [String: Any],
                      let appID = raw["id"] as? String, !appID.isEmpty,
                      let name = appAttributes["name"] as? String, !name.isEmpty else { return nil }
                let platformAttributes = appAttributes["platformAttributes"] as? [String: Any] ?? [:]
                let ios = platformAttributes["ios"] as? [String: Any] ?? [:]
                let artwork = ios["artwork"] as? [String: Any] ?? [:]
                let icon = imageURL(artwork["url"] as? String, width: 240, height: 240)
                let subtitle = (appAttributes["subtitle"] as? String)
                    ?? ((appAttributes["editorialNotes"] as? [String: Any])?["tagline"] as? String)
                    ?? (appAttributes["genreDisplayName"] as? String)
                    ?? ""
                return TodayEditorialApp(
                    id: appID,
                    name: name,
                    subtitle: subtitle,
                    developer: appAttributes["artistName"] as? String ?? "",
                    iconURL: icon,
                    appURL: (appAttributes["url"] as? String).flatMap(URL.init(string:))
                )
            }

            stories.append(TodayEditorialStory(
                id: item["id"] as? String ?? "today-\(index)",
                title: title,
                summary: (notes["short"] as? String) ?? (notes["tagline"] as? String) ?? "",
                label: (attributes["label"] as? String) ?? (notes["badge"] as? String) ?? "",
                kind: attributes["kind"] as? String ?? "",
                artworkURL: cover,
                destinationURL: (attributes["url"] as? String).flatMap(URL.init(string:)),
                apps: editorialApps
            ))
        }
        guard !stories.isEmpty else {
            throw ToolError.message(AppText.text("Apple 暂无今日推荐内容"))
        }
        return stories
    }

    private static func imageURL(_ template: String?, width: Int, height: Int) -> URL? {
        guard let template, !template.isEmpty else { return nil }
        let value = template
            .replacingOccurrences(of: "{w}", with: String(width))
            .replacingOccurrences(of: "{h}", with: String(height))
            .replacingOccurrences(of: "{c}", with: "fn")
            .replacingOccurrences(of: "{f}", with: "png")
        return URL(string: value)
    }
}

private struct EditorialAppDetailView: View {
    let appID: String
    let country: String
    @State private var app: StoreApp?
    @State private var loading = true
    @State private var issue: String?

    var body: some View {
        Group {
            if let app {
                AppDetailView(app: app)
            } else if loading {
                ProgressView("正在读取应用详情…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                    Text("暂时无法读取应用详情").font(.headline)
                    if let issue { Text(issue).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    Button("重试") { Task { await load() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            }
        }
        .task(id: "\(appID)-\(country)") { await load() }
    }

    @MainActor
    private func load() async {
        loading = true
        issue = nil
        defer { loading = false }
        do {
            let result = try await StoreService.lookup(ids: [appID], country: country).apps
            guard !Task.isCancelled else { return }
            app = result[appID]
            if app == nil { issue = AppText.text("该应用暂时无法从当前商店地区读取") }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            let editorialError = error.localizedDescription
            do {
                // The editorial AMP endpoint currently rejects unsigned token
                // requests on some devices (401). Keep Today usable with Apple's
                // public RSS chart until the editorial service is available again.
                let fallback = try await ChartService.apps(.free, platform: .iOS, country: country)
                guard !Task.isCancelled else { return }
                let cards = fallback.prefix(6).map { app in
                    TodayEditorialApp(
                        id: app.id,
                        name: app.name,
                        subtitle: app.displayCategory,
                        developer: "",
                        iconURL: app.iconURL,
                        appURL: nil
                    )
                }
                guard !cards.isEmpty else {
                    issue = editorialError
                    stories = []
                    return
                }
                stories = [TodayEditorialStory(
                    id: "today-fallback-\\(country.lowercased())",
                    title: "当前地区热门免费应用",
                    summary: "Apple 今日专题暂时无法连接（\\(editorialError)），以下内容暂时来自当前地区 App Store 免费榜。",
                    label: "免费榜 · 备用内容",
                    kind: "Collection",
                    artworkURL: nil,
                    destinationURL: nil,
                    apps: cards
                )]
                issue = nil
            } catch {
                if !Task.isCancelled {
                    issue = "今日专题：\\(editorialError)\\n免费榜备用数据：\\(error.localizedDescription)"
                    stories = []
                }
            }
        }
    }
}

struct TodayEditorialView: View {
    let country: String
    @State private var stories: [TodayEditorialStory] = []
    @State private var loading = true
    @State private var issue: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                Text("Today")
                    .font(.largeTitle.weight(.bold))
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                if loading && stories.isEmpty {
                    ProgressView("正在加载今日推荐…")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                } else if let issue, stories.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                        Text("暂时无法加载").font(.headline)
                        Text(issue).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("重试") { Task { await load() } }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 40)
                }

                ForEach(stories) { story in
                    storyContent(story)
                }
            }
            .padding(.bottom, 28)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("App Store")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatibleTopBarTrailing) {
                HStack(spacing: 14) {
                    Button { Task { await load() } } label: {
                        Image(systemName: "arrow.clockwise").frame(minWidth: 36, minHeight: 40)
                    }
                    .disabled(loading)
                    Link(destination: URL(string: "https://apps.apple.com/\(country.lowercased())/")!) {
                        Image(systemName: "safari").frame(minWidth: 36, minHeight: 40)
                    }
                }
            }
        }
        .task(id: country) { await load() }
    }

    @ViewBuilder
    private func storyContent(_ story: TodayEditorialStory) -> some View {
        if story.kind == "App", let app = story.apps.first {
            appStoryContent(story, app: app)
        } else if !story.apps.isEmpty {
            appListStoryContent(story)
        } else {
            editorialCollectionContent(story)
        }
    }

    private func appStoryContent(_ story: TodayEditorialStory, app: TodayEditorialApp) -> some View {
        VStack(spacing: 0) {
            appStoryArtwork(story)
            editorialAppSummaryRow(app)
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 20)
    }

    private func appStoryArtwork(_ story: TodayEditorialStory) -> some View {
        ZStack(alignment: .bottomLeading) {
            editorialArtwork(story.artworkURL)
                .frame(height: 420)
            LinearGradient(colors: [.clear, .black.opacity(0.72)],
                           startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 10) {
                if !story.label.isEmpty {
                    Text(story.label)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.78))
                }
                Text(story.title)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if !story.summary.isEmpty {
                    Text(story.summary)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(22)
        }
    }

    private func editorialAppSummaryRow(_ app: TodayEditorialApp) -> some View {
        HStack(spacing: 14) {
            AppIcon(url: app.iconURL, size: 58)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(app.subtitle.isEmpty ? app.developer : app.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            NavigationLink {
                EditorialAppDetailView(appID: app.id, country: country)
            } label: {
                Text("查看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .frame(height: 42)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func appListStoryContent(_ story: TodayEditorialStory) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !story.label.isEmpty {
                Text(story.label)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            Text(story.title)
                .font(.title.weight(.bold))
                .foregroundStyle(.primary)
            if !story.summary.isEmpty {
                Text(story.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(story.apps.prefix(6)) { app in
                editorialAppListRow(app)
            }
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 20)
    }

    private func editorialAppListRow(_ app: TodayEditorialApp) -> some View {
        NavigationLink {
            EditorialAppDetailView(appID: app.id, country: country)
        } label: {
            HStack(spacing: 14) {
                AppIcon(url: app.iconURL, size: 76)
                VStack(alignment: .leading, spacing: 5) {
                    Text(app.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(app.subtitle.isEmpty ? app.developer : app.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                Text("查看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 18)
                    .frame(height: 38)
                    .background(Color.accentColor.opacity(0.10), in: Capsule())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func editorialCollectionContent(_ story: TodayEditorialStory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            editorialArtwork(story.artworkURL)
                .frame(height: 260)
            Text(story.title)
                .font(.title2.weight(.bold))
            if !story.summary.isEmpty {
                Text(story.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let url = story.destinationURL {
                Link("查看专题", destination: url)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func editorialArtwork(_ url: URL?) -> some View {
        if let url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFill()
                case .empty: Rectangle().fill(Color(.tertiarySystemFill)).overlay(ProgressView())
                case .failure: Rectangle().fill(Color(.tertiarySystemFill))
                @unknown default: Rectangle().fill(Color(.tertiarySystemFill))
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()
        } else {
            Rectangle().fill(Color(.tertiarySystemFill))
                .overlay(Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.secondary))
        }
    }

    @MainActor
    private func load() async {
        loading = true
        issue = nil
        defer { loading = false }
        do {
            let result = try await TodayEditorialService.load(country: country)
            guard !Task.isCancelled else { return }
            stories = result
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}
