import Foundation

/// App Store top charts, from Apple's public RSS feeds.
enum AppChart: String, CaseIterable, Identifiable {
    case free, paid, grossing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .free: return AppText.text("免费榜")
        case .paid: return AppText.text("付费榜")
        case .grossing: return AppText.text("畅销榜")
        }
    }
    var symbol: String {
        switch self {
        case .free: return "arrow.down.app"
        case .paid: return "dollarsign.circle"
        case .grossing: return "chart.line.uptrend.xyaxis"
        }
    }
    /// The feed's name for a platform; Apple TV has no chart feed.
    func feed(_ platform: AppPlatform) -> String? {
        let kind: String
        switch self { case .free: kind = "free"; case .paid: kind = "paid"; case .grossing: kind = "grossing" }
        switch platform {
        case .iOS: return "top\(kind)applications"
        case .iPadOS: return "top\(kind)ipadapplications"
        case .macOS: return "top\(kind)macapps"
        case .tvOS: return nil
        }
    }
}

/// App Store categories offered as chart filters (iPhone and iPad charts).
enum ChartGenre: Int, CaseIterable, Identifiable {
    case all = 0
    case business = 6000
    case weather = 6001
    case utilities = 6002
    case travel = 6003
    case sports = 6004
    case social = 6005
    case reference = 6006
    case productivity = 6007
    case photo = 6008
    case news = 6009
    case navigation = 6010
    case music = 6011
    case lifestyle = 6012
    case health = 6013
    case games = 6014
    case finance = 6015
    case entertainment = 6016
    case education = 6017
    case books = 6018
    case medical = 6020
    case food = 6023
    case shopping = 6024

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .all: return AppText.text("全部")
        case .business: return AppText.text("商务")
        case .weather: return AppText.text("天气")
        case .utilities: return AppText.text("工具")
        case .travel: return AppText.text("旅游")
        case .sports: return AppText.text("体育")
        case .social: return AppText.text("社交")
        case .reference: return AppText.text("参考")
        case .productivity: return AppText.text("效率")
        case .photo: return AppText.text("摄影与录像")
        case .news: return AppText.text("新闻")
        case .navigation: return AppText.text("导航")
        case .music: return AppText.text("音乐")
        case .lifestyle: return AppText.text("生活")
        case .health: return AppText.text("健康健美")
        case .games: return AppText.text("游戏")
        case .finance: return AppText.text("财务")
        case .entertainment: return AppText.text("娱乐")
        case .education: return AppText.text("教育")
        case .books: return AppText.text("图书")
        case .medical: return AppText.text("医疗")
        case .food: return AppText.text("美食佳饮")
        case .shopping: return AppText.text("购物")
        }
    }
}

enum ChartService {
    /// The ranked App IDs of a chart, best first (at most 100).
    static func ids(_ chart: AppChart, platform: AppPlatform, country: String, genre: ChartGenre = .all) async throws -> [String] {
        guard let feed = chart.feed(platform) else { return [] }
        let genrePart = genre == .all || platform == .macOS ? "" : "/genre=\(genre.rawValue)"
        guard let url = URL(string: "https://itunes.apple.com/\(country.lowercased())/rss/\(feed)/limit=100\(genrePart)/json") else { return [] }
        let (data, _) = try await HTTPClient.shared.request(url, headers: ["Accept": "application/json"])
        return parse(data)
    }

    /// Entry IDs in order; one entry arrives as an object, none as no key.
    static func parse(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let feed = json["feed"] as? [String: Any] else { return [] }
        let entries: [[String: Any]]
        if let list = feed["entry"] as? [[String: Any]] { entries = list }
        else if let one = feed["entry"] as? [String: Any] { entries = [one] }
        else { entries = [] }
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let id = ((entry["id"] as? [String: Any])?["attributes"] as? [String: Any])?["im:id"] as? String,
                  UInt64(id) != nil, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    /// Keeps Apple's original rank positions when a storefront lookup omits an app.
    /// The missing listing is still omitted, but later apps must not be renumbered.
    static func orderedResults(ids: [String], found: [String: StoreApp]) -> (apps: [StoreApp], ranks: [String: Int]) {
        var apps: [StoreApp] = []
        var ranks: [String: Int] = [:]
        for (index, id) in ids.enumerated() {
            guard let app = found[id] else { continue }
            apps.append(app)
            ranks[id] = index + 1
        }
        return (apps, ranks)
    }

    /// The chart's apps with their full store listing, in chart order.
    static func rankedApps(_ chart: AppChart, platform: AppPlatform, country: String, genre: ChartGenre = .all) async throws -> (apps: [StoreApp], ranks: [String: Int]) {
        let ids = try await ids(chart, platform: platform, country: country, genre: genre)
        guard !ids.isEmpty else { return ([], [:]) }
        let found = try await StoreService.lookup(ids: ids, country: country).apps
        return orderedResults(ids: ids, found: found)
    }

    static func apps(_ chart: AppChart, platform: AppPlatform, country: String, genre: ChartGenre = .all) async throws -> [StoreApp] {
        try await rankedApps(chart, platform: platform, country: country, genre: genre).apps
    }
}
