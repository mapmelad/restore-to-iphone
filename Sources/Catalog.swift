import Foundation

struct CatalogApp: Decodable, Identifiable {
    let id: Int64
    let name: String
    var bundleID: String? = nil
    var aliases: [String]? = nil
    var homeScreenName: String? = nil
    var recoveryVersionID: String? = nil
    var artworkID: Int64? = nil
    var release: CatalogRelease? = nil

    static func newestFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.release?.date ?? "") > (rhs.release?.date ?? "")
    }
}

struct CatalogRelease: Decodable {
    // ISO dates retain the precision supported by the source: year, month, or day.
    let date: String
    let source: URL

    var label: String {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard let year = parts.first, parts.count > 1 else { return date }
        let calendar = Calendar(identifier: .gregorian)
        let day = parts.count == 3 ? parts[2] : 1
        guard let value = calendar.date(from: DateComponents(year: year, month: parts[1], day: day)) else {
            return date
        }
        let style = Date.FormatStyle(locale: Locale(identifier: "ru_RU"))
        if parts.count == 3 {
            return value.formatted(style.day().month(.abbreviated).year())
        }
        return value.formatted(style.month(.wide).year())
    }
}

enum CatalogAvailability {
    case checking
    case available
    case noLicense
    case unavailable
    case unknown

    var blocksInstallation: Bool {
        self == .noLicense || self == .unavailable
    }
}

enum CatalogFilter: String, CaseIterable {
    case all = "Все"
    case available = "Доступно мне"
}

enum CatalogCategory: String, CaseIterable, Decodable {
    case social
    case banks
    case marketplace
    case other
    case finance
    case games
    case streaming

    var title: String {
        switch self {
        case .social: "Соцсети"
        case .banks: "Банки"
        case .marketplace: "Покупки"
        case .other: "Другое"
        case .finance: "Финансы"
        case .games: "Игры"
        case .streaming: "Кино и музыка"
        }
    }
}

struct CatalogGroup: Decodable, Identifiable {
    let title: String
    let category: CatalogCategory
    let aliases: [String]
    let artworkID: Int64?
    let apps: [CatalogApp]

    var id: String { title }
    var isGroup: Bool { apps.count > 1 }

    func matching(_ query: String, id: Int64?) -> [CatalogApp] {
        if let id { return apps.filter { $0.id == id } }
        if query.isEmpty || Catalog.matches(query, in: [title] + aliases) { return apps }
        return apps.filter {
            Catalog.matches(query, in: [title, $0.name, $0.homeScreenName ?? "", $0.bundleID ?? ""] + aliases + ($0.aliases ?? []))
        }
    }
}

enum Catalog {
    static let groups: [CatalogGroup] = {
        guard let url = Bundle.main.url(forResource: "Catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let groups = try? JSONDecoder().decode([CatalogGroup].self, from: data) else { return [] }
        return groups
    }()

    static let apps = groups.flatMap(\.apps)
    static let scanOrder = groups.compactMap { $0.apps.first } + groups.flatMap { $0.apps.dropFirst() }

    static func results(query: String) -> [CatalogApp] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = AppTools.storeID(query)
        return groups.flatMap { $0.matching(query, id: id) }
    }

    static func matches(_ query: String, in fields: [String]) -> Bool {
        let words = normalize(query).split(separator: " ")
        guard !words.isEmpty else { return false }
        let combined = fields.map(normalize).joined(separator: " ")
        return words.allSatisfy(combined.contains)
    }

    private static func normalize(_ input: String) -> String {
        input.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "ru"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}
