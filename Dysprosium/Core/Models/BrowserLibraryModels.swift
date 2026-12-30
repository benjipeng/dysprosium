import Foundation

public struct BrowserFavoriteFolder: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var parentID: String?
    public var title: String
    public var sortOrder: Double
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        parentID: String? = nil,
        title: String,
        sortOrder: Double = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.parentID = parentID
        self.title = title
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, parentID, title, sortOrder, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.parentID = try c.decodeIfPresent(String.self, forKey: .parentID)
        self.title = try c.decode(String.self, forKey: .title)
        self.sortOrder = try c.decodeIfPresent(Double.self, forKey: .sortOrder) ?? 0
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

public struct BrowserBookmark: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var urlString: String
    public var symbolName: String
    public var folderID: String?
    public var sortOrder: Double

    public init(
        id: String = UUID().uuidString,
        title: String,
        urlString: String,
        symbolName: String = "globe",
        folderID: String? = nil,
        sortOrder: Double = 0
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.symbolName = symbolName
        self.folderID = folderID
        self.sortOrder = sortOrder
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, urlString, symbolName, folderID, sortOrder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.urlString = try c.decode(String.self, forKey: .urlString)
        self.symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName) ?? "globe"
        self.folderID = try c.decodeIfPresent(String.self, forKey: .folderID)
        self.sortOrder = try c.decodeIfPresent(Double.self, forKey: .sortOrder) ?? 0
    }

    public var displayHost: String {
        if let host = URL(string: urlString)?.host() {
            let normalized = LiveContainerEnvironment.HostNormalizer.normalize(host)
            return normalized.isEmpty ? host : normalized
        }
        return urlString
    }
}

public struct BrowserHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var urlString: String
    public var visitedAt: Date

    public init(id: String = UUID().uuidString, title: String, urlString: String, visitedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.visitedAt = visitedAt
    }

    public var displayHost: String {
        if let host = URL(string: urlString)?.host() {
            let normalized = LiveContainerEnvironment.HostNormalizer.normalize(host)
            return normalized.isEmpty ? host : normalized
        }
        return urlString
    }
}

public struct RecentlyClosedTab: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let urlString: String
    public let title: String
    public let closedAt: Date

    public init(id: UUID = UUID(), urlString: String, title: String, closedAt: Date = Date()) {
        self.id = id
        self.urlString = urlString
        self.title = title
        self.closedAt = closedAt
    }

    public var displayHost: String {
        if let host = URL(string: urlString)?.host() {
            let normalized = LiveContainerEnvironment.HostNormalizer.normalize(host)
            return normalized.isEmpty ? host : normalized
        }
        return urlString
    }
}

public struct WebsiteDataDomainSummary: Identifiable, Equatable, Sendable {
    public var id: String { displayName }
    public let displayName: String
    public let dataTypes: Set<String>
    public let hasCookies: Bool
    public let hasStorage: Bool
    public let hasCache: Bool

    public init(
        displayName: String,
        dataTypes: Set<String>,
        hasCookies: Bool,
        hasStorage: Bool,
        hasCache: Bool
    ) {
        self.displayName = displayName
        self.dataTypes = dataTypes
        self.hasCookies = hasCookies
        self.hasStorage = hasStorage
        self.hasCache = hasCache
    }
}

public struct BrowserStorageFootprint: Equatable, Sendable {
    public let historySQLiteBytes: UInt64
    public let faviconCacheBytes: UInt64
    public let webKitCacheBytes: UInt64
    public let stagingTempBytes: UInt64
    public let websiteDomainCount: Int
    public let totalBytes: UInt64

    public init(
        historySQLiteBytes: UInt64,
        faviconCacheBytes: UInt64,
        webKitCacheBytes: UInt64,
        stagingTempBytes: UInt64,
        websiteDomainCount: Int,
        totalBytes: UInt64? = nil
    ) {
        self.historySQLiteBytes = historySQLiteBytes
        self.faviconCacheBytes = faviconCacheBytes
        self.webKitCacheBytes = webKitCacheBytes
        self.stagingTempBytes = stagingTempBytes
        self.websiteDomainCount = websiteDomainCount
        self.totalBytes = totalBytes ?? (historySQLiteBytes &+ faviconCacheBytes &+ webKitCacheBytes &+ stagingTempBytes)
    }
}

public struct BrowsingClearReport: Equatable, Sendable {
    public let bytesReclaimed: UInt64
    public let historyEntriesRemoved: Int
    public let websiteRecordsRemoved: Int
    public let cookiesRemoved: Int
    public let temporaryBytesReclaimed: UInt64
    public let closedTabCount: Int

    public init(
        bytesReclaimed: UInt64 = 0,
        historyEntriesRemoved: Int = 0,
        websiteRecordsRemoved: Int = 0,
        cookiesRemoved: Int = 0,
        temporaryBytesReclaimed: UInt64 = 0,
        closedTabCount: Int = 0
    ) {
        self.bytesReclaimed = bytesReclaimed
        self.historyEntriesRemoved = historyEntriesRemoved
        self.websiteRecordsRemoved = websiteRecordsRemoved
        self.cookiesRemoved = cookiesRemoved
        self.temporaryBytesReclaimed = temporaryBytesReclaimed
        self.closedTabCount = closedTabCount
    }
}
