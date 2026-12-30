import Foundation

/// Authenticated browser download handoff payload produced by `WKNavigationDelegate` or context menus.
public struct BrowserDownloadRequest: Sendable {
    public let url: URL
    public let suggestedFilename: String?
    public let expectedBytes: Int64?
    public let headers: [String: String]
    public let sourceDomain: String?
    public let sourceProfileID: String?

    public init(
        url: URL,
        suggestedFilename: String? = nil,
        expectedBytes: Int64? = nil,
        headers: [String: String] = [:],
        sourceDomain: String? = nil,
        sourceProfileID: String? = nil
    ) {
        self.url = url
        self.suggestedFilename = suggestedFilename
        self.expectedBytes = expectedBytes
        self.headers = headers
        self.sourceDomain = sourceDomain
        self.sourceProfileID = sourceProfileID
    }
}

/// Structured page navigation failure surfaced to the browser workspace overlay.
public struct WebLoadError: Equatable, Sendable {
    public let urlString: String
    public let domain: String
    public let code: Int
    public let localizedDescription: String
    public let isTLSFailure: Bool

    public init(
        urlString: String,
        domain: String,
        code: Int,
        localizedDescription: String,
        isTLSFailure: Bool
    ) {
        self.urlString = urlString
        self.domain = domain
        self.code = code
        self.localizedDescription = localizedDescription
        self.isTLSFailure = isTLSFailure
    }
}

/// Lightweight summary of a `WKBackForwardListItem` keyed by relative offset (`-1, -2...` or `+1, +2...`).
public struct WebBackForwardItemSummary: Identifiable, Hashable, Sendable {
    public let id: Int
    public let title: String
    public let url: URL

    public init(id: Int, title: String, url: URL) {
        self.id = id
        self.title = title
        self.url = url
    }
}

/// Honest per-page Shield telemetry (updated only on commit, popup block, or >= 500 ms batched deltas).
public struct PageShieldStats: Equatable, Sendable {
    public var blockedPopupCount: Int
    public var appliedScriptletCount: Int
    public var hiddenCosmeticCount: Int
    public var blockedResourceCount: Int
    public var blockedResourceHosts: [String: Int]
    public var lastBlockedPopupURL: URL?

    public var totalBlockedCount: Int {
        blockedPopupCount + hiddenCosmeticCount + blockedResourceCount
    }

    public init(
        blockedPopupCount: Int = 0,
        appliedScriptletCount: Int = 0,
        hiddenCosmeticCount: Int = 0,
        blockedResourceCount: Int = 0,
        blockedResourceHosts: [String: Int] = [:],
        lastBlockedPopupURL: URL? = nil
    ) {
        self.blockedPopupCount = blockedPopupCount
        self.appliedScriptletCount = appliedScriptletCount
        self.hiddenCosmeticCount = hiddenCosmeticCount
        self.blockedResourceCount = blockedResourceCount
        self.blockedResourceHosts = blockedResourceHosts
        self.lastBlockedPopupURL = lastBlockedPopupURL
    }
}

public enum ElementPickerMode: String, Equatable, Sendable {
    case zapper
    case picker
}

public struct ElementPickerState: Equatable, Sendable {
    public var mode: ElementPickerMode
    public var selector: String
    public var matchCount: Int
    public var canStepParent: Bool
    public var canStepChild: Bool
    public var zappedCount: Int

    public init(
        mode: ElementPickerMode,
        selector: String = "",
        matchCount: Int = 0,
        canStepParent: Bool = false,
        canStepChild: Bool = false,
        zappedCount: Int = 0
    ) {
        self.mode = mode
        self.selector = selector
        self.matchCount = matchCount
        self.canStepParent = canStepParent
        self.canStepChild = canStepChild
        self.zappedCount = zappedCount
    }
}
