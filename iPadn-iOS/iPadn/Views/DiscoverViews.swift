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
                        title: "Today",
                        subtitle: "每日精选与编辑推荐",
                        symbol: "sparkles",
                        tint: Color(red: 0.98, green: 0.48, blue: 0.25),
                        section: "today",
                        identifier: "today"
                    )
                    categoryCard(
                        title: "Apps",
                        subtitle: "发现值得使用的应用",
                        symbol: "square.grid.2x2.fill",
                        tint: Color(red: 0.20, green: 0.55, blue: 0.92),
                        section: "apps",
                        identifier: "apps"
                    )
                    categoryCard(
                        title: "Games",
                        subtitle: "发现精彩游戏",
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
        return NavigationLink {
            switch section {
            case "today":
                TodayEditorialView(country: country)
            case "games":
                StoreEditorialCollectionView(title: "Games", subtitle: "探索精彩游戏", country: country, initialGenre: .games)
            default:
                StoreEditorialCollectionView(title: "Apps", subtitle: "发现好用的应用", country: country, initialGenre: .all)
            }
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


// MARK: - Native Apps and Games collections

/// Native App Store-style collection pages. They reuse the existing RSS chart
/// service and the app detail/download/favorite flows instead of embedding
/// Apple's website or creating a second app-detail implementation.
private struct StoreEditorialCollectionView: View {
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

private struct TodayEditorialStory: Identifiable {
    let id: String
    let title: String
    let summary: String
    let artworkURL: URL?
    let destinationURL: URL?
}

private enum TodayEditorialService {
    static func load(country: String) async throws -> [TodayEditorialStory] {
        guard let storefront = StoreService.storefrontID(forCountry: country) else {
            throw ToolError.message(AppText.text("暂不支持该地区的今日推荐"))
        }
        let (html, _) = try await HTTPClient.shared.request(
            URL(string: "https://apple.com/app-store/")!,
            headers: ["Origin": "https://apple.com"]
        )
        guard let page = String(data: html, encoding: .utf8),
              let tokenRange = page.range(of: #"(?<=<meta property="apple-app-token" content=")[A-Za-z0-9._-]+"#, options: .regularExpression) else {
            throw ToolError.message(AppText.text("无法获取 Apple 推荐内容授权"))
        }
        let token = String(page[tokenRange])
        var components = URLComponents(string: "https://amp-api.apps.apple.com/v1/editorial/\(storefront)/today")!
        components.queryItems = [
            URLQueryItem(name: "l", value: country.uppercased() == "CN" ? "zh-Hans" : Locale.current.language.languageCode?.identifier ?? "en"),
            URLQueryItem(name: "platform", value: "iphone"),
            URLQueryItem(name: "additionalPlatforms", value: "ipad"),
            URLQueryItem(name: "sparseLimit", value: "42")
        ]
        let (data, _) = try await HTTPClient.shared.request(
            components.url!,
            headers: ["Origin": "https://apple.com", "Authorization": "Bearer " + token, "Accept": "application/json"]
        )
        let root = try JSONSerialization.jsonObject(with: data)
        let objects = collectContents(from: root)
        var stories: [TodayEditorialStory] = []
        for (index, item) in objects.enumerated() {
            guard let attributes = item["attributes"] as? [String: Any] else { continue }
            let notes = attributes["editorialNotes"] as? [String: Any] ?? [:]
            let title = (notes["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { continue }
            let summary = (notes["short"] as? String) ?? (notes["tagline"] as? String) ?? ""
            let artwork = attributes["editorialArtwork"] as? [String: Any]
            let card = (artwork?["generalCard"] as? [String: Any]) ?? (artwork?["dayCard"] as? [String: Any]) ?? (artwork?["storyCenteredStatic16x9"] as? [String: Any])
            let template = card?["url"] as? String
            let imageString = template?
                .replacingOccurrences(of: "{w}", with: "960")
                .replacingOccurrences(of: "{h}", with: "1266")
                .replacingOccurrences(of: "{c}", with: "fn")
                .replacingOccurrences(of: "{f}", with: "png")
            let link = (attributes["url"] as? String) ?? (item["href"] as? String)
            stories.append(TodayEditorialStory(
                id: (item["id"] as? String) ?? "today-\(index)",
                title: title,
                summary: summary,
                artworkURL: imageString.flatMap(URL.init(string:)),
                destinationURL: link.flatMap(URL.init(string:))
            ))
        }
        guard !stories.isEmpty else { throw ToolError.message(AppText.text("Apple 暂无今日推荐内容")) }
        return stories
    }

    private static func collectContents(from value: Any) -> [[String: Any]] {
        guard let root = value as? [String: Any],
              let results = root["results"] as? [String: Any],
              let days = results["data"] as? [[String: Any]] else { return [] }
        return days.flatMap { ($0["contents"] as? [[String: Any]]) ?? [] }
    }
}

private struct TodayEditorialView: View {
    let country: String
    @State private var stories: [TodayEditorialStory] = []
    @State private var loading = true
    @State private var issue: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if loading && stories.isEmpty {
                    ProgressView("正在加载今日推荐…").frame(maxWidth: .infinity).padding(.top, 48)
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
                    if let url = story.destinationURL {
                        NavigationLink {
                            WebBrowserView(url: url, embedded: true)
                        } label: {
                            storyContent(story)
                        }
                        .buttonStyle(.plain)
                    } else {
                        storyContent(story)
                    }
                }
            }
            .padding(.vertical, 16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Today")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: country) { await load() }
    }

    @ViewBuilder
    private func storyContent(_ story: TodayEditorialStory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let imageURL = story.artworkURL {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    case .empty: Rectangle().fill(Color(.tertiarySystemFill)).overlay(ProgressView())
                    case .failure: Rectangle().fill(Color(.tertiarySystemFill))
                    @unknown default: Rectangle().fill(Color(.tertiarySystemFill))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 230)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 18))
            }
            Text(story.title).font(.title2.bold()).foregroundStyle(.primary)
            if !story.summary.isEmpty {
                Text(story.summary).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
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
