import CryptoKit
import Foundation
import Observation
import WebKit

/// Persisted metadata for an external, community-maintained content-blocking filter subscription.
public struct FilterSubscription: Identifiable, Codable, Hashable, Sendable {
    public enum Category: String, Codable, CaseIterable, Sendable {
        case ads = "Ads & Trackers"
        case regional = "Chinese & Regional"
        case privacy = "Privacy & Telemetry"
        case security = "Malware & Badware"
        case popups = "Popups & Annoyances"
        case antiAdblock = "Anti-Adblock Bypass"
        case custom = "Custom List"

        public var localizedTitle: String {
            switch self {
            case .ads: return L("Ads & Trackers")
            case .regional: return L("Chinese & Regional")
            case .privacy: return L("Privacy & Telemetry")
            case .security: return L("Malware & Badware")
            case .popups: return L("Popups & Annoyances")
            case .antiAdblock: return L("Anti-Adblock Bypass")
            case .custom: return L("Custom List")
            }
        }
    }

    public var localizedTitle: String {
        guard isBuiltInSeed else { return title }
        switch id {
        case "ubol-core": return L("uBlock Origin Lite · Core Filters")
        case "adguard-ios-base": return L("AdGuard Base + EasyList (iOS)")
        case "adguard-ios-chinese": return L("AdGuard Chinese Filter (iOS)")
        case "cjx-annoyance": return L("CJX's Annoyance List")
        case "ubo-privacy": return L("uBlock Origin · Privacy")
        case "adguard-ios-tracking": return L("AdGuard Tracking Protection (iOS)")
        case "ubo-badware": return L("uBlock Origin · Badware Risks")
        case "ubol-annoyances": return L("uBlock Origin Lite · Popups & Overlays")
        case "adguard-ios-annoyances": return L("AdGuard Popups & Annoyances (iOS)")
        case "easylist-anti-adblock": return L("Anti-Adblock Warning Removal")
        case "ubo-unbreak": return L("uBlock Origin · Unbreak")
        case "ubo-quick-fixes": return L("uBlock Origin · Quick Fixes")
        case "adguard-ios-mobile": return L("AdGuard Mobile Ads Filter (iOS)")
        case "adguard-ios-cookies": return L("AdGuard Cookie Notices (iOS)")
        case "adguard-ios-social": return L("AdGuard Social Media Widgets (iOS)")
        case "peter-lowe-blocklist": return L("Peter Lowe's Ad & Tracking Server List")
        default: return title
        }
    }

    public var localizedSubtitle: String {
        guard isBuiltInSeed else { return subtitle }
        switch id {
        case "ubol-core": return L("uBOL-home MV3 network & video ad ruleset")
        case "adguard-ios-base": return L("WebKit-optimized global ad & pre-roll filter feed")
        case "adguard-ios-chinese": return L("WebKit-optimized domestic ad SDKs & 'Open in App' overlays")
        case "cjx-annoyance": return L("Removes Chinese self-promo banners, QR prompts & nags")
        case "ubo-privacy": return L("Blocks telemetry beacons, session replay & analytics scripts")
        case "adguard-ios-tracking": return L("WebKit-optimized tracker, pixel & fingerprinting defense")
        case "ubo-badware": return L("Blocks known malware, phishing & browser-mining hosts")
        case "ubol-annoyances": return L("uBOL-home popunder, modal & overlay shield")
        case "adguard-ios-annoyances": return L("Blocks hostile popups ($popup) & floating banners")
        case "easylist-anti-adblock": return L("Community rules bypassing anti-adblock walls")
        case "ubo-unbreak": return L("Scriptlets fixing broken media players & anti-adblock walls")
        case "ubo-quick-fixes": return L("Rapid-response anti-adblock & video player scriptlets")
        case "adguard-ios-mobile": return L("Optional mobile WAP/banner ad network rules")
        case "adguard-ios-cookies": return L("Optional GDPR / EU cookie consent banner suppressor")
        case "adguard-ios-social": return L("Optional third-party share buttons & social embed blocker")
        case "peter-lowe-blocklist": return L("Optional compact host-level ad & tracker domain list")
        default: return subtitle
        }
    }

    public enum Format: String, Codable, Sendable {
        case dnrJSON
        case abpFilterList
    }

    public let id: String
    public var title: String
    public var subtitle: String
    public var sourceURL: URL
    public var category: Category
    public var format: Format
    public var maxRuleBudget: Int
    public var isEnabled: Bool
    public var isBuiltInSeed: Bool
    public var etag: String?
    public var lastModified: String?
    public var lastSyncedAt: Date?
    public var compiledRuleCount: Int
    public var lastError: String?
    public var isTrusted: Bool

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, sourceURL, category, format, maxRuleBudget
        case isEnabled, isBuiltInSeed, etag, lastModified, lastSyncedAt
        case compiledRuleCount, lastError, isTrusted
    }

    public init(
        id: String,
        title: String,
        subtitle: String,
        sourceURL: URL,
        category: Category,
        format: Format,
        maxRuleBudget: Int = 18_000,
        isEnabled: Bool = true,
        isBuiltInSeed: Bool = false,
        etag: String? = nil,
        lastModified: String? = nil,
        lastSyncedAt: Date? = nil,
        compiledRuleCount: Int = 0,
        lastError: String? = nil,
        isTrusted: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sourceURL = sourceURL
        self.category = category
        self.format = format
        self.maxRuleBudget = maxRuleBudget
        self.isEnabled = isEnabled
        self.isBuiltInSeed = isBuiltInSeed
        self.etag = etag
        self.lastModified = lastModified
        self.lastSyncedAt = lastSyncedAt
        self.compiledRuleCount = compiledRuleCount
        self.lastError = lastError
        self.isTrusted = isTrusted ?? isBuiltInSeed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decode(String.self, forKey: .subtitle)
        sourceURL = try c.decode(URL.self, forKey: .sourceURL)
        category = try c.decode(Category.self, forKey: .category)
        format = try c.decode(Format.self, forKey: .format)
        maxRuleBudget = try c.decode(Int.self, forKey: .maxRuleBudget)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        isBuiltInSeed = try c.decode(Bool.self, forKey: .isBuiltInSeed)
        etag = try c.decodeIfPresent(String.self, forKey: .etag)
        lastModified = try c.decodeIfPresent(String.self, forKey: .lastModified)
        lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        compiledRuleCount = try c.decode(Int.self, forKey: .compiledRuleCount)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        isTrusted = try c.decodeIfPresent(Bool.self, forKey: .isTrusted) ?? isBuiltInSeed
    }
}

/// Per-site shield protection tier stored in `SiteRuleRecord.shieldMode` (`0` = inherit global).
public enum SiteShieldTier: Int, CaseIterable, Codable, Sendable {
    case off = -1
    case standard = 1
    case aggressive = 2

    public var isEnabled: Bool { self != .off }
    public var isAggressive: Bool { self == .aggressive }
}

/// Subscription lifecycle & `WKContentRuleListStore` orchestrator.
/// Delegates CPU-bound DNR/ABP parsing to `WebKitRuleCompiler` (`nonisolated` background execution)
/// and injects scripts from `BrowserInjectedScripts`.
@Observable
@MainActor
public final class CleanroomContentBlocker {
    public enum CosmeticTier: Equatable, Sendable {
        case full          // network + genericCosmetic + specificCosmetic
        case specificOnly  // $generichide: network + specificCosmetic
        case genericOnly   // $specifichide: network + genericCosmetic
        case none          // $elemhide / $document: network only
    }

    public enum PopupDecision: Equatable, Sendable {
        case allow
        case block
        case noMatch
    }

    public struct UserRulesValidationSummary: Equatable, Sendable {
        public let totalNonCommentLines: Int
        public let compiledCount: Int
        public let unsupportedLines: [String]

        public init(totalNonCommentLines: Int, compiledCount: Int, unsupportedLines: [String]) {
            self.totalNonCommentLines = totalNonCommentLines
            self.compiledCount = compiledCount
            self.unsupportedLines = unsupportedLines
        }
    }

    public struct URLSanitizationResult: Equatable, Sendable {
        public let sanitizedURL: URL
        public let strippedParamCount: Int
        public let didSkipRedirect: Bool

        public init(sanitizedURL: URL, strippedParamCount: Int, didSkipRedirect: Bool) {
            self.sanitizedURL = sanitizedURL
            self.strippedParamCount = strippedParamCount
            self.didSkipRedirect = didSkipRedirect
        }
    }

    public static let shared = CleanroomContentBlocker()
    public typealias CompiledRuleBuckets = WebKitRuleCompiler.CompiledRuleBuckets

    public private(set) var subscriptions: [FilterSubscription] = []
    public private(set) var compiledNetworkLists: [WKContentRuleList] = []
    public private(set) var compiledGenericCosmeticLists: [WKContentRuleList] = []
    public private(set) var compiledSpecificCosmeticLists: [WKContentRuleList] = []
    public private(set) var compiledUserRuleList: WKContentRuleList? = nil
    public private(set) var compiledLists: [WKContentRuleList] = []
    /// Monotonically incremented whenever `compiledLists` changes so `CleanroomWebKitSession`
    /// only re-attaches `WKContentRuleList` bytecode when the effective list actually changed.
    public private(set) var compiledListsGeneration: UInt64 = 0
    /// Monotonically incremented whenever `compiledUserRuleList` changes so sessions can perform
    /// surgical user-rule swaps without re-attaching community `WKContentRuleList` bytecode.
    public private(set) var userRuleListGeneration: UInt64 = 0
    public private(set) var compiledScriptletRules: [WebKitRuleCompiler.CompiledScriptletRule] = []
    public private(set) var compiledCSSInjectionRules: [WebKitRuleCompiler.CompiledCSSInjectionRule] = []
    public private(set) var compiledProceduralRules: [WebKitRuleCompiler.CompiledProceduralRule] = []
    public private(set) var compiledHostFlags = WebKitRuleCompiler.PersistedHostFlags()
    public private(set) var userRulesText: String = ""
    public private(set) var userRulesActiveCount: Int = 0
    public private(set) var compiledCSSInjectionCount: Int = 0
    public private(set) var compiledProceduralRuleCount: Int = 0
    public private(set) var compiledURLHygieneRuleCount: Int = 0
    /// Computed on demand (never pinned in RAM or read from disk at cold launch).
    public var compiledScriptletRuntimeSource: String {
        BrowserInjectedScripts.buildScriptletRuntimeScript(rules: compiledScriptletRules)
    }
    public private(set) var activeRuleCount: Int = 0
    public private(set) var isSyncing: Bool = false
    public private(set) var lastGlobalSyncDate: Date?
    /// Normalized hostnames (lowercase, leading `www.` stripped) where Content Shield is paused
    /// while keeping media stream capture active.
    public private(set) var bypassedHosts: Set<String> = []

    private struct ScriptInstallState: Equatable {
        let signature: String
        let compiledListsGeneration: UInt64
        let userRuleListGeneration: UInt64
        let runtimeSnapshotGeneration: UInt64
    }

    private struct AttachedControllerEntry {
        weak var controller: WKUserContentController?
        var profileID: String?
        var isEnabledProvider: @MainActor () -> Bool
        var currentHostProvider: @MainActor () -> String?
        var fingerprintSeedProvider: @MainActor () -> String?
        var userAgentProfileProvider: @MainActor () -> BrowserUserAgentProfile?
        var autoWebPageDarkModeProvider: @MainActor () -> Bool?
        var storedExplicitSeedOverride: String?
        var lastMaskFoldableScreenOverride: Bool?
        var lastUserAgentProfile: BrowserUserAgentProfile?
        var lastAutoWebPageDarkMode: Bool?
        var lastAppliedRuleListEnabled: Bool?
        var lastAppliedRuleListGeneration: UInt64?
        var lastAppliedUserRuleListGeneration: UInt64?
        weak var lastAppliedUserRuleList: WKContentRuleList?
        var lastAppliedCosmeticTier: CosmeticTier?
        var lastInstalledScriptState: ScriptInstallState?
    }

    private final class SubframeHostTracker {
        var currentMainHost: String?
        var injectedHosts: Set<String> = []
        var injectedSourceHashes: Set<UInt64> = []
        var baseSourceHashes: Set<UInt64> = []
        var baseScripts: [WKUserScript] = []
        var subframeScripts: [(host: String, sourceHash: UInt64, script: WKUserScript)] = []
        var installedScriptState: ScriptInstallState?
    }

    private struct CompiledPopupMatcher: Sendable {
        let rule: WebKitRuleCompiler.CompiledPopupRule
        let matchAllURLs: Bool
        let anchoredTargetHost: String?
        let regex: NSRegularExpression?

        func matches(
            targetURLString: String,
            targetHost: String?,
            sourceHost: String?,
            isThirdParty: Bool
        ) -> Bool {
            if let ruleTP = rule.thirdParty, ruleTP != isThirdParty {
                return false
            }
            if !rule.positiveDomains.isEmpty {
                guard let sourceHost else { return false }
                let matchedPositive = rule.positiveDomains.contains { dom in
                    if dom.hasSuffix(".*") {
                        return DomainNormalizer.host(sourceHost, matchesWildcardTLD: dom)
                    }
                    return sourceHost == dom || sourceHost.hasSuffix(".\(dom)")
                }
                if !matchedPositive { return false }
            }
            if !rule.excludedDomains.isEmpty, let sourceHost {
                let matchedExcluded = rule.excludedDomains.contains { ex in
                    if ex.hasSuffix(".*") {
                        return DomainNormalizer.host(sourceHost, matchesWildcardTLD: ex)
                    }
                    return sourceHost == ex || sourceHost.hasSuffix(".\(ex)")
                }
                if matchedExcluded { return false }
            }
            if matchAllURLs {
                return true
            }
            if let anchoredTargetHost {
                guard let targetHost else { return false }
                if anchoredTargetHost.hasSuffix(".*") {
                    return DomainNormalizer.host(targetHost, matchesWildcardTLD: anchoredTargetHost)
                }
                return targetHost == anchoredTargetHost || targetHost.hasSuffix(".\(anchoredTargetHost)")
            }
            if let regex {
                let range = NSRange(targetURLString.startIndex..<targetURLString.endIndex, in: targetURLString)
                return regex.firstMatch(in: targetURLString, range: range) != nil
            }
            return false
        }
    }

    private struct PopupMatcherBucket: Sendable {
        var byTargetHost: [String: [Int]] = [:]
        var byTargetWildcard: [String: [Int]] = [:]
        var bySourceHost: [String: [Int]] = [:]
        var bySourceWildcard: [String: [Int]] = [:]
        var globalFallbacks: [Int] = []
    }

    private struct PopupIndexSnapshot: Sendable {
        static let empty = PopupIndexSnapshot(
            allowMatchers: [],
            blockMatchers: [],
            allowBucket: PopupMatcherBucket(),
            blockBucket: PopupMatcherBucket()
        )
        let allowMatchers: [CompiledPopupMatcher]
        let blockMatchers: [CompiledPopupMatcher]
        let allowBucket: PopupMatcherBucket
        let blockBucket: PopupMatcherBucket
    }

    private struct CompiledURLSkipMatcher: Sendable {
        let rule: WebKitRuleCompiler.CompiledURLSkipRule
        let matchAllURLs: Bool
        let matchHostOnly: Bool
        let urlRegex: NSRegularExpression?
        let skipCaptureRegex: NSRegularExpression?
        let postExtractRegex: NSRegularExpression?
        let postDecodeRegex: NSRegularExpression?
    }

    private struct CompiledRemoveParamMatcher: Sendable {
        enum ParamEvaluator: Sendable {
            case all
            case exact(String, caseSensitive: Bool)
            case regex(NSRegularExpression)
            case negatedExact(String, caseSensitive: Bool)
            case negatedRegex(NSRegularExpression)

            func matches(rawParam: String, rawName: String, decodedName: String) -> Bool {
                switch self {
                case .all:
                    return true
                case .exact(let target, let caseSensitive):
                    if caseSensitive {
                        return decodedName == target || rawName == target
                    }
                    return decodedName.caseInsensitiveCompare(target) == .orderedSame
                case .regex(let re):
                    let range = NSRange(rawParam.startIndex..<rawParam.endIndex, in: rawParam)
                    return re.firstMatch(in: rawParam, range: range) != nil
                case .negatedExact(let target, let caseSensitive):
                    if caseSensitive {
                        return decodedName != target && rawName != target
                    }
                    return decodedName.caseInsensitiveCompare(target) != .orderedSame
                case .negatedRegex(let re):
                    let range = NSRange(rawParam.startIndex..<rawParam.endIndex, in: rawParam)
                    return re.firstMatch(in: rawParam, range: range) == nil
                }
            }
        }

        let rule: WebKitRuleCompiler.CompiledRemoveParamRule
        let matchAllURLs: Bool
        let matchHostOnly: Bool
        let urlRegex: NSRegularExpression?
        let paramEvaluator: ParamEvaluator
    }

    private struct URLHygieneBucket: Sendable {
        var byTargetHost: [String: [Int]] = [:]
        var byTargetWildcard: [String: [Int]] = [:]
        var globalFallbacks: [Int] = []
    }

    private struct URLHygieneIndexSnapshot: Sendable {
        static let empty = URLHygieneIndexSnapshot(
            skipAllowMatchers: [],
            skipBlockMatchers: [],
            skipAllowBucket: URLHygieneBucket(),
            skipBlockBucket: URLHygieneBucket(),
            removeAllowMatchers: [],
            removeBlockMatchers: [],
            removeAllowBucket: URLHygieneBucket(),
            removeBlockBucket: URLHygieneBucket(),
            globalExactRemoveParamNames: [],
            isEmpty: true
        )
        let skipAllowMatchers: [CompiledURLSkipMatcher]
        let skipBlockMatchers: [CompiledURLSkipMatcher]
        let skipAllowBucket: URLHygieneBucket
        let skipBlockBucket: URLHygieneBucket
        let removeAllowMatchers: [CompiledRemoveParamMatcher]
        let removeBlockMatchers: [CompiledRemoveParamMatcher]
        let removeAllowBucket: URLHygieneBucket
        let removeBlockBucket: URLHygieneBucket
        let globalExactRemoveParamNames: Set<String>
        let isEmpty: Bool
    }

    private struct UserRuleOverlaySnapshot: Sendable {
        static let empty = UserRuleOverlaySnapshot(
            scriptlets: [],
            scriptletExceptions: [],
            cssInjections: [],
            cssInjectionExceptions: [],
            proceduralRules: [],
            proceduralExceptions: [],
            hostFlags: WebKitRuleCompiler.PersistedHostFlags(),
            popupRules: [],
            removeParamRules: [],
            urlSkipRules: [],
            badfilterKeys: [],
            globalCosmeticExclusions: [],
            domainCosmeticExceptions: [:],
            hasDFAOverrides: false,
            dfaOverrideHash: 0
        )
        let scriptlets: [WebKitRuleCompiler.CompiledScriptletRule]
        let scriptletExceptions: [WebKitRuleCompiler.ScriptletExceptionRule]
        let cssInjections: [WebKitRuleCompiler.CompiledCSSInjectionRule]
        let cssInjectionExceptions: [WebKitRuleCompiler.CSSInjectionExceptionRule]
        let proceduralRules: [WebKitRuleCompiler.CompiledProceduralRule]
        let proceduralExceptions: [WebKitRuleCompiler.ProceduralExceptionRule]
        let hostFlags: WebKitRuleCompiler.PersistedHostFlags
        let popupRules: [WebKitRuleCompiler.CompiledPopupRule]
        let removeParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule]
        let urlSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule]
        let badfilterKeys: Set<String>
        let globalCosmeticExclusions: Set<String>
        let domainCosmeticExceptions: [String: Set<String>]
        let hasDFAOverrides: Bool
        let dfaOverrideHash: UInt64
    }

    private struct CompiledRuntimeSnapshot: Sendable {
        let scriptletRules: [WebKitRuleCompiler.CompiledScriptletRule]
        let cssInjectionRules: [WebKitRuleCompiler.CompiledCSSInjectionRule]
        let proceduralRules: [WebKitRuleCompiler.CompiledProceduralRule]
        let hostFlags: WebKitRuleCompiler.PersistedHostFlags
        let urlSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule]
        let removeParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule]
        let scriptletIndexByHost: [String: [Int]]
        let scriptletWildcardIndexByPrefix: [String: [Int]]
        let clickScriptletIndexByHost: [String: [Int]]
        let clickScriptletWildcardIndexByPrefix: [String: [Int]]
        let cssIndexByHost: [String: [Int]]
        let cssWildcardIndexByPrefix: [String: [Int]]
        let genericCSSIndices: [Int]
        let genericCSSWithExclusionPositions: [Int]
        let procIndexByHost: [String: [Int]]
        let procWildcardIndexByPrefix: [String: [Int]]
        let genericProcIndices: [Int]
        let genericProcWithExclusionPositions: [Int]
        let popupIndex: PopupIndexSnapshot
        let urlHygieneIndex: URLHygieneIndexSnapshot
    }

    private enum CachedHostScriptEntry {
        case empty
        case ready(source: String?, sourceHash: UInt64, script: WKUserScript?)
    }

    private enum EncodedChunkPayload: Sendable {
        case lz4(Data)
        case plain(String)

        func materializeString() -> String? {
            switch self {
            case .plain(let str):
                return str.isEmpty ? nil : str
            case .lz4(let compressed):
                return autoreleasepool {
                    guard !compressed.isEmpty,
                          let raw = try? (compressed as NSData).decompressed(using: .lz4) as Data else {
                        return nil
                    }
                    return String(data: raw, encoding: .utf8)
                }
            }
        }
    }

    private var attachedControllers: [AttachedControllerEntry] = []
    private var communityScriptlets: [WebKitRuleCompiler.CompiledScriptletRule] = []
    private var communityCSSInjections: [WebKitRuleCompiler.CompiledCSSInjectionRule] = []
    private var communityProceduralRules: [WebKitRuleCompiler.CompiledProceduralRule] = []
    private var communityHostFlags = WebKitRuleCompiler.PersistedHostFlags()
    private var communityPopupRules: [WebKitRuleCompiler.CompiledPopupRule] = []
    private var communityRemoveParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule] = []
    private var communityURLSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule] = []
    private var userScriptlets: [WebKitRuleCompiler.CompiledScriptletRule] = []
    private var userScriptletExceptions: [WebKitRuleCompiler.ScriptletExceptionRule] = []
    private var userCSSInjections: [WebKitRuleCompiler.CompiledCSSInjectionRule] = []
    private var userCSSInjectionExceptions: [WebKitRuleCompiler.CSSInjectionExceptionRule] = []
    private var userProceduralRules: [WebKitRuleCompiler.CompiledProceduralRule] = []
    private var userProceduralExceptions: [WebKitRuleCompiler.ProceduralExceptionRule] = []
    private var userHostFlags = WebKitRuleCompiler.PersistedHostFlags()
    private var userPopupRules: [WebKitRuleCompiler.CompiledPopupRule] = []
    private var userRemoveParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule] = []
    private var userURLSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule] = []
    private var userBadfilterKeys: Set<String> = []
    private var userGlobalCosmeticExclusions: Set<String> = []
    private var userDomainCosmeticExceptions: [String: Set<String>] = [:]
    private var userHasDFAOverrides: Bool = false
    private var userDFAOverrideHash: UInt64 = 0
    private var userRulesVersion: UInt64 = 0
    private var runtimeSnapshotGeneration: UInt64 = 0

    private var scriptletIndexByHost: [String: [Int]] = [:]
    private var scriptletWildcardIndexByPrefix: [String: [Int]] = [:]
    private var clickScriptletIndexByHost: [String: [Int]] = [:]
    private var clickScriptletWildcardIndexByPrefix: [String: [Int]] = [:]
    private var cssIndexByHost: [String: [Int]] = [:]
    private var cssWildcardIndexByPrefix: [String: [Int]] = [:]
    private var genericCSSIndices: [Int] = []
    private var genericCSSWithExclusionPositions: [Int] = []
    private var procIndexByHost: [String: [Int]] = [:]
    private var procWildcardIndexByPrefix: [String: [Int]] = [:]
    private var genericProcIndices: [Int] = []
    private var genericProcWithExclusionPositions: [Int] = []
    private var perHostScriptletCache: [String: CachedHostScriptEntry] = [:]
    private var perHostCSSCache: [String: CachedHostScriptEntry] = [:]
    private var perHostProceduralCache: [String: CachedHostScriptEntry] = [:]
    private var darkDetectorUserScriptCache: [String: WKUserScript] = [:]
    private var popupIndex = PopupIndexSnapshot.empty
    private var urlHygieneIndex = URLHygieneIndexSnapshot.empty
    @ObservationIgnored
    private let injectedSubframeHostsByController = NSMapTable<WKUserContentController, SubframeHostTracker>.weakToStrongObjects()
    private var inFlightEnsureTask: Task<[WKContentRuleList], Never>?
    private var inFlightFastRestoreTask: Task<[WKContentRuleList], Never>?
    private var inFlightRecompileTask: Task<Void, Never>?
    private var needsAnotherRecompileAfterInFlight: Bool = false
    private var warmupTask: Task<Void, Never>?
    private var didStartPrewarm = false
    private var didMutateSubscriptionsBeforeWarmup = false
    private var didBootstrap = false

    private static let refreshIntervalSeconds: TimeInterval = 12 * 3600
    private static let maxAnchoredRulesPerChunk = 65_000
    private static let maxWildcardRulesPerChunk = 30_000
    private static let maxGlobalCosmeticSelectors = 8_000
    nonisolated private static let maxGlobalScriptletRules = WebKitRuleCompiler.maxCompiledScriptletRules
    private static let maxSubframeScriptsPerController = 8
    private static let compilerSchemaVersion = "v14"
    private static let chunkIdentifierPrefix = "dysprosium.filters.chunk."
    private static let netChunkIdentifierPrefix = "dysprosium.filters.net."
    private static let gcosChunkIdentifierPrefix = "dysprosium.filters.gcos."
    private static let scosChunkIdentifierPrefix = "dysprosium.filters.scos."
    private static let userChunkIdentifierPrefix = "dysprosium.filters.user."
    private static let compiledSignatureKey = "dysprosium.filters.compiledSignature"
    private static let compiledCompilerVersionKey = "dysprosium.filters.compilerVersion"
    private static let compiledChunkCountKey = "dysprosium.filters.compiledChunkCount"
    private static let compiledChunkIDsKey = "dysprosium.filters.compiledChunkIDs"
    private static let compiledNetChunkIDsKey = "dysprosium.filters.compiledNetChunkIDs"
    private static let compiledGCosChunkIDsKey = "dysprosium.filters.compiledGCosChunkIDs"
    private static let compiledSCosChunkIDsKey = "dysprosium.filters.compiledSCosChunkIDs"
    private static let compiledUserChunkIDKey = "dysprosium.filters.compiledUserChunkID"
    private static let compiledRuleTotalKey = "dysprosium.filters.compiledRuleTotal"
    private static let compiledChunkDigestsKey = "dysprosium.filters.compiledChunkDigests.v1"
    private static let bypassedHostsKey = "dysprosium.filters.bypassedHosts"
    nonisolated private static let adblockHeaderPrefixBytes: [UInt8] = Array("[Adblock".utf8)

    private static let popupGestureProvenanceProbeScript = WKUserScript(
        source: ShieldRuntimeProbes.popupGestureProvenanceProbe,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false,
        in: .defaultClient
    )
    private static let resourceTelemetryProbeScript = WKUserScript(
        source: ShieldRuntimeProbes.resourceTelemetryProbe,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true,
        in: .defaultClient
    )
    private static let genericAntiAdblockDefuserScript = WKUserScript(
        source: BrowserInjectedScripts.genericAntiAdblockDefuser,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
    )
    private static let allFramesStreamInterceptorScript = WKUserScript(
        source: BrowserInjectedScripts.allFramesStreamInterceptor,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false
    )
    private static let topFrameMediaDOMScannerScript = WKUserScript(
        source: BrowserInjectedScripts.topFrameMediaDOMScanner,
        injectionTime: .atDocumentEnd,
        forMainFrameOnly: true
    )
    private static let passwordManagerProbeScript = WKUserScript(
        source: BrowserInjectedScripts.passwordManagerProbe,
        injectionTime: .atDocumentEnd,
        forMainFrameOnly: true,
        in: .defaultClient
    )
    #if targetEnvironment(macCatalyst)
    private static let macContextMenuHoverProbeScript = WKUserScript(
        source: BrowserInjectedScripts.macContextMenuHoverProbe,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false,
        in: .defaultClient
    )
    #endif

    private func loadCompiledChunkDigests() -> [String: String] {
        let verKey = Self.compiledCompilerVersionKey + stateDefaultsNamespace
        let digestsKey = Self.compiledChunkDigestsKey + stateDefaultsNamespace
        guard UserDefaults.standard.string(forKey: verKey) == Self.compilerSchemaVersion else {
            UserDefaults.standard.removeObject(forKey: digestsKey)
            return [:]
        }
        return UserDefaults.standard.dictionary(forKey: digestsKey) as? [String: String] ?? [:]
    }

    private func saveCompiledChunkDigests(_ digests: [String: String]) {
        let digestsKey = Self.compiledChunkDigestsKey + stateDefaultsNamespace
        if digests.isEmpty {
            UserDefaults.standard.removeObject(forKey: digestsKey)
        } else {
            UserDefaults.standard.set(digests, forKey: digestsKey)
        }
    }

    nonisolated private static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func writeDataIfChanged(_ data: Data, to url: URL) {
        if let existing = try? Data(contentsOf: url, options: .mappedIfSafe), existing == data {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    nonisolated private static func subscriptionPayloadDiffers(
        existingData: Data,
        newData: Data,
        format: FilterSubscription.Format
    ) -> Bool {
        if existingData == newData { return false }
        guard format == .abpFilterList else { return true }
        func nextRuleLine(_ data: Data, from cursor: inout Data.Index) -> Data.SubSequence? {
            while cursor < data.endIndex {
                let lineEnd = data[cursor...].firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) ?? data.endIndex
                let raw = data[cursor..<lineEnd]
                cursor = lineEnd
                while cursor < data.endIndex && (data[cursor] == 0x0A || data[cursor] == 0x0D) {
                    cursor = data.index(after: cursor)
                }
                var start = raw.startIndex
                while start < raw.endIndex && (raw[start] == 0x20 || raw[start] == 0x09) {
                    start = raw.index(after: start)
                }
                let trimmed = raw[start...]
                guard let first = trimmed.first else { continue }
                // Skip ABP comment lines (`! ...`) and `[Adblock ...]` headers only.
                // Never skip `#` lines since `##`, `#@#`, `#%#`, etc. are active rules.
                if first == 0x21 { continue }
                if first == 0x5B && trimmed.starts(with: Self.adblockHeaderPrefixBytes) { continue }
                return trimmed
            }
            return nil
        }
        var existingCursor = existingData.startIndex
        var newCursor = newData.startIndex
        while true {
            let existingLine = nextRuleLine(existingData, from: &existingCursor)
            let newLine = nextRuleLine(newData, from: &newCursor)
            if existingLine == nil && newLine == nil { return false }
            guard let lhs = existingLine, let rhs = newLine, lhs.elementsEqual(rhs) else {
                return true
            }
        }
    }

    private func persistedChunkIdentifiers() -> [String] {
        let idsKey = Self.compiledChunkIDsKey + stateDefaultsNamespace
        if let saved = UserDefaults.standard.stringArray(forKey: idsKey) {
            return saved
        }
        let legacyCount = UserDefaults.standard.integer(forKey: Self.compiledChunkCountKey + stateDefaultsNamespace)
        guard legacyCount > 0 else { return [] }
        return (0..<legacyCount).map { "\(Self.chunkIdentifierPrefix)\(stateDefaultsNamespace)\($0)" }
    }

    private func persistedTypedChunkIdentifiers() -> (net: [String], gcos: [String], scos: [String])? {
        let net = UserDefaults.standard.stringArray(forKey: Self.compiledNetChunkIDsKey + stateDefaultsNamespace)
        let gcos = UserDefaults.standard.stringArray(forKey: Self.compiledGCosChunkIDsKey + stateDefaultsNamespace)
        let scos = UserDefaults.standard.stringArray(forKey: Self.compiledSCosChunkIDsKey + stateDefaultsNamespace)
        guard let net, let gcos, let scos else { return nil }
        guard !(net.isEmpty && gcos.isEmpty && scos.isEmpty) else { return nil }
        return (net, gcos, scos)
    }

    private let storageDirectory: URL
    private let manifestURL: URL
    private let compiledScriptletsURL: URL
    private let compiledCSSInjectionsURL: URL
    private let compiledProceduralURL: URL
    private let compiledHostFlagsURL: URL
    private let compiledPopupRulesURL: URL
    private let compiledURLHygieneURL: URL
    private let userRulesURL: URL
    private let stateDefaultsNamespace: String

    public init(storageDirectory: URL? = nil) {
        let isCustomDirectory = (storageDirectory != nil)
        let baseDir: URL = storageDirectory
            ?? LiveContainerEnvironment.persistentAppSupportDirectory.appendingPathComponent("FilterLists", isDirectory: true)
        self.storageDirectory = baseDir
        self.manifestURL = baseDir.appendingPathComponent("subscriptions.json", isDirectory: false)
        self.compiledScriptletsURL = baseDir.appendingPathComponent("scriptlets_compiled.json", isDirectory: false)
        self.compiledCSSInjectionsURL = baseDir.appendingPathComponent("css_injections_compiled.json", isDirectory: false)
        self.compiledProceduralURL = baseDir.appendingPathComponent("procedural_compiled.json", isDirectory: false)
        self.compiledHostFlagsURL = baseDir.appendingPathComponent("host_flags.json", isDirectory: false)
        self.compiledPopupRulesURL = baseDir.appendingPathComponent("popup_rules.json", isDirectory: false)
        self.compiledURLHygieneURL = baseDir.appendingPathComponent("url_hygiene_compiled.json", isDirectory: false)
        self.userRulesURL = baseDir.appendingPathComponent("user_rules.txt", isDirectory: false)
        if storageDirectory == nil {
            self.stateDefaultsNamespace = ""
        } else {
            let digest = SHA256.hash(data: Data(baseDir.standardizedFileURL.path.utf8))
            self.stateDefaultsNamespace = "." + digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        }

        // Bypassed hosts live in shared App Group defaults (`LC 1` / `LC 2` parity) with one-time legacy fallback.
        let shared = LiveContainerEnvironment.sharedDefaults
        let standard = UserDefaults.standard
        let bypassKey = Self.bypassedHostsKey + self.stateDefaultsNamespace
        if shared.stringArray(forKey: bypassKey) == nil,
           standard !== shared,
           let legacyBypass = standard.stringArray(forKey: bypassKey) {
            shared.set(legacyBypass, forKey: bypassKey)
        }
        let savedBypassed = shared.stringArray(forKey: bypassKey) ?? []
        self.bypassedHosts = Set(savedBypassed.compactMap { Self.normalizeBypassHostValue($0) })

        // `WKContentRuleListStore.default()` bytecode is per-LC container, so its compiled metadata stays local.
        let savedRuleTotal = standard.integer(forKey: Self.compiledRuleTotalKey + self.stateDefaultsNamespace)
        self.activeRuleCount = savedRuleTotal

        if isCustomDirectory {
            Self.prepareStorageDirectory(baseDir)
            self.subscriptions = Self.loadOrSeedSubscriptions(from: self.manifestURL)
            self.lastGlobalSyncDate = self.subscriptions.compactMap(\.lastSyncedAt).max()
        } else {
            self.subscriptions = Self.defaultCommunitySubscriptions
            self.lastGlobalSyncDate = nil
        }

        let manifestFileURL = self.manifestURL
        let scriptletsURL = self.compiledScriptletsURL
        let cssURL = self.compiledCSSInjectionsURL
        let procURL = self.compiledProceduralURL
        let hostFlagsURL = self.compiledHostFlagsURL
        let popupRulesURL = self.compiledPopupRulesURL
        let urlHygieneURL = self.compiledURLHygieneURL
        let userFileURL = self.userRulesURL
        self.warmupTask = Task.detached(priority: .userInitiated) { [weak self] in
            let loadedSubs: [FilterSubscription]?
            if !isCustomDirectory {
                _ = LiveContainerEnvironment.persistentSubdirectory(named: "FilterLists", excludeFromiCloudBackup: true)
                Self.prepareStorageDirectory(baseDir)
                loadedSubs = Self.loadOrSeedSubscriptions(from: manifestFileURL)
            } else {
                loadedSubs = nil
            }

            let decodedScriptlets = (try? Data(contentsOf: scriptletsURL))
                .flatMap { try? JSONDecoder().decode([WebKitRuleCompiler.CompiledScriptletRule].self, from: $0) }
            let decodedCSS = (try? Data(contentsOf: cssURL))
                .flatMap { try? JSONDecoder().decode([WebKitRuleCompiler.CompiledCSSInjectionRule].self, from: $0) }
            let decodedProc = (try? Data(contentsOf: procURL))
                .flatMap { try? JSONDecoder().decode([WebKitRuleCompiler.CompiledProceduralRule].self, from: $0) }
            let decodedHostFlags = (try? Data(contentsOf: hostFlagsURL))
                .flatMap { try? JSONDecoder().decode(WebKitRuleCompiler.PersistedHostFlags.self, from: $0) }
            let decodedPopupRules = (try? Data(contentsOf: popupRulesURL))
                .flatMap { try? JSONDecoder().decode([WebKitRuleCompiler.CompiledPopupRule].self, from: $0) }
            let decodedURLHygiene = (try? Data(contentsOf: urlHygieneURL))
                .flatMap { try? JSONDecoder().decode(WebKitRuleCompiler.PersistedURLHygieneRules.self, from: $0) }

            let loadedUserText = (try? String(contentsOf: userFileURL, encoding: .utf8)) ?? ""
            let parsedUser = loadedUserText.isEmpty ? nil : WebKitRuleCompiler.parseUserRulesText(loadedUserText)
            let userOverlay: UserRuleOverlaySnapshot = parsedUser.map {
                let flags = Self.buildPersistedHostFlags(from: $0.buckets.hostFlagEntries)
                return Self.makeUserOverlaySnapshot(from: $0.buckets, hostFlags: flags)
            } ?? .empty
            let prebuiltSnapshot = Self.buildCompiledRuntimeSnapshot(
                communityScriptlets: decodedScriptlets ?? [],
                communityCSSInjections: decodedCSS ?? [],
                communityProceduralRules: decodedProc ?? [],
                communityHostFlags: decodedHostFlags ?? WebKitRuleCompiler.PersistedHostFlags(),
                communityPopupRules: decodedPopupRules ?? [],
                communityURLSkipRules: decodedURLHygiene?.urlSkipRules ?? [],
                communityRemoveParamRules: decodedURLHygiene?.removeParamRules ?? [],
                userOverlay: userOverlay
            )

            await MainActor.run { [weak self, loadedSubs] in
                guard let self else { return }
                var canUsePrebuiltSnapshot = true
                if let loadedSubs, !self.didMutateSubscriptionsBeforeWarmup {
                    self.subscriptions = loadedSubs
                    self.lastGlobalSyncDate = loadedSubs.compactMap(\.lastSyncedAt).max()
                }
                if self.communityScriptlets.isEmpty {
                    if let decodedScriptlets {
                        self.communityScriptlets = decodedScriptlets
                    }
                } else {
                    canUsePrebuiltSnapshot = false
                }
                if self.communityCSSInjections.isEmpty {
                    if let decodedCSS {
                        self.communityCSSInjections = decodedCSS
                    }
                } else {
                    canUsePrebuiltSnapshot = false
                }
                if self.communityProceduralRules.isEmpty {
                    if let decodedProc {
                        self.communityProceduralRules = decodedProc
                    }
                } else {
                    canUsePrebuiltSnapshot = false
                }
                if self.communityHostFlags.exact.isEmpty && self.communityHostFlags.wildcards.isEmpty {
                    if let decodedHostFlags {
                        self.communityHostFlags = decodedHostFlags
                    }
                } else {
                    canUsePrebuiltSnapshot = false
                }
                if self.communityPopupRules.isEmpty {
                    if let decodedPopupRules {
                        self.communityPopupRules = decodedPopupRules
                    }
                } else {
                    canUsePrebuiltSnapshot = false
                }
                if self.communityURLSkipRules.isEmpty && self.communityRemoveParamRules.isEmpty {
                    if let decodedURLHygiene {
                        self.communityURLSkipRules = decodedURLHygiene.urlSkipRules
                        self.communityRemoveParamRules = decodedURLHygiene.removeParamRules
                    }
                } else {
                    canUsePrebuiltSnapshot = false
                }
                if self.userRulesText.isEmpty && !loadedUserText.isEmpty, let parsedUser {
                    self.userRulesText = loadedUserText
                    self.userRulesActiveCount = parsedUser.compiledLineCount
                    self.applyUserOverlayState(userOverlay)
                    self.userRulesVersion &+= 1
                } else if !self.userRulesText.isEmpty {
                    canUsePrebuiltSnapshot = false
                }
                if canUsePrebuiltSnapshot {
                    self.applyRuntimeSnapshot(prebuiltSnapshot)
                } else {
                    self.rebuildMergedArtifacts()
                }
            }
        }
    }

    public func purgeMemoryCache() {
        perHostScriptletCache.removeAll(keepingCapacity: false)
        perHostCSSCache.removeAll(keepingCapacity: false)
        perHostProceduralCache.removeAll(keepingCapacity: false)
        darkDetectorUserScriptCache.removeAll(keepingCapacity: false)
    }

    public var hasEnabledAntiAdblockSubscription: Bool {
        subscriptions.contains { $0.isEnabled && $0.category == .antiAdblock }
    }

    // Forwarding helpers preserving unit-test API surface
    nonisolated public static func parseDNRJSONToBuckets(_ jsonData: Data, maxRules: Int = 14_000) -> CompiledRuleBuckets {
        WebKitRuleCompiler.parseDNRJSONToBuckets(jsonData, maxRules: maxRules)
    }

    nonisolated public static func parseABPFilterTextToBuckets(_ text: String, maxRules: Int = 24_000) -> CompiledRuleBuckets {
        WebKitRuleCompiler.parseABPFilterTextToBuckets(text, maxRules: maxRules)
    }

    // MARK: - Per-Site Content Shield Bypass

    nonisolated private static func normalizeBypassHostValue(_ rawHost: String?) -> String? {
        DomainNormalizer.normalizeSiteRuleHost(rawHost)
    }

    public func normalizeBypassHost(_ rawHost: String?) -> String? {
        DomainNormalizer.normalizeSiteRuleHost(rawHost)
    }

    public func normalizeSiteRuleHost(_ rawHost: String?) -> String? {
        DomainNormalizer.normalizeSiteRuleHost(rawHost)
    }

    public func normalizeRuleMatchHost(_ rawHost: String?) -> String? {
        DomainNormalizer.normalizeRuleMatchHost(rawHost)
    }

    public func cosmeticTier(forHost rawHost: String?) -> CosmeticTier {
        guard let normalized = DomainNormalizer.normalizeRuleMatchHost(rawHost) else {
            return .full
        }
        var merged = WebKitRuleCompiler.HostRuleFlags()
        var suffix = normalized
        while !suffix.isEmpty {
            if let f = compiledHostFlags.exact[suffix] {
                merged.merge(f)
            }
            guard let dot = suffix.firstIndex(of: ".") else { break }
            suffix = String(suffix[suffix.index(after: dot)...])
        }
        if !compiledHostFlags.wildcards.isEmpty {
            for prefix in Self.wildcardCandidatePrefixes(forNormalizedHost: normalized) {
                if let f = compiledHostFlags.wildcards[prefix],
                   DomainNormalizer.host(normalized, matchesWildcardTLD: "\(prefix).*") {
                    merged.merge(f)
                }
            }
        }
        if merged.elemhide || (merged.generichide && merged.specifichide) {
            return .none
        }
        if merged.generichide {
            return .specificOnly
        }
        if merged.specifichide {
            return .genericOnly
        }
        return .full
    }

    private func evaluatePopupBucket(
        _ bucket: PopupMatcherBucket,
        matchers: [CompiledPopupMatcher],
        targetURLString: String,
        targetHost: String?,
        sourceHost: String?,
        isThirdParty: Bool
    ) -> Bool {
        if let targetHost {
            if !bucket.byTargetHost.isEmpty {
                var suffix = targetHost
                while !suffix.isEmpty {
                    if let indices = bucket.byTargetHost[suffix] {
                        for idx in indices where matchers[idx].matches(
                            targetURLString: targetURLString,
                            targetHost: targetHost,
                            sourceHost: sourceHost,
                            isThirdParty: isThirdParty
                        ) {
                            return true
                        }
                    }
                    guard let dot = suffix.firstIndex(of: ".") else { break }
                    suffix = String(suffix[suffix.index(after: dot)...])
                }
            }
            if !bucket.byTargetWildcard.isEmpty {
                for prefix in Self.wildcardCandidatePrefixes(forNormalizedHost: targetHost) {
                    if let indices = bucket.byTargetWildcard[prefix] {
                        for idx in indices where matchers[idx].matches(
                            targetURLString: targetURLString,
                            targetHost: targetHost,
                            sourceHost: sourceHost,
                            isThirdParty: isThirdParty
                        ) {
                            return true
                        }
                    }
                }
            }
        }
        if let sourceHost {
            if !bucket.bySourceHost.isEmpty {
                var suffix = sourceHost
                while !suffix.isEmpty {
                    if let indices = bucket.bySourceHost[suffix] {
                        for idx in indices where matchers[idx].matches(
                            targetURLString: targetURLString,
                            targetHost: targetHost,
                            sourceHost: sourceHost,
                            isThirdParty: isThirdParty
                        ) {
                            return true
                        }
                    }
                    guard let dot = suffix.firstIndex(of: ".") else { break }
                    suffix = String(suffix[suffix.index(after: dot)...])
                }
            }
            if !bucket.bySourceWildcard.isEmpty {
                for prefix in Self.wildcardCandidatePrefixes(forNormalizedHost: sourceHost) {
                    if let indices = bucket.bySourceWildcard[prefix] {
                        for idx in indices where matchers[idx].matches(
                            targetURLString: targetURLString,
                            targetHost: targetHost,
                            sourceHost: sourceHost,
                            isThirdParty: isThirdParty
                        ) {
                            return true
                        }
                    }
                }
            }
        }
        if !bucket.globalFallbacks.isEmpty {
            for idx in bucket.globalFallbacks where matchers[idx].matches(
                targetURLString: targetURLString,
                targetHost: targetHost,
                sourceHost: sourceHost,
                isThirdParty: isThirdParty
            ) {
                return true
            }
        }
        return false
    }

    public func evaluatePopup(targetURL: URL, sourceURL: URL?, isThirdParty: Bool) -> PopupDecision {
        guard !popupIndex.allowMatchers.isEmpty || !popupIndex.blockMatchers.isEmpty else {
            return .noMatch
        }
        let targetURLString = targetURL.absoluteString
        let targetHost = DomainNormalizer.normalizeRuleMatchHost(targetURL.host())
        let sourceHost = DomainNormalizer.normalizeRuleMatchHost(sourceURL?.host())

        if evaluatePopupBucket(
            popupIndex.allowBucket,
            matchers: popupIndex.allowMatchers,
            targetURLString: targetURLString,
            targetHost: targetHost,
            sourceHost: sourceHost,
            isThirdParty: isThirdParty
        ) {
            return .allow
        }
        if evaluatePopupBucket(
            popupIndex.blockBucket,
            matchers: popupIndex.blockMatchers,
            targetURLString: targetURLString,
            targetHost: targetHost,
            sourceHost: sourceHost,
            isThirdParty: isThirdParty
        ) {
            return .block
        }
        return .noMatch
    }

    /// Microsecond-fast main-frame URL hygiene (`$urlskip` + `$removeparam`), using precompiled host-indexed
    /// matchers from `CompiledRuntimeSnapshot`. Returns `nil` when no modification is needed (O(1) fast path).
    public func sanitizeNavigationURL(_ url: URL, sourceURL: URL?) -> URLSanitizationResult? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        guard !urlHygieneIndex.isEmpty else {
            return nil
        }

        let sourceHost = DomainNormalizer.normalizeRuleMatchHost(sourceURL?.host())
        var workingURL = url
        var didSkipRedirect = false

        // Step A: `$urlskip` redirect-wrapper unwrapping (with cycle guard, up to 4 hops)
        if !urlHygieneIndex.skipBlockMatchers.isEmpty {
            var visitedURLs: Set<String> = [workingURL.absoluteString]
            for _ in 0..<4 {
                guard let unwrapped = applyURLSkipPass(to: workingURL, sourceHost: sourceHost),
                      visitedURLs.insert(unwrapped.absoluteString).inserted else {
                    break
                }
                workingURL = unwrapped
                didSkipRedirect = true
            }
        }

        // Step B: `$removeparam` query-parameter hygiene (O(1) fast skip if query is absent or empty)
        var strippedParamCount = 0
        if let components = URLComponents(url: workingURL, resolvingAgainstBaseURL: false),
           let rawQuery = components.percentEncodedQuery,
           !rawQuery.isEmpty,
           (!urlHygieneIndex.removeBlockMatchers.isEmpty || !urlHygieneIndex.globalExactRemoveParamNames.isEmpty) {
            let removeResult = applyRemoveParamPass(
                to: workingURL,
                components: components,
                rawQuery: rawQuery,
                sourceHost: sourceHost
            )
            workingURL = removeResult.url
            strippedParamCount = removeResult.strippedCount
        }

        if workingURL == url {
            return nil
        }
        return URLSanitizationResult(
            sanitizedURL: workingURL,
            strippedParamCount: strippedParamCount,
            didSkipRedirect: didSkipRedirect
        )
    }

    private func applyURLSkipPass(to workingURL: URL, sourceHost: String?) -> URL? {
        guard let targetHost = DomainNormalizer.normalizeRuleMatchHost(workingURL.host()) else {
            return nil
        }
        let targetURLString = workingURL.absoluteString
        let isThirdParty = sourceHost.map { !DomainNormalizer.sharesRegistrableDomain(targetHost, $0) } ?? false

        // Exception rules (`@@...$urlskip`) override matching skip rules.
        var exemptedQueryParams = Set<String>()
        var exemptedRegexSpecs = Set<String>()
        if !urlHygieneIndex.skipAllowMatchers.isEmpty {
            let allowIndices = collectHygieneBucketIndices(
                forNormalizedHost: targetHost,
                bucket: urlHygieneIndex.skipAllowBucket
            )
            for idx in allowIndices {
                let matcher = urlHygieneIndex.skipAllowMatchers[idx]
                guard urlSkipMatcherMatchesURL(
                    matcher,
                    targetURLString: targetURLString,
                    targetHost: targetHost,
                    sourceHost: sourceHost,
                    isThirdParty: isThirdParty
                ) else { continue }
                switch matcher.rule.skipSpec {
                case .queryParam(let p):
                    if p.isEmpty {
                        return nil
                    }
                    exemptedQueryParams.insert(p)
                case .regexCapture(let pat):
                    exemptedRegexSpecs.insert(pat)
                }
            }
        }

        let candidateIndices = collectHygieneBucketIndices(
            forNormalizedHost: targetHost,
            bucket: urlHygieneIndex.skipBlockBucket
        )
        guard !candidateIndices.isEmpty else { return nil }

        let lazyQueryMap: [String: String]? = nil
        var queryMapCache = lazyQueryMap

        for idx in candidateIndices {
            let matcher = urlHygieneIndex.skipBlockMatchers[idx]
            switch matcher.rule.skipSpec {
            case .queryParam(let p):
                if exemptedQueryParams.contains(p) { continue }
            case .regexCapture(let pat):
                if exemptedRegexSpecs.contains(pat) { continue }
            }
            guard urlSkipMatcherMatchesURL(
                matcher,
                targetURLString: targetURLString,
                targetHost: targetHost,
                sourceHost: sourceHost,
                isThirdParty: isThirdParty
            ) else { continue }

            if let extracted = extractAndDecodeSkipTarget(
                matcher: matcher,
                workingURL: workingURL,
                targetURLString: targetURLString,
                queryMapCache: &queryMapCache
            ) {
                return extracted
            }
        }
        return nil
    }

    private func applyRemoveParamPass(
        to workingURL: URL,
        components: URLComponents,
        rawQuery: String,
        sourceHost: String?
    ) -> (url: URL, strippedCount: Int) {
        let targetHost = DomainNormalizer.normalizeRuleMatchHost(workingURL.host())
        let targetURLString = workingURL.absoluteString
        let isThirdParty = (targetHost != nil && sourceHost != nil)
            ? !DomainNormalizer.sharesRegistrableDomain(targetHost!, sourceHost!)
            : false

        var matchedAllowEvaluators: [CompiledRemoveParamMatcher.ParamEvaluator] = []
        if !urlHygieneIndex.removeAllowMatchers.isEmpty {
            let allowIndices = collectHygieneBucketIndices(
                forNormalizedHost: targetHost,
                bucket: urlHygieneIndex.removeAllowBucket
            )
            for idx in allowIndices {
                let matcher = urlHygieneIndex.removeAllowMatchers[idx]
                guard removeParamMatcherMatchesURL(
                    matcher,
                    targetURLString: targetURLString,
                    targetHost: targetHost,
                    sourceHost: sourceHost,
                    isThirdParty: isThirdParty
                ) else { continue }
                if case .all = matcher.paramEvaluator {
                    return (workingURL, 0)
                }
                matchedAllowEvaluators.append(matcher.paramEvaluator)
            }
        }

        var matchedBlockEvaluators: [CompiledRemoveParamMatcher.ParamEvaluator] = []
        if !urlHygieneIndex.removeBlockMatchers.isEmpty {
            let blockIndices = collectHygieneBucketIndices(
                forNormalizedHost: targetHost,
                bucket: urlHygieneIndex.removeBlockBucket
            )
            for idx in blockIndices {
                let matcher = urlHygieneIndex.removeBlockMatchers[idx]
                if removeParamMatcherMatchesURL(
                    matcher,
                    targetURLString: targetURLString,
                    targetHost: targetHost,
                    sourceHost: sourceHost,
                    isThirdParty: isThirdParty
                ) {
                    matchedBlockEvaluators.append(matcher.paramEvaluator)
                }
            }
        }

        let hasGlobalExact = !urlHygieneIndex.globalExactRemoveParamNames.isEmpty
        guard hasGlobalExact || !matchedBlockEvaluators.isEmpty else {
            return (workingURL, 0)
        }

        let rawPairs = rawQuery.split(separator: "&", omittingEmptySubsequences: false)
        var surviving: [String] = []
        surviving.reserveCapacity(rawPairs.count)
        var strippedCount = 0

        for subPair in rawPairs {
            let rawParam = String(subPair)
            if rawParam.isEmpty {
                surviving.append(rawParam)
                continue
            }
            let eqIdx = rawParam.firstIndex(of: "=")
            let rawName = eqIdx.map { String(rawParam[..<$0]) } ?? rawParam
            let decodedName = rawName.contains("%") ? (rawName.removingPercentEncoding ?? rawName) : rawName

            var shouldStrip = false
            if hasGlobalExact && (urlHygieneIndex.globalExactRemoveParamNames.contains(decodedName)
                || (decodedName != rawName && urlHygieneIndex.globalExactRemoveParamNames.contains(rawName))) {
                shouldStrip = true
            }
            if !shouldStrip && !matchedBlockEvaluators.isEmpty {
                for evaluator in matchedBlockEvaluators {
                    if evaluator.matches(rawParam: rawParam, rawName: rawName, decodedName: decodedName) {
                        shouldStrip = true
                        break
                    }
                }
            }

            if shouldStrip && !matchedAllowEvaluators.isEmpty {
                for allowEval in matchedAllowEvaluators {
                    if allowEval.matches(rawParam: rawParam, rawName: rawName, decodedName: decodedName) {
                        shouldStrip = false
                        break
                    }
                }
            }

            if shouldStrip {
                strippedCount += 1
            } else {
                surviving.append(rawParam)
            }
        }

        guard strippedCount > 0 else {
            return (workingURL, 0)
        }

        var nextComponents = components
        if surviving.isEmpty || surviving.allSatisfy(\.isEmpty) {
            nextComponents.percentEncodedQuery = nil
        } else {
            nextComponents.percentEncodedQuery = surviving.joined(separator: "&")
        }
        guard let rebuiltURL = nextComponents.url else {
            return (workingURL, 0)
        }
        return (rebuiltURL, strippedCount)
    }

    private func collectHygieneBucketIndices(
        forNormalizedHost targetHost: String?,
        bucket: URLHygieneBucket
    ) -> [Int] {
        var collected: [Int] = []
        var seen: Set<Int>?

        @inline(__always)
        func appendUnique(_ indices: [Int]) {
            if seen == nil && collected.isEmpty {
                collected = indices
                if indices.count > 1 {
                    seen = Set(indices)
                }
                return
            }
            if seen == nil {
                seen = Set(collected)
            }
            for idx in indices where seen!.insert(idx).inserted {
                collected.append(idx)
            }
        }

        if let targetHost {
            if !bucket.byTargetHost.isEmpty {
                var suffix = targetHost
                while !suffix.isEmpty {
                    if let hostIndices = bucket.byTargetHost[suffix] {
                        appendUnique(hostIndices)
                    }
                    guard let dot = suffix.firstIndex(of: ".") else { break }
                    suffix = String(suffix[suffix.index(after: dot)...])
                }
            }
            if !bucket.byTargetWildcard.isEmpty {
                for prefix in Self.wildcardCandidatePrefixes(forNormalizedHost: targetHost) {
                    if let wildIndices = bucket.byTargetWildcard[prefix],
                       DomainNormalizer.host(targetHost, matchesWildcardTLD: "\(prefix).*") {
                        appendUnique(wildIndices)
                    }
                }
            }
        }
        if !bucket.globalFallbacks.isEmpty {
            appendUnique(bucket.globalFallbacks)
        }
        return collected
    }

    private func urlMatchesCommonConditions(
        targetURLString: String,
        targetHost: String?,
        sourceHost: String?,
        isThirdParty: Bool,
        ruleThirdParty: Bool?,
        positiveDomains: [String],
        excludedDomains: [String],
        toTLDs: [String],
        excludedToDomains: [String],
        matchAllURLs: Bool,
        matchHostOnly: Bool,
        anchoredTargetHost: String?,
        anchoredTargetWildcard: String?,
        urlRegex: NSRegularExpression?
    ) -> Bool {
        if let ruleThirdParty, ruleThirdParty != isThirdParty {
            return false
        }
        if !positiveDomains.isEmpty {
            guard let sourceHost else { return false }
            let matchedPositive = positiveDomains.contains { dom in
                if dom.hasSuffix(".*") {
                    return DomainNormalizer.host(sourceHost, matchesWildcardTLD: dom)
                }
                return sourceHost == dom || sourceHost.hasSuffix(".\(dom)")
            }
            if !matchedPositive { return false }
        }
        if !excludedDomains.isEmpty, let sourceHost {
            if Self.hostMatchesDomainExclusion(sourceHost, excludedDomains: excludedDomains) {
                return false
            }
        }
        if !toTLDs.isEmpty {
            guard let targetHost else { return false }
            let matchedTo = toTLDs.contains { Self.hostMatchesToToken(targetHost, token: $0) }
            if !matchedTo { return false }
        }
        if !excludedToDomains.isEmpty, let targetHost {
            if excludedToDomains.contains(where: { Self.hostMatchesToToken(targetHost, token: $0) }) {
                return false
            }
        }
        if matchAllURLs {
            return true
        }
        if matchHostOnly {
            guard let targetHost else { return false }
            if let anchoredTargetHost {
                return targetHost == anchoredTargetHost || targetHost.hasSuffix(".\(anchoredTargetHost)")
            }
            if let anchoredTargetWildcard {
                return DomainNormalizer.host(targetHost, matchesWildcardTLD: anchoredTargetWildcard)
            }
        }
        if let urlRegex {
            let range = NSRange(targetURLString.startIndex..<targetURLString.endIndex, in: targetURLString)
            return urlRegex.firstMatch(in: targetURLString, range: range) != nil
        }
        return false
    }

    private func urlSkipMatcherMatchesURL(
        _ matcher: CompiledURLSkipMatcher,
        targetURLString: String,
        targetHost: String?,
        sourceHost: String?,
        isThirdParty: Bool
    ) -> Bool {
        let r = matcher.rule
        return urlMatchesCommonConditions(
            targetURLString: targetURLString,
            targetHost: targetHost,
            sourceHost: sourceHost,
            isThirdParty: isThirdParty,
            ruleThirdParty: r.thirdParty,
            positiveDomains: r.positiveDomains,
            excludedDomains: r.excludedDomains,
            toTLDs: r.toTLDs,
            excludedToDomains: r.excludedToDomains,
            matchAllURLs: matcher.matchAllURLs,
            matchHostOnly: matcher.matchHostOnly,
            anchoredTargetHost: r.anchoredTargetHost,
            anchoredTargetWildcard: r.anchoredTargetWildcard,
            urlRegex: matcher.urlRegex
        )
    }

    private func removeParamMatcherMatchesURL(
        _ matcher: CompiledRemoveParamMatcher,
        targetURLString: String,
        targetHost: String?,
        sourceHost: String?,
        isThirdParty: Bool
    ) -> Bool {
        let r = matcher.rule
        return urlMatchesCommonConditions(
            targetURLString: targetURLString,
            targetHost: targetHost,
            sourceHost: sourceHost,
            isThirdParty: isThirdParty,
            ruleThirdParty: r.thirdParty,
            positiveDomains: r.positiveDomains,
            excludedDomains: r.excludedDomains,
            toTLDs: r.toTLDs,
            excludedToDomains: r.excludedToDomains,
            matchAllURLs: matcher.matchAllURLs,
            matchHostOnly: matcher.matchHostOnly,
            anchoredTargetHost: r.anchoredTargetHost,
            anchoredTargetWildcard: r.anchoredTargetWildcard,
            urlRegex: matcher.urlRegex
        )
    }

    private func extractAndDecodeSkipTarget(
        matcher: CompiledURLSkipMatcher,
        workingURL: URL,
        targetURLString: String,
        queryMapCache: inout [String: String]?
    ) -> URL? {
        let rule = matcher.rule
        var candidate: String
        var didPercentDecodeQueryLayer = false

        switch rule.skipSpec {
        case .queryParam(let paramName):
            guard !paramName.isEmpty else { return nil }
            if queryMapCache == nil {
                var built: [String: String] = [:]
                if let rawQuery = URLComponents(url: workingURL, resolvingAgainstBaseURL: false)?.percentEncodedQuery,
                   !rawQuery.isEmpty {
                    for pair in rawQuery.split(separator: "&", omittingEmptySubsequences: false) {
                        guard let eq = pair.firstIndex(of: "=") else { continue }
                        let rawKey = String(pair[..<eq])
                        let key = rawKey.contains("%") ? (rawKey.removingPercentEncoding ?? rawKey) : rawKey
                        if built[key] == nil {
                            built[key] = String(pair[pair.index(after: eq)...])
                        }
                    }
                }
                queryMapCache = built
            }
            guard let rawVal = queryMapCache?[paramName], !rawVal.isEmpty else {
                return nil
            }
            candidate = rawVal.removingPercentEncoding ?? rawVal
            didPercentDecodeQueryLayer = true

        case .regexCapture:
            guard let captureRegex = matcher.skipCaptureRegex else { return nil }
            let range = NSRange(targetURLString.startIndex..<targetURLString.endIndex, in: targetURLString)
            guard let match = captureRegex.firstMatch(in: targetURLString, range: range),
                  match.numberOfRanges >= 2 else {
                return nil
            }
            let capRange = match.range(at: 1)
            guard capRange.location != NSNotFound,
                  let swiftRange = Range(capRange, in: targetURLString) else {
                return nil
            }
            candidate = String(targetURLString[swiftRange])
        }

        if let postExtract = matcher.postExtractRegex {
            let range = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
            guard let match = postExtract.firstMatch(in: candidate, range: range),
                  match.numberOfRanges >= 2,
                  match.range(at: 1).location != NSNotFound,
                  let swiftRange = Range(match.range(at: 1), in: candidate) else {
                return nil
            }
            candidate = String(candidate[swiftRange])
        }

        if rule.decodeBase64 {
            if candidate.contains("%") && !didPercentDecodeQueryLayer {
                candidate = candidate.removingPercentEncoding ?? candidate
            }
            guard let decodedB64 = Self.decodeURLSafeBase64UTF8(candidate) else {
                return nil
            }
            candidate = decodedB64
            if let postDecode = matcher.postDecodeRegex {
                let range = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
                guard let match = postDecode.firstMatch(in: candidate, range: range),
                      match.numberOfRanges >= 2,
                      match.range(at: 1).location != NSNotFound,
                      let swiftRange = Range(match.range(at: 1), in: candidate) else {
                    return nil
                }
                candidate = String(candidate[swiftRange])
                    .replacingOccurrences(of: "\\/", with: "/")
                    .replacingOccurrences(of: "\\u0026", with: "&", options: .caseInsensitive)
                    .replacingOccurrences(of: "\\u003d", with: "=", options: .caseInsensitive)
                    .replacingOccurrences(of: "\\u003f", with: "?", options: .caseInsensitive)
                    .replacingOccurrences(of: "\\u002f", with: "/", options: .caseInsensitive)
            }
            if rule.decodeURIComponent {
                let low = candidate.lowercased()
                if !low.hasPrefix("http://") && !low.hasPrefix("https://") {
                    candidate = candidate.removingPercentEncoding ?? candidate
                }
            }
        } else if rule.decodeURIComponent {
            if didPercentDecodeQueryLayer {
                let low = candidate.lowercased()
                if !low.hasPrefix("http://") && !low.hasPrefix("https://") {
                    candidate = candidate.removingPercentEncoding ?? candidate
                }
            } else {
                candidate = candidate.removingPercentEncoding ?? candidate
            }
        }

        if rule.decodeHTML {
            candidate = Self.decodeBasicHTMLEntities(candidate)
        }

        candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty,
              !candidate.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\t" || $0 == "\0" }) else {
            return nil
        }

        if rule.ensureHTTPS {
            let low = candidate.lowercased()
            if !low.hasPrefix("http://") && !low.hasPrefix("https://") {
                if low.hasPrefix("//") {
                    candidate = "https:" + candidate
                } else if !Self.hasExplicitNonHTTPSScheme(candidate) {
                    candidate = "https://" + candidate
                } else {
                    return nil
                }
            }
        }

        return Self.validatedHTTPSURL(from: candidate, differentFrom: workingURL)
    }

    nonisolated private static func hostMatchesToToken(_ targetHost: String, token: String) -> Bool {
        if token.hasSuffix(".*") {
            return DomainNormalizer.host(targetHost, matchesWildcardTLD: token)
        }
        return targetHost == token || targetHost.hasSuffix(".\(token)")
    }

    nonisolated private static func decodeURLSafeBase64UTF8(_ raw: String) -> String? {
        var cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard !cleaned.isEmpty else { return nil }
        let rem = cleaned.count % 4
        if rem != 0 {
            cleaned += String(repeating: "=", count: 4 - rem)
        }
        guard let data = Data(base64Encoded: cleaned),
              var str = String(data: data, encoding: .utf8) else {
            return nil
        }
        while str.last == "\0" { str.removeLast() }
        return str
    }

    nonisolated private static func decodeBasicHTMLEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        var out = raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#x2F;", with: "/", options: .caseInsensitive)
            .replacingOccurrences(of: "&#47;", with: "/")
            .replacingOccurrences(of: "&#x3A;", with: ":", options: .caseInsensitive)
            .replacingOccurrences(of: "&#58;", with: ":")

        if out.contains("&#") {
            var rebuilt = ""
            var cursor = out.startIndex
            while cursor < out.endIndex {
                if out[cursor...].hasPrefix("&#"),
                   let semi = out[cursor...].firstIndex(of: ";") {
                    let body = out[out.index(cursor, offsetBy: 2)..<semi]
                    let codePoint: UInt32?
                    if body.hasPrefix("x") || body.hasPrefix("X") {
                        codePoint = UInt32(body.dropFirst(), radix: 16)
                    } else {
                        codePoint = UInt32(body, radix: 10)
                    }
                    if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                        rebuilt.unicodeScalars.append(scalar)
                        cursor = out.index(after: semi)
                        continue
                    }
                }
                rebuilt.append(out[cursor])
                cursor = out.index(after: cursor)
            }
            out = rebuilt
        }
        return out
    }

    nonisolated private static func hasExplicitNonHTTPSScheme(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stopSet = CharacterSet(charactersIn: "/?#")
        let beforeDelim = trimmed.unicodeScalars.prefix(while: { !stopSet.contains($0) })
        let prefixStr = String(String.UnicodeScalarView(beforeDelim))
        guard let colonIdx = prefixStr.firstIndex(of: ":") else {
            return false
        }
        let schemePart = String(prefixStr[..<colonIdx]).lowercased()
        if schemePart == "http" || schemePart == "https" {
            return false
        }
        let afterColon = prefixStr[prefixStr.index(after: colonIdx)...]
        if schemePart.contains("."), !afterColon.isEmpty, afterColon.allSatisfy(\.isNumber) {
            // `host:port` without scheme (safe for `+https` prefixing)
            return false
        }
        return true
    }

    nonisolated private static func validatedHTTPSURL(from raw: String, differentFrom currentURL: URL) -> URL? {
        var candidate = raw
        if candidate.contains(" ") {
            candidate = candidate.replacingOccurrences(of: " ", with: "%20")
        }
        guard let parsed = URL(string: candidate),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = parsed.host(),
              !host.isEmpty,
              (host.contains(".") || host == "localhost"),
              parsed != currentURL else {
            return nil
        }
        return parsed
    }

    private func ruleLists(for tier: CosmeticTier) -> [WKContentRuleList] {
        var lists = compiledNetworkLists
        switch tier {
        case .full:
            lists.append(contentsOf: compiledGenericCosmeticLists)
            lists.append(contentsOf: compiledSpecificCosmeticLists)
        case .specificOnly:
            lists.append(contentsOf: compiledSpecificCosmeticLists)
        case .genericOnly:
            lists.append(contentsOf: compiledGenericCosmeticLists)
        case .none:
            break
        }
        if let compiledUserRuleList {
            lists.append(compiledUserRuleList)
        }
        return lists
    }

    public func isHostBypassed(_ rawHost: String?) -> Bool {
        guard let normalized = normalizeBypassHost(rawHost) else { return false }
        return bypassedHosts.contains(normalized)
    }

    public func effectiveShieldEnabled(globalEnabled: Bool, forHost rawHost: String?) -> Bool {
        globalEnabled && !isHostBypassed(rawHost)
    }

    public func setHostBypassed(_ bypassed: Bool, for rawHost: String?) async {
        guard let normalized = normalizeBypassHost(rawHost) else { return }
        let changed: Bool
        if bypassed {
            changed = bypassedHosts.insert(normalized).inserted
        } else {
            changed = bypassedHosts.remove(normalized) != nil
        }
        if changed {
            persistBypassedHosts()
        }
        await reapplyToAttachedControllers(matchingHost: normalized)
    }

    private func persistBypassedHosts() {
        LiveContainerEnvironment.sharedDefaults.set(
            bypassedHosts.sorted(),
            forKey: Self.bypassedHostsKey + stateDefaultsNamespace
        )
    }

    /// Clears legacy global bypassed hosts from memory once `BrowserSQLiteStore` migrates them
    /// into Default Profile's `site_rules` so secondary profiles stay strictly isolated.
    public func clearLegacyBypassedHosts() {
        guard stateDefaultsNamespace.isEmpty else { return }
        bypassedHosts.removeAll(keepingCapacity: false)
    }

    // MARK: - WebKit Attachment & Host-Scoped Script Injection

    private func normalizeScriptletHost(_ rawHost: String?) -> String? {
        DomainNormalizer.normalizeRuleMatchHost(rawHost)
    }

    nonisolated private static func wildcardCandidatePrefixes(forNormalizedHost normalized: String) -> [String] {
        let labels = normalized.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return [] }
        var candidates: [String] = []
        candidates.reserveCapacity(labels.count * 2)
        // Candidate prefixes before 1-label TLD
        let endOne = labels.count - 1
        for start in 0..<endOne {
            candidates.append(labels[start..<endOne].joined(separator: "."))
        }
        // Candidate prefixes before 2-label compound PSL (e.g., co.uk, com.cn)
        if labels.count >= 3 {
            let twoLabel = "\(labels[labels.count - 2]).\(labels[labels.count - 1])"
            if DomainNormalizer.isCompoundPublicSuffix(twoLabel) {
                let endTwo = labels.count - 2
                for start in 0..<endTwo {
                    candidates.append(labels[start..<endTwo].joined(separator: "."))
                }
            }
        }
        return candidates
    }

    public func validateUserRules(_ text: String) -> UserRulesValidationSummary {
        let (_, total, compiledCount, unsupported) = WebKitRuleCompiler.parseUserRulesText(text)
        return UserRulesValidationSummary(
            totalNonCommentLines: total,
            compiledCount: compiledCount,
            unsupportedLines: unsupported
        )
    }

    @discardableResult
    public func saveUserRules(_ text: String) async -> UserRulesValidationSummary {
        await ensureWarmedUp()
        let normalizedIncoming = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedExisting = self.userRulesText.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedIncoming == normalizedExisting {
            return validateUserRules(self.userRulesText)
        }
        let parsed = await Task.detached(priority: .userInitiated) {
            let result = WebKitRuleCompiler.parseUserRulesText(text)
            let flags = Self.buildPersistedHostFlags(from: result.buckets.hostFlagEntries)
            let overlay = Self.makeUserOverlaySnapshot(from: result.buckets, hostFlags: flags)
            let dfaRules = result.buckets.blockAndCosmeticRules + result.buckets.allowRules
            let encodedDFA = dfaRules.isEmpty ? nil : Self.encodeJSONString(dfaRules)
            return (
                total: result.totalNonCommentLines,
                compiledCount: result.compiledLineCount,
                unsupported: result.unsupportedLines,
                overlay: overlay,
                hasDFARules: !dfaRules.isEmpty,
                encodedDFA: encodedDFA
            )
        }.value

        let summary = UserRulesValidationSummary(
            totalNonCommentLines: parsed.total,
            compiledCount: parsed.compiledCount,
            unsupportedLines: parsed.unsupported
        )

        let url = self.userRulesURL
        await Task.detached(priority: .utility) {
            try? Data(text.utf8).write(to: url, options: .atomic)
        }.value

        let hadDFAOverrides = self.userHasDFAOverrides
        let prevDFAOverrideHash = self.userDFAOverrideHash
        let nowHasDFAOverrides = parsed.overlay.hasDFAOverrides
        let nextDFAOverrideHash = parsed.overlay.dfaOverrideHash
        let didDFAOverridesChange = (hadDFAOverrides != nowHasDFAOverrides)
            || (nowHasDFAOverrides && prevDFAOverrideHash != nextDFAOverrideHash)

        self.userRulesText = text
        self.userRulesActiveCount = parsed.compiledCount
        self.applyUserOverlayState(parsed.overlay)
        self.userRulesVersion &+= 1

        let userChunkID = "\(Self.userChunkIdentifierPrefix)\(stateDefaultsNamespace)"
        let userIDKey = Self.compiledUserChunkIDKey + stateDefaultsNamespace
        let verKey = Self.compiledCompilerVersionKey + stateDefaultsNamespace
        if let store = WKContentRuleListStore.default() {
            var chunkDigests = loadCompiledChunkDigests()
            let canPersistDigests = (UserDefaults.standard.string(forKey: verKey) == Self.compilerSchemaVersion)
            if !parsed.hasDFARules {
                try? await store.removeContentRuleList(forIdentifier: userChunkID)
                self.compiledUserRuleList = nil
                UserDefaults.standard.removeObject(forKey: userIDKey)
                chunkDigests.removeValue(forKey: userChunkID)
                if canPersistDigests { saveCompiledChunkDigests(chunkDigests) }
            } else if let encoded = parsed.encodedDFA,
                      let compiled = await compileEncodedChunkResiliently(
                          jsonPayload: encoded,
                          identifier: userChunkID,
                          store: store,
                          digests: &chunkDigests
                      ) {
                self.compiledUserRuleList = compiled
                UserDefaults.standard.set(userChunkID, forKey: userIDKey)
                if canPersistDigests { saveCompiledChunkDigests(chunkDigests) }
            } else if canPersistDigests {
                saveCompiledChunkDigests(chunkDigests)
            }
        }

        if didDFAOverridesChange {
            // Fold user network allows / `#@#` / `$badfilter` / `$elemhide` overrides into community bytecode
            // chunks and rebuild the off-`@MainActor` runtime snapshot together.
            await recompileFromCachedFiles()
            self.userRuleListGeneration &+= 1
        } else {
            let cScriptlets = self.communityScriptlets
            let cCSS = self.communityCSSInjections
            let cProc = self.communityProceduralRules
            let cFlags = self.communityHostFlags
            let cPopups = self.communityPopupRules
            let cURLSkip = self.communityURLSkipRules
            let cRemoveParam = self.communityRemoveParamRules
            let uOverlay = parsed.overlay
            let snapshot = await Task.detached(priority: .userInitiated) {
                Self.buildCompiledRuntimeSnapshot(
                    communityScriptlets: cScriptlets,
                    communityCSSInjections: cCSS,
                    communityProceduralRules: cProc,
                    communityHostFlags: cFlags,
                    communityPopupRules: cPopups,
                    communityURLSkipRules: cURLSkip,
                    communityRemoveParamRules: cRemoveParam,
                    userOverlay: uOverlay
                )
            }.value
            self.applyRuntimeSnapshot(snapshot)
            self.compiledLists = compiledNetworkLists + compiledGenericCosmeticLists + compiledSpecificCosmeticLists + (compiledUserRuleList.map { [$0] } ?? [])
            self.userRuleListGeneration &+= 1
        }

        await propagateUpdatedListsToControllers()
        return summary
    }

    @discardableResult
    public func appendUserRule(_ ruleLine: String) async -> UserRulesValidationSummary {
        await ensureWarmedUp()
        let trimmed = ruleLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return validateUserRules(userRulesText)
        }
        let alreadyPresent = userRulesText.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespaces) == trimmed
        }
        if alreadyPresent {
            return validateUserRules(userRulesText)
        }
        let updated: String
        if userRulesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated = trimmed + "\n"
        } else if userRulesText.hasSuffix("\n") {
            updated = userRulesText + trimmed + "\n"
        } else {
            updated = userRulesText + "\n" + trimmed + "\n"
        }
        return await saveUserRules(updated)
    }

    public func setSubscriptionTrusted(_ trusted: Bool, id: String) async {
        await ensureWarmedUp()
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        guard subscriptions[idx].isTrusted != trusted else { return }
        didMutateSubscriptionsBeforeWarmup = true
        subscriptions[idx].isTrusted = trusted
        await persistSubscriptionsAsync()
        await recompileFromCachedFiles()
        await propagateUpdatedListsToControllers()
    }

    nonisolated private static func buildPersistedHostFlags(
        from entries: [WebKitRuleCompiler.HostFlagEntry]
    ) -> WebKitRuleCompiler.PersistedHostFlags {
        var exact: [String: WebKitRuleCompiler.HostRuleFlags] = [:]
        var wildcards: [String: WebKitRuleCompiler.HostRuleFlags] = [:]
        for entry in entries {
            if entry.domain.hasSuffix(".*") {
                let prefix = String(entry.domain.dropLast(2))
                if !prefix.isEmpty {
                    wildcards[prefix, default: WebKitRuleCompiler.HostRuleFlags()].merge(entry.flags)
                }
            } else {
                exact[entry.domain, default: WebKitRuleCompiler.HostRuleFlags()].merge(entry.flags)
            }
        }
        return WebKitRuleCompiler.PersistedHostFlags(exact: exact, wildcards: wildcards)
    }

    nonisolated private static func hasDFAOverrides(in buckets: WebKitRuleCompiler.CompiledRuleBuckets) -> Bool {
        !buckets.allowRules.isEmpty
            || !buckets.cosmeticAllowRules.isEmpty
            || !buckets.genericCosmeticAllowRules.isEmpty
            || !buckets.specificCosmeticAllowRules.isEmpty
            || !buckets.badfilterKeys.isEmpty
            || !buckets.globalCosmeticExclusions.isEmpty
            || !buckets.domainCosmeticExceptions.isEmpty
    }

    nonisolated private static func feedFNV1aBytes(_ hash: inout UInt64, _ data: Data) {
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        hash ^= 0xFF
        hash &*= 1_099_511_628_211
    }

    nonisolated private static func feedFNV1aString(_ hash: inout UInt64, _ string: String) {
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        hash ^= 0xFE
        hash &*= 1_099_511_628_211
    }

    nonisolated private static func computeDFAOverrideHash(
        from buckets: WebKitRuleCompiler.CompiledRuleBuckets
    ) -> UInt64 {
        guard hasDFAOverrides(in: buckets) else { return 0 }
        var hash: UInt64 = 14_695_981_039_346_656_037

        func feedRuleArray(_ rules: [[String: Any]]) {
            if !rules.isEmpty,
               let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]) {
                feedFNV1aBytes(&hash, data)
            } else {
                hash ^= 0xFD
                hash &*= 1_099_511_628_211
            }
        }

        feedRuleArray(buckets.allowRules)
        feedRuleArray(buckets.cosmeticAllowRules)
        feedRuleArray(buckets.genericCosmeticAllowRules)
        feedRuleArray(buckets.specificCosmeticAllowRules)

        for key in buckets.badfilterKeys.sorted() {
            feedFNV1aString(&hash, key)
        }
        hash ^= 0xFC
        hash &*= 1_099_511_628_211

        for sel in buckets.globalCosmeticExclusions.sorted() {
            feedFNV1aString(&hash, sel)
        }
        hash ^= 0xFB
        hash &*= 1_099_511_628_211

        for sel in buckets.domainCosmeticExceptions.keys.sorted() {
            feedFNV1aString(&hash, sel)
            let doms = buckets.domainCosmeticExceptions[sel] ?? []
            for dom in Set(doms).sorted() {
                feedFNV1aString(&hash, dom)
            }
            hash ^= 0xFA
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    nonisolated private static func makeUserOverlaySnapshot(
        from buckets: WebKitRuleCompiler.CompiledRuleBuckets,
        hostFlags: WebKitRuleCompiler.PersistedHostFlags
    ) -> UserRuleOverlaySnapshot {
        var domainExclSets: [String: Set<String>] = [:]
        domainExclSets.reserveCapacity(buckets.domainCosmeticExceptions.count)
        for (sel, doms) in buckets.domainCosmeticExceptions {
            domainExclSets[sel] = Set(doms)
        }
        let hasOverrides = hasDFAOverrides(in: buckets)
        let overrideHash = hasOverrides ? computeDFAOverrideHash(from: buckets) : 0
        return UserRuleOverlaySnapshot(
            scriptlets: buckets.scriptletRules,
            scriptletExceptions: buckets.scriptletExceptions,
            cssInjections: buckets.cssInjectionRules,
            cssInjectionExceptions: buckets.cssInjectionExceptions,
            proceduralRules: buckets.proceduralRules,
            proceduralExceptions: buckets.proceduralExceptions,
            hostFlags: hostFlags,
            popupRules: buckets.popupRules,
            removeParamRules: buckets.removeParamRules,
            urlSkipRules: buckets.urlSkipRules,
            badfilterKeys: buckets.badfilterKeys,
            globalCosmeticExclusions: buckets.globalCosmeticExclusions,
            domainCosmeticExceptions: domainExclSets,
            hasDFAOverrides: hasOverrides,
            dfaOverrideHash: overrideHash
        )
    }

    private func currentUserOverlaySnapshot() -> UserRuleOverlaySnapshot {
        UserRuleOverlaySnapshot(
            scriptlets: userScriptlets,
            scriptletExceptions: userScriptletExceptions,
            cssInjections: userCSSInjections,
            cssInjectionExceptions: userCSSInjectionExceptions,
            proceduralRules: userProceduralRules,
            proceduralExceptions: userProceduralExceptions,
            hostFlags: userHostFlags,
            popupRules: userPopupRules,
            removeParamRules: userRemoveParamRules,
            urlSkipRules: userURLSkipRules,
            badfilterKeys: userBadfilterKeys,
            globalCosmeticExclusions: userGlobalCosmeticExclusions,
            domainCosmeticExceptions: userDomainCosmeticExceptions,
            hasDFAOverrides: userHasDFAOverrides,
            dfaOverrideHash: userDFAOverrideHash
        )
    }

    private func applyUserOverlayState(_ overlay: UserRuleOverlaySnapshot) {
        self.userScriptlets = overlay.scriptlets
        self.userScriptletExceptions = overlay.scriptletExceptions
        self.userCSSInjections = overlay.cssInjections
        self.userCSSInjectionExceptions = overlay.cssInjectionExceptions
        self.userProceduralRules = overlay.proceduralRules
        self.userProceduralExceptions = overlay.proceduralExceptions
        self.userHostFlags = overlay.hostFlags
        self.userPopupRules = overlay.popupRules
        self.userRemoveParamRules = overlay.removeParamRules
        self.userURLSkipRules = overlay.urlSkipRules
        self.userBadfilterKeys = overlay.badfilterKeys
        self.userGlobalCosmeticExclusions = overlay.globalCosmeticExclusions
        self.userDomainCosmeticExceptions = overlay.domainCosmeticExceptions
        self.userHasDFAOverrides = overlay.hasDFAOverrides
        self.userDFAOverrideHash = overlay.dfaOverrideHash
    }

    private func applyRuntimeSnapshot(_ snapshot: CompiledRuntimeSnapshot) {
        self.compiledScriptletRules = snapshot.scriptletRules
        self.scriptletIndexByHost = snapshot.scriptletIndexByHost
        self.scriptletWildcardIndexByPrefix = snapshot.scriptletWildcardIndexByPrefix
        self.clickScriptletIndexByHost = snapshot.clickScriptletIndexByHost
        self.clickScriptletWildcardIndexByPrefix = snapshot.clickScriptletWildcardIndexByPrefix

        self.compiledCSSInjectionRules = snapshot.cssInjectionRules
        self.compiledCSSInjectionCount = snapshot.cssInjectionRules.count
        self.cssIndexByHost = snapshot.cssIndexByHost
        self.cssWildcardIndexByPrefix = snapshot.cssWildcardIndexByPrefix
        self.genericCSSIndices = snapshot.genericCSSIndices
        self.genericCSSWithExclusionPositions = snapshot.genericCSSWithExclusionPositions

        self.compiledProceduralRules = snapshot.proceduralRules
        self.compiledProceduralRuleCount = snapshot.proceduralRules.count
        self.procIndexByHost = snapshot.procIndexByHost
        self.procWildcardIndexByPrefix = snapshot.procWildcardIndexByPrefix
        self.genericProcIndices = snapshot.genericProcIndices
        self.genericProcWithExclusionPositions = snapshot.genericProcWithExclusionPositions

        self.compiledHostFlags = snapshot.hostFlags
        self.popupIndex = snapshot.popupIndex

        self.urlHygieneIndex = snapshot.urlHygieneIndex
        self.compiledURLHygieneRuleCount = snapshot.urlSkipRules.count + snapshot.removeParamRules.count
        self.runtimeSnapshotGeneration &+= 1

        self.perHostScriptletCache.removeAll(keepingCapacity: true)
        self.perHostCSSCache.removeAll(keepingCapacity: true)
        self.perHostProceduralCache.removeAll(keepingCapacity: true)
    }

    nonisolated private static func buildCompiledRuntimeSnapshot(
        communityScriptlets: [WebKitRuleCompiler.CompiledScriptletRule],
        communityCSSInjections: [WebKitRuleCompiler.CompiledCSSInjectionRule],
        communityProceduralRules: [WebKitRuleCompiler.CompiledProceduralRule],
        communityHostFlags: WebKitRuleCompiler.PersistedHostFlags,
        communityPopupRules: [WebKitRuleCompiler.CompiledPopupRule],
        communityURLSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule],
        communityRemoveParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule],
        userOverlay: UserRuleOverlaySnapshot
    ) -> CompiledRuntimeSnapshot {
        let mergedScriptlets: [WebKitRuleCompiler.CompiledScriptletRule]
        if userOverlay.scriptlets.isEmpty && userOverlay.scriptletExceptions.isEmpty {
            mergedScriptlets = communityScriptlets
        } else if userOverlay.scriptletExceptions.isEmpty {
            mergedScriptlets = communityScriptlets + userOverlay.scriptlets
        } else {
            let filtered = WebKitRuleCompiler.resolveScriptletRules(
                communityScriptlets,
                exceptions: userOverlay.scriptletExceptions,
                maxRules: Self.maxGlobalScriptletRules
            )
            mergedScriptlets = userOverlay.scriptlets.isEmpty ? filtered : (filtered + userOverlay.scriptlets)
        }
        let sIdx = buildScriptletHostIndex(from: mergedScriptlets)

        var combinedCSSExceptions = userOverlay.cssInjectionExceptions
        if !userOverlay.globalCosmeticExclusions.isEmpty || !userOverlay.domainCosmeticExceptions.isEmpty {
            combinedCSSExceptions.reserveCapacity(
                combinedCSSExceptions.count
                + userOverlay.globalCosmeticExclusions.count
                + userOverlay.domainCosmeticExceptions.count
            )
            for sel in userOverlay.globalCosmeticExclusions {
                combinedCSSExceptions.append(
                    WebKitRuleCompiler.CSSInjectionExceptionRule(
                        domains: [],
                        selector: sel,
                        declarations: "display: none !important;"
                    )
                )
            }
            for (sel, doms) in userOverlay.domainCosmeticExceptions where !doms.isEmpty {
                combinedCSSExceptions.append(
                    WebKitRuleCompiler.CSSInjectionExceptionRule(
                        domains: Array(doms),
                        selector: sel,
                        declarations: "display: none !important;"
                    )
                )
            }
        }
        let mergedCSS: [WebKitRuleCompiler.CompiledCSSInjectionRule]
        if userOverlay.cssInjections.isEmpty && combinedCSSExceptions.isEmpty {
            mergedCSS = communityCSSInjections
        } else if combinedCSSExceptions.isEmpty {
            mergedCSS = communityCSSInjections + userOverlay.cssInjections
        } else {
            let filtered = WebKitRuleCompiler.resolveCSSInjectionRules(
                communityCSSInjections,
                exceptions: combinedCSSExceptions
            )
            mergedCSS = userOverlay.cssInjections.isEmpty ? filtered : (filtered + userOverlay.cssInjections)
        }
        let cIdx = buildCSSHostIndex(from: mergedCSS)

        var combinedProcExceptions = userOverlay.proceduralExceptions
        if !userOverlay.globalCosmeticExclusions.isEmpty || !userOverlay.domainCosmeticExceptions.isEmpty {
            combinedProcExceptions.reserveCapacity(
                combinedProcExceptions.count
                + userOverlay.globalCosmeticExclusions.count
                + userOverlay.domainCosmeticExceptions.count
            )
            for sel in userOverlay.globalCosmeticExclusions {
                combinedProcExceptions.append(
                    WebKitRuleCompiler.ProceduralExceptionRule(domains: [], rawSelector: sel)
                )
            }
            for (sel, doms) in userOverlay.domainCosmeticExceptions where !doms.isEmpty {
                combinedProcExceptions.append(
                    WebKitRuleCompiler.ProceduralExceptionRule(domains: Array(doms), rawSelector: sel)
                )
            }
        }
        let mergedProc: [WebKitRuleCompiler.CompiledProceduralRule]
        if userOverlay.proceduralRules.isEmpty && combinedProcExceptions.isEmpty {
            mergedProc = communityProceduralRules
        } else if combinedProcExceptions.isEmpty {
            mergedProc = communityProceduralRules + userOverlay.proceduralRules
        } else {
            let filtered = WebKitRuleCompiler.resolveProceduralRules(
                communityProceduralRules,
                exceptions: combinedProcExceptions
            )
            mergedProc = userOverlay.proceduralRules.isEmpty ? filtered : (filtered + userOverlay.proceduralRules)
        }
        let pIdx = buildProceduralHostIndex(from: mergedProc)

        let mergedFlags: WebKitRuleCompiler.PersistedHostFlags
        if userOverlay.hostFlags.exact.isEmpty && userOverlay.hostFlags.wildcards.isEmpty {
            mergedFlags = communityHostFlags
        } else {
            var copy = communityHostFlags
            for (dom, f) in userOverlay.hostFlags.exact {
                copy.exact[dom, default: WebKitRuleCompiler.HostRuleFlags()].merge(f)
            }
            for (prefix, f) in userOverlay.hostFlags.wildcards {
                copy.wildcards[prefix, default: WebKitRuleCompiler.HostRuleFlags()].merge(f)
            }
            mergedFlags = copy
        }

        let mergedPopups: [WebKitRuleCompiler.CompiledPopupRule]
        if userOverlay.popupRules.isEmpty && userOverlay.badfilterKeys.isEmpty {
            mergedPopups = communityPopupRules
        } else if userOverlay.badfilterKeys.isEmpty {
            mergedPopups = communityPopupRules + userOverlay.popupRules
        } else {
            let filtered = communityPopupRules.filter { !userOverlay.badfilterKeys.contains($0.canonicalKey) }
            mergedPopups = userOverlay.popupRules.isEmpty ? filtered : (filtered + userOverlay.popupRules)
        }
        let popIndex = buildPopupIndex(from: mergedPopups)

        let mergedURLSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule]
        if userOverlay.urlSkipRules.isEmpty && userOverlay.badfilterKeys.isEmpty {
            mergedURLSkipRules = communityURLSkipRules
        } else if userOverlay.badfilterKeys.isEmpty {
            mergedURLSkipRules = communityURLSkipRules + userOverlay.urlSkipRules
        } else {
            let filtered = communityURLSkipRules.filter { !userOverlay.badfilterKeys.contains($0.badfilterKey) }
            mergedURLSkipRules = userOverlay.urlSkipRules.isEmpty ? filtered : (filtered + userOverlay.urlSkipRules)
        }

        let mergedRemoveParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule]
        if userOverlay.removeParamRules.isEmpty && userOverlay.badfilterKeys.isEmpty {
            mergedRemoveParamRules = communityRemoveParamRules
        } else if userOverlay.badfilterKeys.isEmpty {
            mergedRemoveParamRules = communityRemoveParamRules + userOverlay.removeParamRules
        } else {
            let filtered = communityRemoveParamRules.filter { !userOverlay.badfilterKeys.contains($0.badfilterKey) }
            mergedRemoveParamRules = userOverlay.removeParamRules.isEmpty ? filtered : (filtered + userOverlay.removeParamRules)
        }

        let hygieneIndex = buildURLHygieneIndex(
            urlSkipRules: mergedURLSkipRules,
            removeParamRules: mergedRemoveParamRules
        )

        return CompiledRuntimeSnapshot(
            scriptletRules: mergedScriptlets,
            cssInjectionRules: mergedCSS,
            proceduralRules: mergedProc,
            hostFlags: mergedFlags,
            urlSkipRules: mergedURLSkipRules,
            removeParamRules: mergedRemoveParamRules,
            scriptletIndexByHost: sIdx.nonClickExact,
            scriptletWildcardIndexByPrefix: sIdx.nonClickWildcards,
            clickScriptletIndexByHost: sIdx.clickExact,
            clickScriptletWildcardIndexByPrefix: sIdx.clickWildcards,
            cssIndexByHost: cIdx.exact,
            cssWildcardIndexByPrefix: cIdx.wildcards,
            genericCSSIndices: cIdx.generic,
            genericCSSWithExclusionPositions: cIdx.genericWithExclPos,
            procIndexByHost: pIdx.exact,
            procWildcardIndexByPrefix: pIdx.wildcards,
            genericProcIndices: pIdx.generic,
            genericProcWithExclusionPositions: pIdx.genericWithExclPos,
            popupIndex: popIndex,
            urlHygieneIndex: hygieneIndex
        )
    }

    private func rebuildMergedArtifacts() {
        let snapshot = Self.buildCompiledRuntimeSnapshot(
            communityScriptlets: communityScriptlets,
            communityCSSInjections: communityCSSInjections,
            communityProceduralRules: communityProceduralRules,
            communityHostFlags: communityHostFlags,
            communityPopupRules: communityPopupRules,
            communityURLSkipRules: communityURLSkipRules,
            communityRemoveParamRules: communityRemoveParamRules,
            userOverlay: currentUserOverlaySnapshot()
        )
        applyRuntimeSnapshot(snapshot)
    }

    private struct IndexMatchResult {
        static let empty = IndexMatchResult(
            key: "",
            isGenericUnconditional: false,
            allGenericMatched: false,
            excludedGenericPositions: [],
            specificIndices: [],
            clickIndices: []
        )
        let key: String
        let isGenericUnconditional: Bool
        let allGenericMatched: Bool
        let excludedGenericPositions: Set<Int>
        let specificIndices: [Int]
        let clickIndices: [Int]
    }

    nonisolated private static func hostMatchesDomainExclusion(_ normalized: String, excludedDomains: [String]) -> Bool {
        guard !excludedDomains.isEmpty else { return false }
        return excludedDomains.contains { ex in
            if ex.hasSuffix(".*") {
                return DomainNormalizer.host(normalized, matchesWildcardTLD: ex)
            }
            return normalized == ex || normalized.hasSuffix(".\(ex)")
        }
    }

    private static func collectMatchingSpecificIndices(
        forNormalizedHost normalized: String,
        exactMap: [String: [Int]],
        wildcardMap: [String: [Int]],
        ruleExcludedDomains: (Int) -> [String]?
    ) -> [Int] {
        guard !exactMap.isEmpty || !wildcardMap.isEmpty else { return [] }
        var matched: [Int] = []
        var seen: Set<Int>?

        func collect(from bucket: [Int]) {
            for idx in bucket {
                guard let excludedDomains = ruleExcludedDomains(idx) else { continue }
                if seen == nil { seen = Set<Int>() }
                guard seen!.insert(idx).inserted else { continue }
                if !Self.hostMatchesDomainExclusion(normalized, excludedDomains: excludedDomains) {
                    matched.append(idx)
                }
            }
        }

        if !exactMap.isEmpty {
            var suffix = normalized
            while !suffix.isEmpty {
                if let bucket = exactMap[suffix] {
                    collect(from: bucket)
                }
                guard let dot = suffix.firstIndex(of: ".") else { break }
                suffix = String(suffix[suffix.index(after: dot)...])
            }
        }
        if !wildcardMap.isEmpty {
            for prefix in Self.wildcardCandidatePrefixes(forNormalizedHost: normalized) {
                if let bucket = wildcardMap[prefix],
                   DomainNormalizer.host(normalized, matchesWildcardTLD: "\(prefix).*") {
                    collect(from: bucket)
                }
            }
        }
        return matched
    }

    private func matchNonClickScriptlets(forNormalizedHost normalized: String) -> IndexMatchResult {
        let indices = Self.collectMatchingSpecificIndices(
            forNormalizedHost: normalized,
            exactMap: scriptletIndexByHost,
            wildcardMap: scriptletWildcardIndexByPrefix
        ) { idx in
            guard idx < compiledScriptletRules.count else { return nil }
            return compiledScriptletRules[idx].excludedDomains
        }
        guard !indices.isEmpty else { return .empty }
        let sorted = indices.sorted()
        return IndexMatchResult(
            key: sorted.map(String.init).joined(separator: ","),
            isGenericUnconditional: false,
            allGenericMatched: false,
            excludedGenericPositions: [],
            specificIndices: indices,
            clickIndices: []
        )
    }

    private func matchCSSRules(forNormalizedHost normalized: String, tier: CosmeticTier) -> IndexMatchResult {
        guard tier != .none, !compiledCSSInjectionRules.isEmpty else { return .empty }
        let allowGeneric = (tier == .full || tier == .genericOnly)
        let allowSpecific = (tier == .full || tier == .specificOnly)

        var matchedGeneric = false
        var allGenericMatched = false
        var excludedGenPos: Set<Int> = []
        if allowGeneric && !genericCSSIndices.isEmpty {
            for pos in genericCSSWithExclusionPositions {
                let ruleIdx = genericCSSIndices[pos]
                if Self.hostMatchesDomainExclusion(normalized, excludedDomains: compiledCSSInjectionRules[ruleIdx].excludedDomains) {
                    excludedGenPos.insert(pos)
                }
            }
            if excludedGenPos.count < genericCSSIndices.count {
                matchedGeneric = true
                allGenericMatched = excludedGenPos.isEmpty
            }
        }

        let specific = allowSpecific ? Self.collectMatchingSpecificIndices(
            forNormalizedHost: normalized,
            exactMap: cssIndexByHost,
            wildcardMap: cssWildcardIndexByPrefix
        ) { idx in
            guard idx < compiledCSSInjectionRules.count else { return nil }
            return compiledCSSInjectionRules[idx].excludedDomains
        } : []

        guard matchedGeneric || !specific.isEmpty else { return .empty }

        let genericPart: String
        if !matchedGeneric {
            genericPart = ""
        } else if allGenericMatched {
            genericPart = "G"
        } else {
            genericPart = "gx:" + excludedGenPos.sorted().map(String.init).joined(separator: ",")
        }

        let key: String
        let isGenericUnconditional: Bool
        if specific.isEmpty {
            key = genericPart
            isGenericUnconditional = allGenericMatched
        } else {
            let sPart = specific.sorted().map(String.init).joined(separator: ",")
            key = "S:\(genericPart)|\(sPart)"
            isGenericUnconditional = false
        }
        return IndexMatchResult(
            key: key,
            isGenericUnconditional: isGenericUnconditional,
            allGenericMatched: allGenericMatched,
            excludedGenericPositions: excludedGenPos,
            specificIndices: specific,
            clickIndices: []
        )
    }

    private func matchProceduralAndClickRules(forNormalizedHost normalized: String, tier: CosmeticTier) -> IndexMatchResult {
        guard !compiledProceduralRules.isEmpty || !compiledScriptletRules.isEmpty else { return .empty }
        let allowGeneric = (tier == .full || tier == .genericOnly)
        let allowSpecific = (tier == .full || tier == .specificOnly)

        var matchedGeneric = false
        var allGenericMatched = false
        var excludedGenPos: Set<Int> = []
        if tier != .none && allowGeneric && !genericProcIndices.isEmpty {
            for pos in genericProcWithExclusionPositions {
                let ruleIdx = genericProcIndices[pos]
                if Self.hostMatchesDomainExclusion(normalized, excludedDomains: compiledProceduralRules[ruleIdx].excludedDomains) {
                    excludedGenPos.insert(pos)
                }
            }
            if excludedGenPos.count < genericProcIndices.count {
                matchedGeneric = true
                allGenericMatched = excludedGenPos.isEmpty
            }
        }

        let specificProc = (tier != .none && allowSpecific) ? Self.collectMatchingSpecificIndices(
            forNormalizedHost: normalized,
            exactMap: procIndexByHost,
            wildcardMap: procWildcardIndexByPrefix
        ) { idx in
            guard idx < compiledProceduralRules.count else { return nil }
            return compiledProceduralRules[idx].excludedDomains
        } : []

        let clickIndices = Self.collectMatchingSpecificIndices(
            forNormalizedHost: normalized,
            exactMap: clickScriptletIndexByHost,
            wildcardMap: clickScriptletWildcardIndexByPrefix
        ) { idx in
            guard idx < compiledScriptletRules.count else { return nil }
            return compiledScriptletRules[idx].excludedDomains
        }

        guard matchedGeneric || !specificProc.isEmpty || !clickIndices.isEmpty else { return .empty }

        let genericPart: String
        if !matchedGeneric {
            genericPart = ""
        } else if allGenericMatched {
            genericPart = "G"
        } else {
            genericPart = "gx:" + excludedGenPos.sorted().map(String.init).joined(separator: ",")
        }

        let key: String
        let isGenericUnconditional: Bool
        if specificProc.isEmpty && clickIndices.isEmpty {
            key = genericPart
            isGenericUnconditional = allGenericMatched
        } else {
            let pPart = specificProc.sorted().map(String.init).joined(separator: ",")
            let cPart = clickIndices.sorted().map(String.init).joined(separator: ",")
            key = "P:\(genericPart)|\(pPart)|c:\(cPart)"
            isGenericUnconditional = false
        }
        return IndexMatchResult(
            key: key,
            isGenericUnconditional: isGenericUnconditional,
            allGenericMatched: allGenericMatched,
            excludedGenericPositions: excludedGenPos,
            specificIndices: specificProc,
            clickIndices: clickIndices
        )
    }

    /// O(1) index-only lookup returning a canonical cache token without building JS strings or
    /// embedding the raw hostname when only generic rules apply, so cross-site navigations keep
    /// a single JSC bytecode cache without `removeAllUserScripts()` churn.
    public func scriptletCacheKey(forHost rawHost: String?, tier: CosmeticTier = .full) -> String {
        guard let normalized = normalizeScriptletHost(rawHost) else {
            return ""
        }
        let sMatch = matchNonClickScriptlets(forNormalizedHost: normalized)
        let cMatch = matchCSSRules(forNormalizedHost: normalized, tier: tier)
        let pMatch = matchProceduralAndClickRules(forNormalizedHost: normalized, tier: tier)

        guard !sMatch.key.isEmpty || !cMatch.key.isEmpty || !pMatch.key.isEmpty else {
            return ""
        }
        if sMatch.key.isEmpty
            && (cMatch.key.isEmpty || cMatch.isGenericUnconditional)
            && (pMatch.key.isEmpty || pMatch.isGenericUnconditional) {
            return "G|\(tier)|u\(userRulesVersion)"
        }
        return "S:\(sMatch.key)|C:\(cMatch.key)|P:\(pMatch.key)|u\(userRulesVersion)"
    }

    public func matchedScriptletCount(forHost rawHost: String?) -> Int {
        guard let normalized = normalizeScriptletHost(rawHost) else {
            return 0
        }
        let nonClickCount = matchNonClickScriptlets(forNormalizedHost: normalized).specificIndices.count
        let clickCount = Self.collectMatchingSpecificIndices(
            forNormalizedHost: normalized,
            exactMap: clickScriptletIndexByHost,
            wildcardMap: clickScriptletWildcardIndexByPrefix
        ) { idx in
            guard idx < compiledScriptletRules.count else { return nil }
            return compiledScriptletRules[idx].excludedDomains
        }.count
        return nonClickCount + clickCount
    }

    private func resolveCachedUserScript(
        cacheKey: String,
        cache: inout [String: CachedHostScriptEntry],
        injectionTime: WKUserScriptInjectionTime,
        contentWorld: WKContentWorld
    ) -> (script: WKUserScript, sourceHash: UInt64)? {
        guard case .ready(let maybeSource, let sourceHash, let maybeScript) = cache[cacheKey] else {
            return nil
        }
        if let maybeScript {
            return (maybeScript, sourceHash)
        }
        guard let source = maybeSource, !source.isEmpty else { return nil }
        let script = WKUserScript(
            source: source,
            injectionTime: injectionTime,
            forMainFrameOnly: false,
            in: contentWorld
        )
        cache[cacheKey] = .ready(source: nil, sourceHash: sourceHash, script: script)
        return (script, sourceHash)
    }

    private func resolveCSSEntry(forHost rawHost: String?, tier: CosmeticTier) -> String? {
        guard let normalized = normalizeScriptletHost(rawHost) else {
            return nil
        }
        let match = matchCSSRules(forNormalizedHost: normalized, tier: tier)
        guard !match.key.isEmpty else {
            return nil
        }
        let cacheKey = "\(match.key)|u\(userRulesVersion)"
        if perHostCSSCache[cacheKey] != nil {
            return cacheKey
        }

        var matched: [WebKitRuleCompiler.CompiledCSSInjectionRule] = []
        if match.allGenericMatched {
            matched.reserveCapacity(genericCSSIndices.count + match.specificIndices.count)
            for idx in genericCSSIndices {
                matched.append(compiledCSSInjectionRules[idx])
            }
        } else if (tier == .full || tier == .genericOnly), match.excludedGenericPositions.count < genericCSSIndices.count {
            for (pos, idx) in genericCSSIndices.enumerated() where !match.excludedGenericPositions.contains(pos) {
                matched.append(compiledCSSInjectionRules[idx])
            }
        }
        for idx in match.specificIndices {
            matched.append(compiledCSSInjectionRules[idx])
        }

        if perHostCSSCache.count >= 128 {
            perHostCSSCache.removeAll(keepingCapacity: true)
        }
        guard !matched.isEmpty else {
            perHostCSSCache[cacheKey] = .empty
            return nil
        }
        let built = BrowserInjectedScripts.buildCSSInjectionScript(rules: matched)
        guard !built.isEmpty else {
            perHostCSSCache[cacheKey] = .empty
            return nil
        }
        perHostCSSCache[cacheKey] = .ready(
            source: built,
            sourceHash: Self.stableFNV1aHash(built),
            script: nil
        )
        return cacheKey
    }

    public func cssInjectionScriptSource(forHost rawHost: String?, tier: CosmeticTier = .full) -> String? {
        guard let cacheKey = resolveCSSEntry(forHost: rawHost, tier: tier),
              case .ready(let source, _, let script) = perHostCSSCache[cacheKey] else {
            return nil
        }
        let resolved = source ?? script?.source
        return (resolved?.isEmpty == false) ? resolved : nil
    }

    private func cssInjectionUserScript(forHost rawHost: String?, tier: CosmeticTier = .full) -> (script: WKUserScript, sourceHash: UInt64)? {
        guard let cacheKey = resolveCSSEntry(forHost: rawHost, tier: tier) else {
            return nil
        }
        return resolveCachedUserScript(
            cacheKey: cacheKey,
            cache: &perHostCSSCache,
            injectionTime: .atDocumentStart,
            contentWorld: .defaultClient
        )
    }

    private func resolveProceduralEntry(forHost rawHost: String?, tier: CosmeticTier) -> String? {
        guard let normalized = normalizeScriptletHost(rawHost) else {
            return nil
        }
        let match = matchProceduralAndClickRules(forNormalizedHost: normalized, tier: tier)
        guard !match.key.isEmpty else {
            return nil
        }
        let cacheKey = "\(match.key)|u\(userRulesVersion)"
        if perHostProceduralCache[cacheKey] != nil {
            return cacheKey
        }

        var matchedProc: [WebKitRuleCompiler.CompiledProceduralRule] = []
        if tier != .none {
            if match.allGenericMatched {
                matchedProc.reserveCapacity(genericProcIndices.count + match.specificIndices.count)
                for idx in genericProcIndices {
                    matchedProc.append(compiledProceduralRules[idx])
                }
            } else if (tier == .full || tier == .genericOnly), match.excludedGenericPositions.count < genericProcIndices.count {
                for (pos, idx) in genericProcIndices.enumerated() where !match.excludedGenericPositions.contains(pos) {
                    matchedProc.append(compiledProceduralRules[idx])
                }
            }
            for idx in match.specificIndices {
                matchedProc.append(compiledProceduralRules[idx])
            }
        }
        let clickRules = match.clickIndices.map { compiledScriptletRules[$0] }

        if perHostProceduralCache.count >= 128 {
            perHostProceduralCache.removeAll(keepingCapacity: true)
        }
        guard !matchedProc.isEmpty || !clickRules.isEmpty else {
            perHostProceduralCache[cacheKey] = .empty
            return nil
        }

        let built = BrowserInjectedScripts.buildProceduralRuntimeScript(
            proceduralRules: matchedProc,
            clickRules: clickRules
        )
        guard !built.isEmpty else {
            perHostProceduralCache[cacheKey] = .empty
            return nil
        }
        perHostProceduralCache[cacheKey] = .ready(
            source: built,
            sourceHash: Self.stableFNV1aHash(built),
            script: nil
        )
        return cacheKey
    }

    public func proceduralRuntimeScriptSource(forHost rawHost: String?, tier: CosmeticTier = .full) -> String? {
        guard let cacheKey = resolveProceduralEntry(forHost: rawHost, tier: tier),
              case .ready(let source, _, let script) = perHostProceduralCache[cacheKey] else {
            return nil
        }
        let resolved = source ?? script?.source
        return (resolved?.isEmpty == false) ? resolved : nil
    }

    private func proceduralRuntimeUserScript(forHost rawHost: String?, tier: CosmeticTier = .full) -> (script: WKUserScript, sourceHash: UInt64)? {
        guard let cacheKey = resolveProceduralEntry(forHost: rawHost, tier: tier) else {
            return nil
        }
        return resolveCachedUserScript(
            cacheKey: cacheKey,
            cache: &perHostProceduralCache,
            injectionTime: .atDocumentEnd,
            contentWorld: .defaultClient
        )
    }

    /// Prunes extra third-party subframe scriptlets when navigating to a new main-frame host
    /// without tearing down base `WKUserScript`s when the base script signature is unchanged.
    public func pruneSubframeScriptletsIfMainHostChanged(
        to rawMainHost: String?,
        on controller: WKUserContentController
    ) {
        let normalizedMain = normalizeScriptletHost(rawMainHost)
        guard let tracker = injectedSubframeHostsByController.object(forKey: controller) else { return }
        guard tracker.currentMainHost != normalizedMain else { return }
        tracker.currentMainHost = normalizedMain
        guard !tracker.subframeScripts.isEmpty else { return }
        controller.removeAllUserScripts()
        for base in tracker.baseScripts {
            controller.addUserScript(base)
        }
        tracker.subframeScripts.removeAll(keepingCapacity: true)
        tracker.injectedSourceHashes = tracker.baseSourceHashes
        tracker.injectedHosts.removeAll(keepingCapacity: true)
        if let normalizedMain {
            tracker.injectedHosts.insert(normalizedMain)
        }
    }

    private func resolveScriptletEntry(forHost rawHost: String?) -> String? {
        guard let normalized = normalizeScriptletHost(rawHost) else {
            return nil
        }
        let match = matchNonClickScriptlets(forNormalizedHost: normalized)
        guard !match.key.isEmpty else {
            return nil
        }
        let cacheKey = "\(match.key)|u\(userRulesVersion)"
        if perHostScriptletCache[cacheKey] != nil {
            return cacheKey
        }

        let matched = match.specificIndices.map { compiledScriptletRules[$0] }
        if perHostScriptletCache.count >= 128 {
            perHostScriptletCache.removeAll(keepingCapacity: true)
        }
        guard !matched.isEmpty else {
            perHostScriptletCache[cacheKey] = .empty
            return nil
        }

        let built = BrowserInjectedScripts.buildScriptletRuntimeScript(rules: matched, excludeClickElement: true)
        guard !built.isEmpty else {
            perHostScriptletCache[cacheKey] = .empty
            return nil
        }
        perHostScriptletCache[cacheKey] = .ready(
            source: built,
            sourceHash: Self.stableFNV1aHash(built),
            script: nil
        )
        return cacheKey
    }

    /// Builds or retrieves the cached minimal scriptlet runtime for a single host (~2–6 KB instead of 398 KB).
    /// Returns `nil` when zero `.page` scriptlet rules match the host (`0 KB` injected on ~95% of websites).
    public func scriptletSource(forHost rawHost: String?) -> String? {
        guard let cacheKey = resolveScriptletEntry(forHost: rawHost),
              case .ready(let source, _, let script) = perHostScriptletCache[cacheKey] else {
            return nil
        }
        let resolved = source ?? script?.source
        return (resolved?.isEmpty == false) ? resolved : nil
    }

    private func scriptletUserScript(forHost rawHost: String?) -> (script: WKUserScript, sourceHash: UInt64)? {
        guard let cacheKey = resolveScriptletEntry(forHost: rawHost) else {
            return nil
        }
        return resolveCachedUserScript(
            cacheKey: cacheKey,
            cache: &perHostScriptletCache,
            injectionTime: .atDocumentStart,
            contentWorld: .page
        )
    }

    @discardableResult
    public func ensureSubframeScriptlets(
        forHost subframeHost: String?,
        on controller: WKUserContentController,
        shieldEnabled: Bool,
        mainHost: String? = nil
    ) -> Bool {
        ensureSubframeShieldInjections(
            forHost: subframeHost,
            on: controller,
            shieldEnabled: shieldEnabled,
            mainHost: mainHost
        )
    }

    /// Lazily appends host-scoped scriptlets, `#$#` CSS injections, and `#?#` procedural rules for a
    /// third-party iframe host on `controller` without clearing existing user scripts.
    @discardableResult
    public func ensureSubframeShieldInjections(
        forHost rawHost: String?,
        on controller: WKUserContentController,
        shieldEnabled: Bool,
        mainHost: String? = nil
    ) -> Bool {
        let existingTracker = injectedSubframeHostsByController.object(forKey: controller)
        let normalizedMain = normalizeScriptletHost(mainHost) ?? existingTracker?.currentMainHost
        let trustCallerShield = attachedControllers.first(where: { $0.controller === controller })?.profileID != nil
        guard trustCallerShield ? shieldEnabled : effectiveShieldEnabled(globalEnabled: shieldEnabled, forHost: normalizedMain) else {
            return false
        }
        guard let normalizedSubframe = normalizeScriptletHost(rawHost) else {
            return false
        }

        if let tracker = existingTracker {
            if let prevMain = tracker.currentMainHost,
               let nextMain = normalizedMain,
               prevMain != nextMain {
                if !tracker.subframeScripts.isEmpty {
                    controller.removeAllUserScripts()
                    for base in tracker.baseScripts {
                        controller.addUserScript(base)
                    }
                    tracker.subframeScripts.removeAll(keepingCapacity: true)
                    tracker.injectedSourceHashes = tracker.baseSourceHashes
                    tracker.injectedHosts.removeAll(keepingCapacity: true)
                    tracker.injectedHosts.insert(nextMain)
                }
                tracker.currentMainHost = nextMain
            } else if tracker.currentMainHost == nil, let nextMain = normalizedMain {
                tracker.currentMainHost = nextMain
            }

            if tracker.injectedHosts.contains(normalizedSubframe) {
                return false
            }
        }

        let mainTier = normalizedMain.map { cosmeticTier(forHost: $0) } ?? .full
        let subTier = cosmeticTier(forHost: normalizedSubframe)
        let effectiveTier: CosmeticTier = (mainTier == .none) ? .none : subTier

        var candidateScripts: [(script: WKUserScript, sourceHash: UInt64)] = []
        if let sEntry = scriptletUserScript(forHost: normalizedSubframe) {
            candidateScripts.append(sEntry)
        }
        if let cEntry = cssInjectionUserScript(forHost: normalizedSubframe, tier: effectiveTier) {
            candidateScripts.append(cEntry)
        }
        if let pEntry = proceduralRuntimeUserScript(forHost: normalizedSubframe, tier: effectiveTier) {
            candidateScripts.append(pEntry)
        }

        guard !candidateScripts.isEmpty else {
            return false
        }

        let tracker: SubframeHostTracker
        if let existing = existingTracker {
            tracker = existing
        } else {
            tracker = SubframeHostTracker()
            tracker.currentMainHost = normalizedMain
            tracker.baseScripts = controller.userScripts
            injectedSubframeHostsByController.setObject(tracker, forKey: controller)
        }

        let freshScripts = candidateScripts.filter { !tracker.injectedSourceHashes.contains($0.sourceHash) }
        guard !freshScripts.isEmpty else {
            tracker.injectedHosts.insert(normalizedSubframe)
            return false
        }

        let totalAfter = tracker.subframeScripts.count + freshScripts.count
        if totalAfter > Self.maxSubframeScriptsPerController {
            let overflow = min(tracker.subframeScripts.count, totalAfter - Self.maxSubframeScriptsPerController)
            if overflow > 0 {
                tracker.subframeScripts.removeFirst(overflow)
            }
            controller.removeAllUserScripts()
            for base in tracker.baseScripts {
                controller.addUserScript(base)
            }
            tracker.injectedHosts.removeAll(keepingCapacity: true)
            if let currentMain = tracker.currentMainHost {
                tracker.injectedHosts.insert(currentMain)
            }
            tracker.injectedSourceHashes = tracker.baseSourceHashes
            for item in tracker.subframeScripts {
                controller.addUserScript(item.script)
                tracker.injectedHosts.insert(item.host)
                tracker.injectedSourceHashes.insert(item.sourceHash)
            }
        }

        for item in freshScripts {
            controller.addUserScript(item.script)
            tracker.injectedSourceHashes.insert(item.sourceHash)
            tracker.subframeScripts.append((normalizedSubframe, item.sourceHash, item.script))
        }
        tracker.injectedHosts.insert(normalizedSubframe)
        return true
    }

    nonisolated private static func appendDomainKeys(
        _ positiveDomains: [String],
        ruleIndex: Int,
        exact: inout [String: [Int]],
        wildcards: inout [String: [Int]]
    ) {
        for domain in positiveDomains {
            let lower = domain.lowercased()
            if lower.hasSuffix(".*") {
                let prefix = String(lower.dropLast(2))
                if !prefix.isEmpty { wildcards[prefix, default: []].append(ruleIndex) }
            } else {
                exact[lower, default: []].append(ruleIndex)
            }
        }
    }

    nonisolated private static func buildScriptletHostIndex(
        from rules: [WebKitRuleCompiler.CompiledScriptletRule]
    ) -> (
        nonClickExact: [String: [Int]],
        nonClickWildcards: [String: [Int]],
        clickExact: [String: [Int]],
        clickWildcards: [String: [Int]]
    ) {
        var nonClickExact: [String: [Int]] = [:]
        var nonClickWildcards: [String: [Int]] = [:]
        var clickExact: [String: [Int]] = [:]
        var clickWildcards: [String: [Int]] = [:]
        nonClickExact.reserveCapacity(min(rules.count, 2048))
        for (ruleIndex, rule) in rules.enumerated() {
            if rule.primitive == "trusted-click-element" {
                appendDomainKeys(rule.positiveDomains, ruleIndex: ruleIndex, exact: &clickExact, wildcards: &clickWildcards)
            } else {
                appendDomainKeys(rule.positiveDomains, ruleIndex: ruleIndex, exact: &nonClickExact, wildcards: &nonClickWildcards)
            }
        }
        return (nonClickExact, nonClickWildcards, clickExact, clickWildcards)
    }

    nonisolated private static func buildCSSHostIndex(
        from rules: [WebKitRuleCompiler.CompiledCSSInjectionRule]
    ) -> (exact: [String: [Int]], wildcards: [String: [Int]], generic: [Int], genericWithExclPos: [Int]) {
        var exactIdx: [String: [Int]] = [:]
        var wildcardIdx: [String: [Int]] = [:]
        var genericIdx: [Int] = []
        var genericWithExclPos: [Int] = []
        for (ruleIndex, rule) in rules.enumerated() {
            if rule.isGeneric {
                let pos = genericIdx.count
                genericIdx.append(ruleIndex)
                if !rule.excludedDomains.isEmpty {
                    genericWithExclPos.append(pos)
                }
                continue
            }
            appendDomainKeys(rule.positiveDomains, ruleIndex: ruleIndex, exact: &exactIdx, wildcards: &wildcardIdx)
        }
        return (exactIdx, wildcardIdx, genericIdx, genericWithExclPos)
    }

    nonisolated private static func buildProceduralHostIndex(
        from rules: [WebKitRuleCompiler.CompiledProceduralRule]
    ) -> (exact: [String: [Int]], wildcards: [String: [Int]], generic: [Int], genericWithExclPos: [Int]) {
        var exactIdx: [String: [Int]] = [:]
        var wildcardIdx: [String: [Int]] = [:]
        var genericIdx: [Int] = []
        var genericWithExclPos: [Int] = []
        for (ruleIndex, rule) in rules.enumerated() {
            if rule.isGeneric {
                guard !rule.baseSelector.isEmpty && rule.baseSelector != "*" else { continue }
                let pos = genericIdx.count
                genericIdx.append(ruleIndex)
                if !rule.excludedDomains.isEmpty {
                    genericWithExclPos.append(pos)
                }
                continue
            }
            appendDomainKeys(rule.positiveDomains, ruleIndex: ruleIndex, exact: &exactIdx, wildcards: &wildcardIdx)
        }
        return (exactIdx, wildcardIdx, genericIdx, genericWithExclPos)
    }

    private func darkDetectorConfig(forHost host: String?) -> (
        key: String,
        behavior: DarkReaderEngine.WebDarkModeBehavior,
        preset: DarkReaderEngine.WebDarkThemePreset
    )? {
        guard let normalized = DomainNormalizer.normalizeSiteRuleHost(host), !normalized.isEmpty else {
            return nil
        }
        let dark = DarkReaderEngine.shared
        guard !dark.isHostBypassed(host) else {
            return nil
        }
        let preset = dark.themePreset
        if preset.isDarkScheme && dark.isKnownNativeDarkHostIfCached(host) {
            return nil
        }
        let activeBehavior = dark.modeBehavior
        let resolvedBehavior: DarkReaderEngine.WebDarkModeBehavior = (activeBehavior == .off) ? .auto : activeBehavior
        return ("\(resolvedBehavior.rawValue)|\(preset.rawValue)", resolvedBehavior, preset)
    }

    private func darkDetectorUserScript(forHost host: String?) -> WKUserScript? {
        guard let config = darkDetectorConfig(forHost: host) else { return nil }
        if let cached = darkDetectorUserScriptCache[config.key] {
            return cached
        }
        guard let source = DarkReaderEngine.shared.makeDetectorUserScriptSource(
            forHost: host,
            enabled: true,
            behavior: config.behavior,
            preset: config.preset
        ) else {
            return nil
        }
        let script = WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        if darkDetectorUserScriptCache.count >= 8 {
            darkDetectorUserScriptCache.removeAll(keepingCapacity: true)
        }
        darkDetectorUserScriptCache[config.key] = script
        return script
    }

    private func computeScriptInstallState(
        effectiveShield: Bool,
        forHost host: String?,
        includeFingerprintShield: Bool,
        resolvedSeed: String?,
        maskScreen: Bool,
        effectiveUAProfile: BrowserUserAgentProfile,
        effectiveAutoDark: Bool,
        resolvedTier: CosmeticTier?
    ) -> ScriptInstallState {
        let darkKey = effectiveAutoDark ? (darkDetectorConfig(forHost: host)?.key ?? "0") : "0"
        let seedKey = includeFingerprintShield ? "\(resolvedSeed ?? ""):\(maskScreen ? "1" : "0")" : "off"
        let shieldKey: String
        if effectiveShield {
            let tier = resolvedTier ?? cosmeticTier(forHost: host)
            let defuser = hasEnabledAntiAdblockSubscription ? "1" : "0"
            let hostScriptsKey = scriptletCacheKey(forHost: host, tier: tier)
            shieldKey = "1:\(defuser):\(tier):\(hostScriptsKey)"
        } else {
            shieldKey = "0"
        }
        let signature = "\(effectiveUAProfile.rawValue)|\(darkKey)|\(seedKey)|\(shieldKey)"
        return ScriptInstallState(
            signature: signature,
            compiledListsGeneration: compiledListsGeneration,
            userRuleListGeneration: userRuleListGeneration,
            runtimeSnapshotGeneration: runtimeSnapshotGeneration
        )
    }

    public func installUserScripts(
        on controller: WKUserContentController,
        shieldEnabled: Bool,
        forHost host: String? = nil,
        includeFingerprintShield: Bool = true,
        fingerprintSeedOverride: String? = nil,
        maskFoldableScreenOverride: Bool? = nil,
        userAgentProfileOverride: BrowserUserAgentProfile? = nil,
        autoWebPageDarkModeOverride: Bool? = nil,
        cosmeticTierOverride: CosmeticTier? = nil
    ) {
        let entryIdx = attachedControllers.firstIndex(where: { $0.controller === controller })
        let entry = entryIdx.map { attachedControllers[$0] }

        let effectiveUAProfile = userAgentProfileOverride
            ?? entry?.userAgentProfileProvider()
            ?? entry?.lastUserAgentProfile
            ?? BrowserUserAgentProfile.persistedCurrent
        let effectiveAutoDark = autoWebPageDarkModeOverride
            ?? entry?.autoWebPageDarkModeProvider()
            ?? entry?.lastAutoWebPageDarkMode
            ?? CleanroomBrowserStore.persistedAutoWebPageDarkMode

        if let entryIdx {
            if let userAgentProfileOverride {
                attachedControllers[entryIdx].lastUserAgentProfile = userAgentProfileOverride
            }
            if let autoWebPageDarkModeOverride {
                attachedControllers[entryIdx].lastAutoWebPageDarkMode = autoWebPageDarkModeOverride
            }
            if let maskFoldableScreenOverride {
                attachedControllers[entryIdx].lastMaskFoldableScreenOverride = maskFoldableScreenOverride
            }
            if let fingerprintSeedOverride {
                attachedControllers[entryIdx].storedExplicitSeedOverride =
                    (attachedControllers[entryIdx].profileID != nil) ? nil : fingerprintSeedOverride
            }
        }

        controller.removeAllUserScripts()
        injectedSubframeHostsByController.removeObject(forKey: controller)

        // 0-Frame Pre-Execution: install stealth Seeded Farbling FIRST before any page JS or other scripts run.
        // Desktop macOS Navigator identity is folded directly into FingerprintShieldEngine's WeakMap-cloaked realm.
        let shieldEngine = FingerprintShieldEngine.shared
        let resolvedSeed: String? = includeFingerprintShield
            ? (fingerprintSeedOverride
                ?? entry?.fingerprintSeedProvider()
                ?? entry?.storedExplicitSeedOverride
                ?? (shieldEngine.isEnabled ? shieldEngine.standardSeed : nil))
            : nil
        let maskScreen = maskFoldableScreenOverride
            ?? entry?.lastMaskFoldableScreenOverride
            ?? shieldEngine.maskFoldableScreen

        var installedCloakedIdentity = false
        if includeFingerprintShield, let resolvedSeed {
            controller.addUserScript(
                FingerprintShieldEngine.makeUserScript(
                    seed: resolvedSeed,
                    maskFoldableScreen: maskScreen,
                    profile: effectiveUAProfile
                )
            )
            installedCloakedIdentity = true
        }
        if !installedCloakedIdentity && effectiveUAProfile == .macosSafari {
            controller.addUserScript(FingerprintShieldEngine.makeMacOSNavigatorIdentityUserScript())
        }

        // Gate Dark Reader detector strictly when Auto Dark is enabled (0 bytes when off), main-frame only.
        if effectiveAutoDark, let darkScript = darkDetectorUserScript(forHost: host) {
            controller.addUserScript(darkScript)
        }

        var installedHostSourceHashes: [UInt64] = []
        let trustCallerShield = entry?.profileID != nil
        let effectiveShield = trustCallerShield ? shieldEnabled : effectiveShieldEnabled(globalEnabled: shieldEnabled, forHost: host)
        let resolvedTier: CosmeticTier? = effectiveShield ? (cosmeticTierOverride ?? cosmeticTier(forHost: host)) : nil
        if effectiveShield, let resolvedTier {
            controller.addUserScript(Self.popupGestureProvenanceProbeScript)
            controller.addUserScript(Self.resourceTelemetryProbeScript)
            if hasEnabledAntiAdblockSubscription {
                controller.addUserScript(Self.genericAntiAdblockDefuserScript)
            }
            if let sEntry = scriptletUserScript(forHost: host) {
                installedHostSourceHashes.append(sEntry.sourceHash)
                controller.addUserScript(sEntry.script)
            }
            if let cEntry = cssInjectionUserScript(forHost: host, tier: resolvedTier) {
                installedHostSourceHashes.append(cEntry.sourceHash)
                controller.addUserScript(cEntry.script)
            }
            if let pEntry = proceduralRuntimeUserScript(forHost: host, tier: resolvedTier) {
                installedHostSourceHashes.append(pEntry.sourceHash)
                controller.addUserScript(pEntry.script)
            }
        }

        controller.addUserScript(Self.allFramesStreamInterceptorScript)
        controller.addUserScript(Self.topFrameMediaDOMScannerScript)
        controller.addUserScript(Self.passwordManagerProbeScript)
        #if targetEnvironment(macCatalyst)
        controller.addUserScript(Self.macContextMenuHoverProbeScript)
        #endif

        let installState = computeScriptInstallState(
            effectiveShield: effectiveShield,
            forHost: host,
            includeFingerprintShield: includeFingerprintShield,
            resolvedSeed: resolvedSeed,
            maskScreen: maskScreen,
            effectiveUAProfile: effectiveUAProfile,
            effectiveAutoDark: effectiveAutoDark,
            resolvedTier: resolvedTier
        )
        if let entryIdx {
            attachedControllers[entryIdx].lastInstalledScriptState = installState
        }

        let tracker = SubframeHostTracker()
        tracker.currentMainHost = normalizeScriptletHost(host)
        tracker.baseScripts = controller.userScripts
        tracker.installedScriptState = installState
        if let normalizedHost = tracker.currentMainHost, !installedHostSourceHashes.isEmpty {
            tracker.injectedHosts.insert(normalizedHost)
            for hash in installedHostSourceHashes {
                tracker.baseSourceHashes.insert(hash)
                tracker.injectedSourceHashes.insert(hash)
            }
        }
        injectedSubframeHostsByController.setObject(tracker, forKey: controller)
    }

    /// Registers a `WKUserContentController` synchronously so future filter updates propagate to it
    /// without forcing a redundant `removeAllUserScripts()` / `removeAllContentRuleLists()` cycle at tab boot.
    public func registerController(
        _ controller: WKUserContentController,
        profileID: String? = nil,
        currentHostProvider: @escaping @MainActor () -> String? = { nil },
        isEnabledProvider: @escaping @MainActor () -> Bool,
        fingerprintSeedProvider: @escaping @MainActor () -> String? = { nil },
        userAgentProfileProvider: @escaping @MainActor () -> BrowserUserAgentProfile? = { nil },
        autoWebPageDarkModeProvider: @escaping @MainActor () -> Bool? = { nil }
    ) {
        let initialSeed = fingerprintSeedProvider()
        let initialUA = userAgentProfileProvider()
        let initialAutoDark = autoWebPageDarkModeProvider()
        let installedState = injectedSubframeHostsByController.object(forKey: controller)?.installedScriptState
        attachedControllers.removeAll { $0.controller == nil || $0.controller === controller }
        attachedControllers.append(
            AttachedControllerEntry(
                controller: controller,
                profileID: profileID,
                isEnabledProvider: isEnabledProvider,
                currentHostProvider: currentHostProvider,
                fingerprintSeedProvider: fingerprintSeedProvider,
                userAgentProfileProvider: userAgentProfileProvider,
                autoWebPageDarkModeProvider: autoWebPageDarkModeProvider,
                storedExplicitSeedOverride: (profileID != nil || initialSeed == FingerprintShieldEngine.shared.standardSeed) ? nil : initialSeed,
                lastMaskFoldableScreenOverride: nil,
                lastUserAgentProfile: initialUA,
                lastAutoWebPageDarkMode: initialAutoDark,
                lastInstalledScriptState: installedState
            )
        )
    }

    public func noteControllerRuleListState(
        _ controller: WKUserContentController,
        enabled: Bool,
        generation: UInt64?,
        tier: CosmeticTier?
    ) {
        guard let idx = attachedControllers.firstIndex(where: { $0.controller === controller }) else {
            return
        }
        attachedControllers[idx].lastAppliedRuleListEnabled = enabled
        attachedControllers[idx].lastAppliedRuleListGeneration = generation
        attachedControllers[idx].lastAppliedUserRuleListGeneration = enabled ? userRuleListGeneration : nil
        attachedControllers[idx].lastAppliedUserRuleList = enabled ? compiledUserRuleList : nil
        attachedControllers[idx].lastAppliedCosmeticTier = enabled ? tier : nil
    }

    public func registerAndApply(
        to controller: WKUserContentController,
        profileID: String? = nil,
        currentHostProvider: @escaping @MainActor () -> String? = { nil },
        isEnabledProvider: @escaping @MainActor () -> Bool,
        fingerprintSeedProvider: @escaping @MainActor () -> String? = { nil },
        userAgentProfileProvider: @escaping @MainActor () -> BrowserUserAgentProfile? = { nil },
        autoWebPageDarkModeProvider: @escaping @MainActor () -> Bool? = { nil }
    ) async {
        registerController(
            controller,
            profileID: profileID,
            currentHostProvider: currentHostProvider,
            isEnabledProvider: isEnabledProvider,
            fingerprintSeedProvider: fingerprintSeedProvider,
            userAgentProfileProvider: userAgentProfileProvider,
            autoWebPageDarkModeProvider: autoWebPageDarkModeProvider
        )
        let initialSeed = fingerprintSeedProvider()
        let initialUA = userAgentProfileProvider()
        let initialAutoDark = autoWebPageDarkModeProvider()
        await apply(
            enabled: isEnabledProvider(),
            to: controller,
            forHost: currentHostProvider(),
            fingerprintSeedOverride: initialSeed,
            userAgentProfileOverride: initialUA,
            autoWebPageDarkModeOverride: initialAutoDark
        )
    }

    public func apply(
        enabled: Bool,
        to controller: WKUserContentController,
        forHost host: String? = nil,
        includeFingerprintShield: Bool = true,
        fingerprintSeedOverride: String? = nil,
        maskFoldableScreenOverride: Bool? = nil,
        userAgentProfileOverride: BrowserUserAgentProfile? = nil,
        autoWebPageDarkModeOverride: Bool? = nil
    ) async {
        let entryIndex = attachedControllers.firstIndex(where: { $0.controller === controller })
        let entry = entryIndex.map { attachedControllers[$0] }
        let resolvedSeed = fingerprintSeedOverride
            ?? entry?.fingerprintSeedProvider()
            ?? entry?.storedExplicitSeedOverride
        let resolvedUA = userAgentProfileOverride ?? entry?.userAgentProfileProvider() ?? entry?.lastUserAgentProfile
        let resolvedAutoDark = autoWebPageDarkModeOverride ?? entry?.autoWebPageDarkModeProvider() ?? entry?.lastAutoWebPageDarkMode
        let resolvedMask = maskFoldableScreenOverride ?? entry?.lastMaskFoldableScreenOverride
        let trustCallerShield = entry?.profileID != nil
        let effectiveEnabled = trustCallerShield ? enabled : effectiveShieldEnabled(globalEnabled: enabled, forHost: host)

        guard effectiveEnabled else {
            if entry?.lastAppliedRuleListEnabled != false {
                controller.removeAllContentRuleLists()
            }
            if let idx = attachedControllers.firstIndex(where: { $0.controller === controller }) {
                attachedControllers[idx].lastAppliedRuleListEnabled = false
                attachedControllers[idx].lastAppliedRuleListGeneration = compiledListsGeneration
                attachedControllers[idx].lastAppliedUserRuleListGeneration = nil
                attachedControllers[idx].lastAppliedUserRuleList = nil
                attachedControllers[idx].lastAppliedCosmeticTier = nil
            }
            installUserScripts(
                on: controller,
                shieldEnabled: false,
                forHost: host,
                includeFingerprintShield: includeFingerprintShield,
                fingerprintSeedOverride: resolvedSeed,
                maskFoldableScreenOverride: resolvedMask,
                userAgentProfileOverride: resolvedUA,
                autoWebPageDarkModeOverride: resolvedAutoDark
            )
            return
        }

        _ = await ensureCompiledLists()
        let stillEnabled = trustCallerShield ? enabled : effectiveShieldEnabled(globalEnabled: enabled, forHost: host)
        guard stillEnabled else {
            controller.removeAllContentRuleLists()
            if let idx = attachedControllers.firstIndex(where: { $0.controller === controller }) {
                attachedControllers[idx].lastAppliedRuleListEnabled = false
                attachedControllers[idx].lastAppliedRuleListGeneration = compiledListsGeneration
                attachedControllers[idx].lastAppliedUserRuleListGeneration = nil
                attachedControllers[idx].lastAppliedUserRuleList = nil
                attachedControllers[idx].lastAppliedCosmeticTier = nil
            }
            installUserScripts(
                on: controller,
                shieldEnabled: false,
                forHost: host,
                includeFingerprintShield: includeFingerprintShield,
                fingerprintSeedOverride: resolvedSeed,
                maskFoldableScreenOverride: resolvedMask,
                userAgentProfileOverride: resolvedUA,
                autoWebPageDarkModeOverride: resolvedAutoDark
            )
            return
        }
        installUserScripts(
            on: controller,
            shieldEnabled: true,
            forHost: host,
            includeFingerprintShield: includeFingerprintShield,
            fingerprintSeedOverride: resolvedSeed,
            maskFoldableScreenOverride: resolvedMask,
            userAgentProfileOverride: resolvedUA,
            autoWebPageDarkModeOverride: resolvedAutoDark
        )
        let tier = cosmeticTier(forHost: host)
        let lists = ruleLists(for: tier)
        let currentIndex = attachedControllers.firstIndex(where: { $0.controller === controller })
        let currentEntry = currentIndex.map { attachedControllers[$0] }
        let needsFullRuleListIPC = currentEntry == nil
            || currentEntry?.lastAppliedRuleListEnabled != true
            || currentEntry?.lastAppliedRuleListGeneration != compiledListsGeneration
            || currentEntry?.lastAppliedCosmeticTier != tier
        if needsFullRuleListIPC {
            controller.removeAllContentRuleLists()
            for list in lists {
                controller.add(list)
            }
            if let idx = currentIndex {
                attachedControllers[idx].lastAppliedRuleListEnabled = true
                attachedControllers[idx].lastAppliedRuleListGeneration = compiledListsGeneration
                attachedControllers[idx].lastAppliedUserRuleListGeneration = userRuleListGeneration
                attachedControllers[idx].lastAppliedUserRuleList = compiledUserRuleList
                attachedControllers[idx].lastAppliedCosmeticTier = tier
            }
        } else if let currentEntry,
                  (currentEntry.lastAppliedUserRuleListGeneration != userRuleListGeneration
                   || currentEntry.lastAppliedUserRuleList !== compiledUserRuleList) {
            if let oldUser = currentEntry.lastAppliedUserRuleList {
                controller.remove(oldUser)
            }
            if let newUser = compiledUserRuleList {
                controller.add(newUser)
            }
            if let idx = currentIndex {
                attachedControllers[idx].lastAppliedUserRuleListGeneration = userRuleListGeneration
                attachedControllers[idx].lastAppliedUserRuleList = compiledUserRuleList
            }
        }
    }

    public func reapplyToAttachedControllers(
        matchingHost normalizedTargetHost: String? = nil,
        matchingProfileID targetProfileID: String? = nil
    ) async {
        attachedControllers.removeAll { $0.controller == nil }
        let entries = attachedControllers
        for entry in entries {
            guard let controller = entry.controller else { continue }
            if let targetProfileID, entry.profileID != targetProfileID {
                continue
            }
            let host = entry.currentHostProvider()
            if let normalizedTargetHost, normalizeBypassHost(host) != normalizedTargetHost {
                continue
            }
            let seed = entry.fingerprintSeedProvider() ?? entry.storedExplicitSeedOverride
            let ua = entry.userAgentProfileProvider() ?? entry.lastUserAgentProfile
            let autoDark = entry.autoWebPageDarkModeProvider() ?? entry.lastAutoWebPageDarkMode
            await apply(
                enabled: entry.isEnabledProvider(),
                to: controller,
                forHost: host,
                fingerprintSeedOverride: seed,
                maskFoldableScreenOverride: entry.lastMaskFoldableScreenOverride,
                userAgentProfileOverride: ua,
                autoWebPageDarkModeOverride: autoDark
            )
        }
    }

    private func ensureWarmedUp() async {
        if let task = warmupTask {
            await task.value
            warmupTask = nil
        }
    }

    /// Kicks off non-blocking startup pre-warming of already-compiled `WKContentRuleListStore` bytecode
    /// and background staleness checks so the first page load starts DNS/TLS with zero blocker wait.
    public func prewarmInBackground() {
        guard !didStartPrewarm else { return }
        didStartPrewarm = true
        Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.fastRestoreCachedListsIfAvailable()
            _ = await self.ensureCompiledLists()
            if !self.compiledLists.isEmpty {
                await self.propagateUpdatedListsToControllers()
            }
        }
    }

    private func loadCompleteRuleLists(
        ids: [String],
        from store: WKContentRuleListStore
    ) async -> [WKContentRuleList]? {
        var restored: [WKContentRuleList] = []
        restored.reserveCapacity(ids.count)
        for id in ids {
            guard let list = try? await store.contentRuleList(forIdentifier: id) else {
                return nil
            }
            restored.append(list)
        }
        return restored
    }

    private func loadTypedRuleLists(
        netIDs: [String],
        gcosIDs: [String],
        scosIDs: [String],
        from store: WKContentRuleListStore
    ) async -> (net: [WKContentRuleList], gcos: [WKContentRuleList], scos: [WKContentRuleList])? {
        guard !(netIDs.isEmpty && gcosIDs.isEmpty && scosIDs.isEmpty) else { return nil }
        guard let net = await loadCompleteRuleLists(ids: netIDs, from: store),
              let gcos = await loadCompleteRuleLists(ids: gcosIDs, from: store),
              let scos = await loadCompleteRuleLists(ids: scosIDs, from: store) else {
            return nil
        }
        return (net, gcos, scos)
    }

    /// Fast-path bytecode restore (~5–15 ms) that ONLY loads already-compiled chunks from
    /// `WKContentRuleListStore.default()` without ever blocking a navigation on multi-second
    /// rule recompilation or 12-file disk staleness probes. If bytecode is missing or stale,
    /// full compilation runs asynchronously in the background and attaches via `propagateUpdatedListsToControllers()`.
    public func fastRestoreCachedListsIfAvailable() async -> [WKContentRuleList] {
        if !compiledLists.isEmpty {
            return compiledLists
        }
        if let existing = inFlightFastRestoreTask {
            return await existing.value
        }

        let task = Task<[WKContentRuleList], Never> { @MainActor [weak self] in
            guard let self else { return [] }
            defer { self.inFlightFastRestoreTask = nil }
            let savedCompilerVersion = UserDefaults.standard.string(forKey: Self.compiledCompilerVersionKey + self.stateDefaultsNamespace)
            if savedCompilerVersion == Self.compilerSchemaVersion,
               let typedIDs = self.persistedTypedChunkIdentifiers(),
               let store = WKContentRuleListStore.default(),
               let restored = await self.loadTypedRuleLists(netIDs: typedIDs.net, gcosIDs: typedIDs.gcos, scosIDs: typedIDs.scos, from: store) {
                var restoredUserList: WKContentRuleList?
                if let userChunkID = UserDefaults.standard.string(forKey: Self.compiledUserChunkIDKey + self.stateDefaultsNamespace) {
                    restoredUserList = try? await store.contentRuleList(forIdentifier: userChunkID)
                }
                if self.compiledLists.isEmpty {
                    self.compiledNetworkLists = restored.net
                    self.compiledGenericCosmeticLists = restored.gcos
                    self.compiledSpecificCosmeticLists = restored.scos
                    if self.compiledUserRuleList == nil, let restoredUserList {
                        self.compiledUserRuleList = restoredUserList
                        self.userRuleListGeneration &+= 1
                    }
                    self.compiledLists = restored.net + restored.gcos + restored.scos + (self.compiledUserRuleList.map { [$0] } ?? [])
                    self.compiledListsGeneration &+= 1
                    let savedTotal = UserDefaults.standard.integer(forKey: Self.compiledRuleTotalKey + self.stateDefaultsNamespace)
                    self.activeRuleCount = max(savedTotal, self.compiledScriptletRules.count)
                }
                // Verify signature freshness & trigger background sync without stalling navigation.
                Task(priority: .utility) { @MainActor [weak self] in
                    guard let self else { return }
                    await self.ensureWarmedUp()
                    let currentSig = self.computeStateSignature()
                    let savedSig = UserDefaults.standard.string(forKey: Self.compiledSignatureKey + self.stateDefaultsNamespace)
                    if savedSig != currentSig {
                        await self.recompileFromCachedFiles()
                        await self.propagateUpdatedListsToControllers()
                    }
                    self.scheduleAutoRefreshIfStale()
                }
                return self.compiledLists
            }

            // Bytecode store missed (fresh install / post-update re-container): compile in background
            // instead of stalling the user's first navigation before DNS.
            Task(priority: .utility) { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.ensureCompiledLists()
                if !self.compiledLists.isEmpty {
                    await self.propagateUpdatedListsToControllers()
                }
            }
            return []
        }
        inFlightFastRestoreTask = task
        return await task.value
    }

    public func ensureCompiledLists() async -> [WKContentRuleList] {
        await ensureWarmedUp()
        if !compiledLists.isEmpty {
            if compiledScriptletRules.isEmpty && compiledURLHygieneRuleCount == 0 {
                await reloadPersistedScriptletsFromDisk()
            }
            scheduleAutoRefreshIfStale()
            return compiledLists
        }
        if let existingTask = inFlightEnsureTask {
            return await existingTask.value
        }

        let task = Task<[WKContentRuleList], Never> { @MainActor in
            defer { self.inFlightEnsureTask = nil }
            let currentSig = self.computeStateSignature()
            let savedSig = UserDefaults.standard.string(forKey: Self.compiledSignatureKey + self.stateDefaultsNamespace)

            let scriptletsURL = self.compiledScriptletsURL
            let cssURL = self.compiledCSSInjectionsURL
            let procURL = self.compiledProceduralURL
            let hostFlagsURL = self.compiledHostFlagsURL
            let popupRulesURL = self.compiledPopupRulesURL
            let urlHygieneURL = self.compiledURLHygieneURL
            let enabledCacheURLs = self.subscriptions
                .filter(\.isEnabled)
                .map { ($0.lastSyncedAt != nil, self.cacheFileURL(for: $0.id)) }

            let diskProbe = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                let hasArtifacts = fm.fileExists(atPath: scriptletsURL.path)
                    && fm.fileExists(atPath: cssURL.path)
                    && fm.fileExists(atPath: procURL.path)
                    && fm.fileExists(atPath: hostFlagsURL.path)
                    && fm.fileExists(atPath: popupRulesURL.path)
                    && fm.fileExists(atPath: urlHygieneURL.path)
                var hasUnsynced = false
                var hasAnyCache = false
                for (hasSyncDate, url) in enabledCacheURLs {
                    let exists = fm.fileExists(atPath: url.path)
                    if exists { hasAnyCache = true }
                    if !hasSyncDate || !exists { hasUnsynced = true }
                }
                return (hasArtifacts, hasUnsynced, hasAnyCache)
            }.value

            let hasPersistedArtifacts = diskProbe.0
            let hasUnsyncedEnabledSeeds = diskProbe.1
            let hasAnyCacheOnDisk = diskProbe.2

            let savedCompilerVersion = UserDefaults.standard.string(forKey: Self.compiledCompilerVersionKey + self.stateDefaultsNamespace)
            if savedCompilerVersion == Self.compilerSchemaVersion,
               (savedSig == currentSig || hasUnsyncedEnabledSeeds),
               hasPersistedArtifacts,
               let typedIDs = self.persistedTypedChunkIdentifiers(),
               let store = WKContentRuleListStore.default(),
               let restored = await self.loadTypedRuleLists(netIDs: typedIDs.net, gcosIDs: typedIDs.gcos, scosIDs: typedIDs.scos, from: store) {
                if self.compiledUserRuleList == nil,
                   let userChunkID = UserDefaults.standard.string(forKey: Self.compiledUserChunkIDKey + self.stateDefaultsNamespace),
                   let restoredUserList = try? await store.contentRuleList(forIdentifier: userChunkID) {
                    self.compiledUserRuleList = restoredUserList
                    self.userRuleListGeneration &+= 1
                }
                self.compiledNetworkLists = restored.net
                self.compiledGenericCosmeticLists = restored.gcos
                self.compiledSpecificCosmeticLists = restored.scos
                let combined = restored.net + restored.gcos + restored.scos + (self.compiledUserRuleList.map { [$0] } ?? [])
                self.compiledLists = combined
                self.compiledListsGeneration &+= 1
                if self.communityScriptlets.isEmpty && self.communityCSSInjections.isEmpty && self.communityProceduralRules.isEmpty && self.communityURLSkipRules.isEmpty && self.communityRemoveParamRules.isEmpty {
                    await self.reloadPersistedScriptletsFromDisk()
                }
                let savedTotal = UserDefaults.standard.integer(forKey: Self.compiledRuleTotalKey + self.stateDefaultsNamespace)
                self.activeRuleCount = max(savedTotal, self.compiledScriptletRules.count)
                self.scheduleAutoRefreshIfStale()
                return combined
            }

            if hasAnyCacheOnDisk {
                await self.recompileFromCachedFiles()
            }

            self.scheduleAutoRefreshIfStale()
            return self.compiledLists
        }
        inFlightEnsureTask = task
        return await task.value
    }

    private func scheduleAutoRefreshIfStale() {
        guard !didBootstrap else { return }
        didBootstrap = true
        // Keep unit tests strictly air-gapped and deterministic: never trigger background
        // internet filter downloads or mid-suite WKContentRuleList mutations under XCTest.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        let now = Date()
        let checks: [(Bool, TimeInterval, URL)] = subscriptions.filter(\.isEnabled).map { sub in
            let elapsed = sub.lastSyncedAt.map { now.timeIntervalSince($0) } ?? .infinity
            return (sub.lastSyncedAt != nil, elapsed, cacheFileURL(for: sub.id))
        }
        let refreshThreshold = Self.refreshIntervalSeconds

        Task(priority: .utility) { [weak self] in
            let needsSync = await Task.detached(priority: .utility) {
                let fm = FileManager.default
                for (hasDate, elapsed, url) in checks {
                    if !hasDate {
                        return true
                    }
                    if elapsed >= refreshThreshold || !fm.fileExists(atPath: url.path) {
                        return true
                    }
                }
                return false
            }.value

            if needsSync {
                await self?.refreshAllSubscriptions(force: false)
            }
        }
    }

    // MARK: - Subscription Management & Live Sync

    public func refreshAllSubscriptions(force: Bool = true) async {
        await ensureWarmedUp()
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        let snapshot = subscriptions
        var didAnyPayloadChange = false

        await withTaskGroup(of: (String, Bool, String?, String?, String?).self) { group in
            for sub in snapshot where sub.isEnabled {
                let cacheURL = cacheFileURL(for: sub.id)
                let format = sub.format
                group.addTask {
                    let cachedExists = FileManager.default.fileExists(atPath: cacheURL.path)
                    var req = URLRequest(url: sub.sourceURL)
                    req.setValue("Dysprosium/1.0 (iOS WebKit ContentRuleList)", forHTTPHeaderField: "User-Agent")
                    if !force && cachedExists {
                        if let etag = sub.etag {
                            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
                        }
                        if let lm = sub.lastModified {
                            req.setValue(lm, forHTTPHeaderField: "If-Modified-Since")
                        }
                    }

                    let lease = SystemProxyBridge.acquireSessionLease(
                        for: .contentBlockerSubscription,
                        targetURL: sub.sourceURL
                    )
                    defer { lease.release() }

                    do {
                        let (data, resp) = try await lease.session.data(for: req)
                        guard let http = resp as? HTTPURLResponse else {
                            return (sub.id, false, nil, nil, L("Non-HTTP response"))
                        }
                        if http.statusCode == 304 {
                            return (sub.id, false, sub.etag, sub.lastModified, nil)
                        }
                        guard (200...299).contains(http.statusCode), !data.isEmpty else {
                            return (sub.id, false, nil, nil, L("HTTP \(http.statusCode)"))
                        }
                        let newETag = http.value(forHTTPHeaderField: "ETag")
                        let newLM = http.value(forHTTPHeaderField: "Last-Modified")
                        let didWrite = await Task.detached(priority: .utility) {
                            if let existing = try? Data(contentsOf: cacheURL, options: .mappedIfSafe),
                               !Self.subscriptionPayloadDiffers(existingData: existing, newData: data, format: format) {
                                return false
                            }
                            return (try? data.write(to: cacheURL, options: .atomic)) != nil
                        }.value
                        return (sub.id, didWrite, newETag, newLM, nil)
                    } catch {
                        return (sub.id, false, nil, nil, error.localizedDescription)
                    }
                }
            }

            for await (subID, didWrite, newETag, newLM, errText) in group {
                guard let idx = subscriptions.firstIndex(where: { $0.id == subID }) else { continue }
                if let errText {
                    subscriptions[idx].lastError = errText
                } else {
                    subscriptions[idx].lastError = nil
                    subscriptions[idx].lastSyncedAt = Date()
                    if let newETag { subscriptions[idx].etag = newETag }
                    if let newLM { subscriptions[idx].lastModified = newLM }
                    if didWrite {
                        didAnyPayloadChange = true
                    }
                }
            }
        }

        didMutateSubscriptionsBeforeWarmup = true
        lastGlobalSyncDate = subscriptions.compactMap(\.lastSyncedAt).max()
        await persistSubscriptionsAsync()

        let scriptletsPath = compiledScriptletsURL.path
        let cssPath = compiledCSSInjectionsURL.path
        let procPath = compiledProceduralURL.path
        let flagsPath = compiledHostFlagsURL.path
        let popupsPath = compiledPopupRulesURL.path
        let urlHygienePath = compiledURLHygieneURL.path
        let hasArtifactFiles = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            return fm.fileExists(atPath: scriptletsPath)
                && fm.fileExists(atPath: cssPath)
                && fm.fileExists(atPath: procPath)
                && fm.fileExists(atPath: flagsPath)
                && fm.fileExists(atPath: popupsPath)
                && fm.fileExists(atPath: urlHygienePath)
        }.value

        if didAnyPayloadChange
            || compiledLists.isEmpty
            || !hasArtifactFiles {
            await recompileFromCachedFiles()
            await propagateUpdatedListsToControllers()
        }
    }

    public func toggleSubscription(id: String) async {
        await ensureWarmedUp()
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        didMutateSubscriptionsBeforeWarmup = true
        subscriptions[idx].isEnabled.toggle()
        let nowEnabled = subscriptions[idx].isEnabled
        let cachePath = cacheFileURL(for: id).path
        let missingCache = await Task.detached(priority: .utility) {
            !FileManager.default.fileExists(atPath: cachePath)
        }.value
        await persistSubscriptionsAsync()

        if nowEnabled && missingCache {
            await refreshAllSubscriptions(force: false)
        } else {
            await recompileFromCachedFiles()
            await propagateUpdatedListsToControllers()
        }
    }

    public func addCustomSubscription(title: String, urlString: String, category: FilterSubscription.Category = .custom) async -> Bool {
        await ensureWarmedUp()
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http") else {
            return false
        }
        if subscriptions.contains(where: { $0.sourceURL == url }) {
            return false
        }

        didMutateSubscriptionsBeforeWarmup = true
        let format: FilterSubscription.Format = url.pathExtension.lowercased() == "json" ? .dnrJSON : .abpFilterList
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTitle = cleanTitle.isEmpty ? (url.host() ?? L("Custom Filter")) : cleanTitle
        let newSub = FilterSubscription(
            id: "custom-\(UUID().uuidString.prefix(8).lowercased())",
            title: effectiveTitle,
            subtitle: url.absoluteString,
            sourceURL: url,
            category: category,
            format: format,
            maxRuleBudget: 15_000,
            isEnabled: true,
            isBuiltInSeed: false,
            isTrusted: false
        )
        subscriptions.append(newSub)
        await persistSubscriptionsAsync()
        await refreshAllSubscriptions(force: false)
        return true
    }

    public func removeSubscription(id: String) async {
        await ensureWarmedUp()
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        didMutateSubscriptionsBeforeWarmup = true
        subscriptions.remove(at: idx)
        let cacheURL = cacheFileURL(for: id)
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: cacheURL)
        }.value
        await persistSubscriptionsAsync()
        await recompileFromCachedFiles()
        await propagateUpdatedListsToControllers()
    }

    // MARK: - Background Parsing + WebKit Bytecode Compilation

    private struct SubscriptionParseInput: Sendable {
        let id: String
        let isEnabled: Bool
        let isTrusted: Bool
        let fileURL: URL
        let format: FilterSubscription.Format
        let budget: Int
    }

    nonisolated private static func stableFNV1aHash(_ string: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    nonisolated private static func extractAnchoredHost(from urlFilter: String) -> String? {
        let domainAnchorPrefix = "^https?://+([^:/]+\\.)?"
        let rest: Substring
        if urlFilter.hasPrefix(domainAnchorPrefix) {
            rest = urlFilter.dropFirst(domainAnchorPrefix.count)
        } else if urlFilter.hasPrefix("^https?://") {
            rest = urlFilter.dropFirst("^https?://".count)
        } else if urlFilter.hasPrefix("^http://") {
            rest = urlFilter.dropFirst("^http://".count)
        } else if urlFilter.hasPrefix("^https://") {
            rest = urlFilter.dropFirst("^https://".count)
        } else {
            return nil
        }

        var host = ""
        var idx = rest.startIndex
        var hitBoundary = false
        while idx < rest.endIndex {
            let ch = rest[idx]
            if ch == "\\" {
                let nextIdx = rest.index(after: idx)
                guard nextIdx < rest.endIndex else { return nil }
                let nextCh = rest[nextIdx]
                if nextCh == "." {
                    host.append(".")
                    idx = rest.index(after: nextIdx)
                    continue
                }
                if nextCh == "?" || nextCh == "#" {
                    hitBoundary = true
                    break
                }
                return nil
            }
            if ch == "/" || ch == ":" || ch == "?" || ch == "#" {
                hitBoundary = true
                break
            }
            if ch == "[" {
                if rest[idx...].hasPrefix("[/:?#]") || rest[idx...].hasPrefix("[/:?#&]") {
                    hitBoundary = true
                    break
                }
                return nil
            }
            if ch == "(" {
                if rest[idx...].hasPrefix("([/:?#&]") {
                    hitBoundary = true
                    break
                }
                return nil
            }
            if ch == "$" {
                if rest.index(after: idx) == rest.endIndex {
                    hitBoundary = true
                    break
                }
                return nil
            }
            host.append(ch)
            idx = rest.index(after: idx)
        }
        guard hitBoundary, host.contains("."), !host.contains("*"), !host.hasSuffix(".") else { return nil }
        return host
    }

    nonisolated private static func indexPopupBucket(
        _ matchers: [CompiledPopupMatcher]
    ) -> PopupMatcherBucket {
        var bucket = PopupMatcherBucket()
        for (idx, matcher) in matchers.enumerated() {
            if let anchoredTarget = matcher.anchoredTargetHost {
                let lower = anchoredTarget.lowercased()
                if lower.hasSuffix(".*") {
                    let prefix = String(lower.dropLast(2))
                    if !prefix.isEmpty {
                        bucket.byTargetWildcard[prefix, default: []].append(idx)
                    } else {
                        bucket.globalFallbacks.append(idx)
                    }
                } else {
                    bucket.byTargetHost[lower, default: []].append(idx)
                }
                continue
            }
            if !matcher.rule.positiveDomains.isEmpty {
                var indexedAny = false
                for dom in matcher.rule.positiveDomains {
                    let lower = dom.lowercased()
                    if lower.hasSuffix(".*") {
                        let prefix = String(lower.dropLast(2))
                        if !prefix.isEmpty {
                            bucket.bySourceWildcard[prefix, default: []].append(idx)
                            indexedAny = true
                        }
                    } else if !lower.isEmpty {
                        bucket.bySourceHost[lower, default: []].append(idx)
                        indexedAny = true
                    }
                }
                if !indexedAny {
                    bucket.globalFallbacks.append(idx)
                }
                continue
            }
            bucket.globalFallbacks.append(idx)
        }
        return bucket
    }

    nonisolated private static func buildPopupIndex(
        from rules: [WebKitRuleCompiler.CompiledPopupRule]
    ) -> PopupIndexSnapshot {
        var allows: [CompiledPopupMatcher] = []
        var blocks: [CompiledPopupMatcher] = []

        for rule in rules {
            let pat = rule.urlPattern
            var matchAll = false
            var anchoredHost: String?
            var regex: NSRegularExpression?

            if pat.isEmpty || pat == "*" || pat == "||*" || pat == "||" || pat == "|" {
                matchAll = true
            } else if !rule.isRegex, pat.hasPrefix("||") {
                var hostCandidate = String(pat.dropFirst(2))
                while hostCandidate.hasSuffix("^") || hostCandidate.hasSuffix("|") {
                    hostCandidate.removeLast()
                }
                if !hostCandidate.contains("/"),
                   !hostCandidate.contains("?"),
                   !hostCandidate.contains("#"),
                   !hostCandidate.contains("^"),
                   let clean = WebKitRuleCompiler.sanitizeConcreteOrWildcardDomain(hostCandidate) {
                    anchoredHost = clean
                }
            }

            if !matchAll && anchoredHost == nil {
                let options: NSRegularExpression.Options = rule.matchCase ? [] : [.caseInsensitive]
                if rule.isRegex {
                    let body = String(pat.dropFirst().dropLast())
                    regex = try? NSRegularExpression(pattern: body, options: options)
                } else if let dfaPat = WebKitRuleCompiler.convertDNRURLFilterToWebKitDFA(pat, isAllow: true) {
                    regex = try? NSRegularExpression(pattern: dfaPat, options: options)
                } else {
                    regex = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: pat), options: options)
                }
                if regex == nil {
                    continue
                }
            }

            let matcher = CompiledPopupMatcher(
                rule: rule,
                matchAllURLs: matchAll,
                anchoredTargetHost: anchoredHost,
                regex: regex
            )
            if rule.isAllow {
                allows.append(matcher)
            } else {
                blocks.append(matcher)
            }
        }

        return PopupIndexSnapshot(
            allowMatchers: allows,
            blockMatchers: blocks,
            allowBucket: indexPopupBucket(allows),
            blockBucket: indexPopupBucket(blocks)
        )
    }

    nonisolated private static func compileABPURLMatcherRegex(
        pattern: String,
        isRegexPattern: Bool,
        matchCase: Bool,
        anchoredTargetHost: String?
    ) -> (matchAllURLs: Bool, matchHostOnly: Bool, regex: NSRegularExpression?)? {
        if pattern.isEmpty || pattern == "*" || pattern == "||*" || pattern == "||" || pattern == "|" {
            return (true, false, nil)
        }
        if !isRegexPattern, let host = anchoredTargetHost, pattern.hasPrefix("||") {
            var stripped = String(pattern.dropFirst(2)).lowercased()
            if stripped.hasSuffix("^") { stripped.removeLast() }
            if stripped == host {
                return (false, true, nil)
            }
        }
        let options: NSRegularExpression.Options = matchCase ? [] : [.caseInsensitive]
        if isRegexPattern {
            let body = String(pattern.dropFirst().dropLast())
            guard let re = try? NSRegularExpression(pattern: body, options: options) else { return nil }
            return (false, false, re)
        }
        if let fPat = WebKitRuleCompiler.convertABPPatternToFoundationRegex(pattern),
           let re = try? NSRegularExpression(pattern: fPat, options: options) {
            return (false, false, re)
        }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
        guard let re = try? NSRegularExpression(pattern: escaped, options: options) else { return nil }
        return (false, false, re)
    }

    nonisolated private static func indexHygieneMatcher(
        index idx: Int,
        anchoredTargetHost: String?,
        anchoredTargetWildcard: String?,
        toTLDs: [String],
        into bucket: inout URLHygieneBucket
    ) {
        if let host = anchoredTargetHost {
            bucket.byTargetHost[host.lowercased(), default: []].append(idx)
            return
        }
        if let wild = anchoredTargetWildcard {
            let lower = wild.lowercased()
            let prefix = lower.hasSuffix(".*") ? String(lower.dropLast(2)) : lower
            if !prefix.isEmpty {
                bucket.byTargetWildcard[prefix, default: []].append(idx)
                return
            }
        }
        if !toTLDs.isEmpty && toTLDs.allSatisfy({ $0.contains(".") }) {
            var indexed = false
            for entry in toTLDs {
                let lower = entry.lowercased()
                if lower.hasSuffix(".*") {
                    let prefix = String(lower.dropLast(2))
                    if !prefix.isEmpty {
                        bucket.byTargetWildcard[prefix, default: []].append(idx)
                        indexed = true
                    }
                } else if !lower.isEmpty {
                    bucket.byTargetHost[lower, default: []].append(idx)
                    indexed = true
                }
            }
            if indexed { return }
        }
        bucket.globalFallbacks.append(idx)
    }

    nonisolated private static func buildURLHygieneIndex(
        urlSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule],
        removeParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule]
    ) -> URLHygieneIndexSnapshot {
        var skipAllows: [CompiledURLSkipMatcher] = []
        var skipBlocks: [CompiledURLSkipMatcher] = []
        var skipAllowBucket = URLHygieneBucket()
        var skipBlockBucket = URLHygieneBucket()

        for rule in urlSkipRules {
            guard let compiledURL = compileABPURLMatcherRegex(
                pattern: rule.urlPattern,
                isRegexPattern: rule.isRegexPattern,
                matchCase: rule.matchCase,
                anchoredTargetHost: rule.anchoredTargetHost
            ) else { continue }

            var skipCaptureRegex: NSRegularExpression?
            if case .regexCapture(let pat) = rule.skipSpec {
                guard let re = try? NSRegularExpression(pattern: pat, options: []) else { continue }
                skipCaptureRegex = re
            }
            var postExtractRegex: NSRegularExpression?
            if let postExt = rule.postExtractRegex {
                guard let re = try? NSRegularExpression(pattern: postExt, options: []) else { continue }
                postExtractRegex = re
            }
            var postDecodeRegex: NSRegularExpression?
            if let postDec = rule.postDecodeRegex {
                guard let re = try? NSRegularExpression(pattern: postDec, options: []) else { continue }
                postDecodeRegex = re
            }

            let matcher = CompiledURLSkipMatcher(
                rule: rule,
                matchAllURLs: compiledURL.matchAllURLs,
                matchHostOnly: compiledURL.matchHostOnly,
                urlRegex: compiledURL.regex,
                skipCaptureRegex: skipCaptureRegex,
                postExtractRegex: postExtractRegex,
                postDecodeRegex: postDecodeRegex
            )
            if rule.isException {
                let idx = skipAllows.count
                skipAllows.append(matcher)
                indexHygieneMatcher(
                    index: idx,
                    anchoredTargetHost: rule.anchoredTargetHost,
                    anchoredTargetWildcard: rule.anchoredTargetWildcard,
                    toTLDs: rule.toTLDs,
                    into: &skipAllowBucket
                )
            } else {
                let idx = skipBlocks.count
                skipBlocks.append(matcher)
                indexHygieneMatcher(
                    index: idx,
                    anchoredTargetHost: rule.anchoredTargetHost,
                    anchoredTargetWildcard: rule.anchoredTargetWildcard,
                    toTLDs: rule.toTLDs,
                    into: &skipBlockBucket
                )
            }
        }

        var removeAllows: [CompiledRemoveParamMatcher] = []
        var removeBlocks: [CompiledRemoveParamMatcher] = []
        var removeAllowBucket = URLHygieneBucket()
        var removeBlockBucket = URLHygieneBucket()
        var globalExactNames = Set<String>()

        for rule in removeParamRules {
            guard let compiledURL = compileABPURLMatcherRegex(
                pattern: rule.urlPattern,
                isRegexPattern: rule.isRegexPattern,
                matchCase: rule.matchCase,
                anchoredTargetHost: rule.anchoredTargetHost
            ) else { continue }

            let evaluator: CompiledRemoveParamMatcher.ParamEvaluator
            switch rule.paramMatcher {
            case .all:
                evaluator = .all
            case .exact(let name, let caseSensitive):
                if !rule.isException,
                   compiledURL.matchAllURLs,
                   caseSensitive,
                   rule.positiveDomains.isEmpty,
                   rule.excludedDomains.isEmpty,
                   rule.toTLDs.isEmpty,
                   rule.excludedToDomains.isEmpty,
                   rule.thirdParty == nil {
                    globalExactNames.insert(name)
                    continue
                }
                evaluator = .exact(name, caseSensitive: caseSensitive)
            case .regex(let pat, let caseInsensitive):
                let opts: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
                guard let re = try? NSRegularExpression(pattern: pat, options: opts) else { continue }
                evaluator = .regex(re)
            case .negatedExact(let name, let caseSensitive):
                evaluator = .negatedExact(name, caseSensitive: caseSensitive)
            case .negatedRegex(let pat, let caseInsensitive):
                let opts: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
                guard let re = try? NSRegularExpression(pattern: pat, options: opts) else { continue }
                evaluator = .negatedRegex(re)
            }

            let matcher = CompiledRemoveParamMatcher(
                rule: rule,
                matchAllURLs: compiledURL.matchAllURLs,
                matchHostOnly: compiledURL.matchHostOnly,
                urlRegex: compiledURL.regex,
                paramEvaluator: evaluator
            )
            if rule.isException {
                let idx = removeAllows.count
                removeAllows.append(matcher)
                indexHygieneMatcher(
                    index: idx,
                    anchoredTargetHost: rule.anchoredTargetHost,
                    anchoredTargetWildcard: rule.anchoredTargetWildcard,
                    toTLDs: rule.toTLDs,
                    into: &removeAllowBucket
                )
            } else {
                let idx = removeBlocks.count
                removeBlocks.append(matcher)
                indexHygieneMatcher(
                    index: idx,
                    anchoredTargetHost: rule.anchoredTargetHost,
                    anchoredTargetWildcard: rule.anchoredTargetWildcard,
                    toTLDs: rule.toTLDs,
                    into: &removeBlockBucket
                )
            }
        }

        let isEmpty = skipBlocks.isEmpty && removeBlocks.isEmpty && globalExactNames.isEmpty
        return URLHygieneIndexSnapshot(
            skipAllowMatchers: skipAllows,
            skipBlockMatchers: skipBlocks,
            skipAllowBucket: skipAllowBucket,
            skipBlockBucket: skipBlockBucket,
            removeAllowMatchers: removeAllows,
            removeBlockMatchers: removeBlocks,
            removeAllowBucket: removeAllowBucket,
            removeBlockBucket: removeBlockBucket,
            globalExactRemoveParamNames: globalExactNames,
            isEmpty: isEmpty
        )
    }

    private func recompileFromCachedFiles() async {
        if let existingTask = inFlightRecompileTask {
            needsAnotherRecompileAfterInFlight = true
            await existingTask.value
            return
        }

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.inFlightRecompileTask = nil
                self.needsAnotherRecompileAfterInFlight = false
            }
            repeat {
                self.needsAnotherRecompileAfterInFlight = false
                await self.performSingleRecompileFromCachedFiles()
            } while self.needsAnotherRecompileAfterInFlight
        }
        inFlightRecompileTask = task
        await task.value
    }

    private func compilePayloads(
        _ payloads: inout [EncodedChunkPayload],
        identifierPrefix: String,
        store: WKContentRuleListStore,
        digests: inout [String: String]
    ) async -> (lists: [WKContentRuleList], ids: [String]) {
        var lists: [WKContentRuleList] = []
        var ids: [String] = []
        lists.reserveCapacity(payloads.count)
        ids.reserveCapacity(payloads.count)
        for idx in payloads.indices {
            let chunk = payloads[idx]
            payloads[idx] = .plain("")
            guard let jsonPayload = chunk.materializeString() else { continue }
            let identifier = "\(identifierPrefix)\(stateDefaultsNamespace)\(idx)"
            if let compiled = await compileEncodedChunkResiliently(
                jsonPayload: jsonPayload,
                identifier: identifier,
                store: store,
                digests: &digests
            ) {
                lists.append(compiled)
                ids.append(identifier)
            }
        }
        payloads.removeAll(keepingCapacity: false)
        return (lists, ids)
    }

    private func performSingleRecompileFromCachedFiles() async {
        let inputs: [SubscriptionParseInput] = subscriptions.map { sub in
            SubscriptionParseInput(
                id: sub.id,
                isEnabled: sub.isEnabled,
                isTrusted: sub.isTrusted,
                fileURL: cacheFileURL(for: sub.id),
                format: sub.format,
                budget: sub.maxRuleBudget
            )
        }
        let userOverlay = currentUserOverlaySnapshot()
        let activeOverrideUserRulesText = userHasDFAOverrides ? userRulesText : ""
        let maxAnchoredPerChunk = Self.maxAnchoredRulesPerChunk
        let maxWildcardPerChunk = Self.maxWildcardRulesPerChunk
        let maxGlobalCosmetics = Self.maxGlobalCosmeticSelectors
        let maxScriptlets = Self.maxGlobalScriptletRules
        let scriptletsOutputURL = self.compiledScriptletsURL
        let cssOutputURL = self.compiledCSSInjectionsURL
        let procOutputURL = self.compiledProceduralURL
        let hostFlagsOutputURL = self.compiledHostFlagsURL
        let popupRulesOutputURL = self.compiledPopupRulesURL
        let urlHygieneOutputURL = self.compiledURLHygieneURL

        struct BackgroundCompileOutput: Sendable {
            let countsByID: [String: Int]
            var netPayloads: [EncodedChunkPayload]
            var gcosPayloads: [EncodedChunkPayload]
            var scosPayloads: [EncodedChunkPayload]
            let totalDFARules: Int
            let scriptletRules: [WebKitRuleCompiler.CompiledScriptletRule]
            let cssInjectionRules: [WebKitRuleCompiler.CompiledCSSInjectionRule]
            let proceduralRules: [WebKitRuleCompiler.CompiledProceduralRule]
            let hostFlags: WebKitRuleCompiler.PersistedHostFlags
            let popupRules: [WebKitRuleCompiler.CompiledPopupRule]
            let urlSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule]
            let removeParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule]
            let runtimeSnapshot: CompiledRuntimeSnapshot
        }

        // Parse & serialize rules + scriptlets + host flags + popup rules + runtime indexes off `@MainActor`.
        var parsed: BackgroundCompileOutput = await Task.detached(priority: .userInitiated) {
            struct RuleDedupHash: Hashable {
                let a: UInt64
                let b: UInt64
            }

            @inline(__always)
            func feedHashString(_ a: inout UInt64, _ b: inout UInt64, _ string: String) {
                for byte in string.utf8 {
                    a ^= UInt64(byte)
                    a &*= 1_099_511_628_211
                    b = (b &* 6_364_136_223_846_793_005) &+ UInt64(byte) &+ 1_442_695_040_888_963_407
                }
                a ^= 0xFF
                a &*= 1_099_511_628_211
                b ^= 0x5A
                b &*= 6_364_136_223_846_793_005
            }

            @inline(__always)
            func feedHashArray(_ a: inout UInt64, _ b: inout UInt64, _ items: [String]?, sorted: Bool) {
                guard let items, !items.isEmpty else {
                    a ^= 0xFE
                    a &*= 1_099_511_628_211
                    b ^= 0x7E
                    b &*= 6_364_136_223_846_793_005
                    return
                }
                let seq = (sorted && items.count > 1) ? items.sorted() : items
                for s in seq {
                    feedHashString(&a, &b, s)
                }
                a ^= 0xFE
                a &*= 1_099_511_628_211
                b ^= 0x7E
                b &*= 6_364_136_223_846_793_005
            }

            func networkRuleDedupHash(_ rule: [String: Any]) -> RuleDedupHash? {
                guard let trigger = rule["trigger"] as? [String: Any],
                      let urlFilter = trigger["url-filter"] as? String else { return nil }
                var a: UInt64 = 14_695_981_039_346_656_037
                var b: UInt64 = 0x9E37_79B9_7F4A_7C15
                let actionType = (rule["action"] as? [String: Any])?["type"] as? String ?? ""
                feedHashString(&a, &b, actionType)
                let cs: UInt64 = (trigger["url-filter-is-case-sensitive"] as? Bool) == true ? 1 : 0
                a ^= cs
                a &*= 1_099_511_628_211
                b = (b &* 6_364_136_223_846_793_005) &+ cs
                feedHashArray(&a, &b, trigger["load-type"] as? [String], sorted: false)
                feedHashArray(&a, &b, trigger["resource-type"] as? [String], sorted: true)
                feedHashArray(&a, &b, trigger["if-domain"] as? [String], sorted: false)
                feedHashArray(&a, &b, trigger["unless-domain"] as? [String], sorted: false)
                feedHashString(&a, &b, urlFilter)
                return RuleDedupHash(a: a, b: b)
            }

            var parsedBuckets: [(id: String, buckets: WebKitRuleCompiler.CompiledRuleBuckets)] = []
            var allBadfilterKeys = Set<String>()
            var counts: [String: Int] = [:]

            for input in inputs {
                autoreleasepool {
                    guard input.isEnabled,
                          let rawData = try? Data(contentsOf: input.fileURL),
                          !rawData.isEmpty else {
                        counts[input.id] = 0
                        return
                    }

                    let buckets: WebKitRuleCompiler.CompiledRuleBuckets
                    switch input.format {
                    case .dnrJSON:
                        buckets = WebKitRuleCompiler.parseDNRJSONToBuckets(rawData, maxRules: input.budget)
                    case .abpFilterList:
                        let text = String(data: rawData, encoding: .utf8) ?? String(data: rawData, encoding: .isoLatin1) ?? ""
                        buckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(
                            text,
                            maxRules: input.budget,
                            allowTrustedScriptlets: input.isTrusted
                        )
                    }

                    allBadfilterKeys.formUnion(buckets.badfilterKeys)
                    parsedBuckets.append((input.id, buckets))
                }
            }

            var userOverrideBuckets: WebKitRuleCompiler.CompiledRuleBuckets?
            if !activeOverrideUserRulesText.isEmpty {
                let parsedUser = WebKitRuleCompiler.parseUserRulesText(activeOverrideUserRulesText).buckets
                allBadfilterKeys.formUnion(parsedUser.badfilterKeys)
                userOverrideBuckets = parsedUser
            }

            if !allBadfilterKeys.isEmpty {
                for idx in parsedBuckets.indices {
                    WebKitRuleCompiler.applyBadfilters(allBadfilterKeys, to: &parsedBuckets[idx].buckets)
                }
                if userOverrideBuckets != nil {
                    WebKitRuleCompiler.applyBadfilters(allBadfilterKeys, to: &userOverrideBuckets!)
                }
            }
            allBadfilterKeys.removeAll(keepingCapacity: false)

            var anchoredNetworkBlocks: [[String: Any]] = []
            var wildcardNetworkBlocks: [[String: Any]] = []
            var scopedOrderedDNRGroups: [[[String: Any]]] = []
            var rawGenericUnlessCosmeticRules: [[String: Any]] = []
            var genericCosmeticRules: [[String: Any]] = []
            var rawSpecificCosmeticRules: [[String: Any]] = []
            var seenNetworkRuleHashes = Set<RuleDedupHash>()
            var seenAllowRuleHashes = Set<RuleDedupHash>()
            var seenGenericCosmeticAllowHashes = Set<RuleDedupHash>()
            var seenSpecificCosmeticAllowHashes = Set<RuleDedupHash>()
            var seenGlobalCosmeticSelectors = Set<String>()
            var uniqueGlobalCosmeticSelectors: [String] = []
            var allGlobalCosmeticExclusions = Set<String>()
            var allDomainCosmeticExceptions: [String: Set<String>] = [:]
            var combinedAllows: [[String: Any]] = []
            var genericCosmeticAllows: [[String: Any]] = []
            var specificCosmeticAllows: [[String: Any]] = []
            var rawScriptlets: [WebKitRuleCompiler.CompiledScriptletRule] = []
            var rawScriptletExceptions: [WebKitRuleCompiler.ScriptletExceptionRule] = []
            var rawCSSInjections: [WebKitRuleCompiler.CompiledCSSInjectionRule] = []
            var rawCSSExceptions: [WebKitRuleCompiler.CSSInjectionExceptionRule] = []
            var rawProceduralRules: [WebKitRuleCompiler.CompiledProceduralRule] = []
            var rawProceduralExceptions: [WebKitRuleCompiler.ProceduralExceptionRule] = []
            var exactHostFlags: [String: WebKitRuleCompiler.HostRuleFlags] = [:]
            var wildcardHostFlags: [String: WebKitRuleCompiler.HostRuleFlags] = [:]
            var seenPopupKeys = Set<WebKitRuleCompiler.CompiledPopupRule>()
            var combinedPopupRules: [WebKitRuleCompiler.CompiledPopupRule] = []
            var seenURLSkipKeys = Set<WebKitRuleCompiler.CompiledURLSkipRule>()
            var combinedURLSkipRules: [WebKitRuleCompiler.CompiledURLSkipRule] = []
            var seenRemoveParamKeys = Set<WebKitRuleCompiler.CompiledRemoveParamRule>()
            var combinedRemoveParamRules: [WebKitRuleCompiler.CompiledRemoveParamRule] = []

            for idx in parsedBuckets.indices {
                autoreleasepool {
                    let subID = parsedBuckets[idx].id
                    let buckets = parsedBuckets[idx].buckets
                    parsedBuckets[idx].buckets = WebKitRuleCompiler.CompiledRuleBuckets()

                    counts[subID] = buckets.totalCount
                    allGlobalCosmeticExclusions.formUnion(buckets.globalCosmeticExclusions)
                    for (sel, doms) in buckets.domainCosmeticExceptions {
                        allDomainCosmeticExceptions[sel, default: []].formUnion(doms)
                    }

                    for entry in buckets.hostFlagEntries {
                        if entry.domain.hasSuffix(".*") {
                            let prefix = String(entry.domain.dropLast(2))
                            if !prefix.isEmpty {
                                wildcardHostFlags[prefix, default: WebKitRuleCompiler.HostRuleFlags()].merge(entry.flags)
                            }
                        } else {
                            exactHostFlags[entry.domain, default: WebKitRuleCompiler.HostRuleFlags()].merge(entry.flags)
                        }
                    }

                    for popupRule in buckets.popupRules {
                        if seenPopupKeys.insert(popupRule).inserted {
                            combinedPopupRules.append(popupRule)
                        }
                    }

                    for skipRule in buckets.urlSkipRules {
                        if seenURLSkipKeys.insert(skipRule).inserted {
                            combinedURLSkipRules.append(skipRule)
                        }
                    }

                    for rpRule in buckets.removeParamRules {
                        if seenRemoveParamKeys.insert(rpRule).inserted {
                            combinedRemoveParamRules.append(rpRule)
                        }
                    }

                    if !buckets.scopedOrderedDNRGroups.isEmpty {
                        scopedOrderedDNRGroups.append(contentsOf: buckets.scopedOrderedDNRGroups)
                    } else if !buckets.scopedOrderedDNRRules.isEmpty {
                        scopedOrderedDNRGroups.append(buckets.scopedOrderedDNRRules)
                    }

                    for rule in buckets.blockAndCosmeticRules {
                        if let action = rule["action"] as? [String: Any],
                           (action["type"] as? String) == "css-display-none" {
                            if let selectorCSV = action["selector"] as? String,
                               let trigger = rule["trigger"] as? [String: Any] {
                                if trigger["if-domain"] == nil && trigger["unless-domain"] == nil {
                                    if uniqueGlobalCosmeticSelectors.count < maxGlobalCosmetics {
                                        for sel in WebKitRuleCompiler.splitTopLevelCSSSelectors(selectorCSV) {
                                            if seenGlobalCosmeticSelectors.insert(sel).inserted {
                                                uniqueGlobalCosmeticSelectors.append(sel)
                                                if uniqueGlobalCosmeticSelectors.count >= maxGlobalCosmetics { break }
                                            }
                                        }
                                    }
                                } else if trigger["unless-domain"] != nil {
                                    // Negated-domain (`~domain##sel`) rules are generic cosmetics disabled by `$generichide`.
                                    rawGenericUnlessCosmeticRules.append(rule)
                                } else {
                                    rawSpecificCosmeticRules.append(rule)
                                }
                            }
                            continue
                        }

                        if let h = networkRuleDedupHash(rule), !seenNetworkRuleHashes.insert(h).inserted {
                            continue
                        }
                        let urlFilter = ((rule["trigger"] as? [String: Any])?["url-filter"] as? String) ?? ""
                        if urlFilter.hasPrefix("^") && !urlFilter.contains(".*") && Self.extractAnchoredHost(from: urlFilter) != nil {
                            anchoredNetworkBlocks.append(rule)
                        } else {
                            wildcardNetworkBlocks.append(rule)
                        }
                    }

                    for allowRule in buckets.allowRules {
                        if let h = networkRuleDedupHash(allowRule), !seenAllowRuleHashes.insert(h).inserted {
                            continue
                        }
                        combinedAllows.append(allowRule)
                    }

                    let bucketGenericAllows = (buckets.genericCosmeticAllowRules.isEmpty && buckets.specificCosmeticAllowRules.isEmpty)
                        ? buckets.cosmeticAllowRules
                        : buckets.genericCosmeticAllowRules
                    for gAllow in bucketGenericAllows {
                        if let h = networkRuleDedupHash(gAllow), !seenGenericCosmeticAllowHashes.insert(h).inserted {
                            continue
                        }
                        genericCosmeticAllows.append(gAllow)
                    }

                    let bucketSpecificAllows = (buckets.genericCosmeticAllowRules.isEmpty && buckets.specificCosmeticAllowRules.isEmpty)
                        ? buckets.cosmeticAllowRules
                        : buckets.specificCosmeticAllowRules
                    for sAllow in bucketSpecificAllows {
                        if let h = networkRuleDedupHash(sAllow), !seenSpecificCosmeticAllowHashes.insert(h).inserted {
                            continue
                        }
                        specificCosmeticAllows.append(sAllow)
                    }

                    rawScriptlets.append(contentsOf: buckets.scriptletRules)
                    rawScriptletExceptions.append(contentsOf: buckets.scriptletExceptions)
                    rawCSSInjections.append(contentsOf: buckets.cssInjectionRules)
                    rawCSSExceptions.append(contentsOf: buckets.cssInjectionExceptions)
                    rawProceduralRules.append(contentsOf: buckets.proceduralRules)
                    rawProceduralExceptions.append(contentsOf: buckets.proceduralExceptions)
                }
            }
            parsedBuckets.removeAll(keepingCapacity: false)

            // Fold user-rule overrides (`@@...`, `$document`/`$elemhide`/`$specifichide`, `#@#`) into
            // community shards/cosmetic subtraction so user exceptions beat community rules.
            if let userOverrides = userOverrideBuckets {
                allGlobalCosmeticExclusions.formUnion(userOverrides.globalCosmeticExclusions)
                for (sel, doms) in userOverrides.domainCosmeticExceptions {
                    allDomainCosmeticExceptions[sel, default: []].formUnion(doms)
                }
                for allowRule in userOverrides.allowRules {
                    if let h = networkRuleDedupHash(allowRule), !seenAllowRuleHashes.insert(h).inserted {
                        continue
                    }
                    combinedAllows.append(allowRule)
                }
                let uGenAllows = (userOverrides.genericCosmeticAllowRules.isEmpty && userOverrides.specificCosmeticAllowRules.isEmpty)
                    ? userOverrides.cosmeticAllowRules
                    : userOverrides.genericCosmeticAllowRules
                for gAllow in uGenAllows {
                    if let h = networkRuleDedupHash(gAllow), !seenGenericCosmeticAllowHashes.insert(h).inserted {
                        continue
                    }
                    genericCosmeticAllows.append(gAllow)
                }
                let uSpecAllows = (userOverrides.genericCosmeticAllowRules.isEmpty && userOverrides.specificCosmeticAllowRules.isEmpty)
                    ? userOverrides.cosmeticAllowRules
                    : userOverrides.specificCosmeticAllowRules
                for sAllow in uSpecAllows {
                    if let h = networkRuleDedupHash(sAllow), !seenSpecificCosmeticAllowHashes.insert(h).inserted {
                        continue
                    }
                    specificCosmeticAllows.append(sAllow)
                }
                userOverrideBuckets = nil
            }

            seenNetworkRuleHashes.removeAll(keepingCapacity: false)
            seenAllowRuleHashes.removeAll(keepingCapacity: false)
            seenGenericCosmeticAllowHashes.removeAll(keepingCapacity: false)
            seenSpecificCosmeticAllowHashes.removeAll(keepingCapacity: false)
            seenGlobalCosmeticSelectors.removeAll(keepingCapacity: false)
            seenPopupKeys.removeAll(keepingCapacity: false)
            seenURLSkipKeys.removeAll(keepingCapacity: false)
            seenRemoveParamKeys.removeAll(keepingCapacity: false)

            if !allGlobalCosmeticExclusions.isEmpty {
                uniqueGlobalCosmeticSelectors.removeAll { allGlobalCosmeticExclusions.contains($0) }
            }

            // Re-pack global cosmetic selectors, attaching `unless-domain` or routing `.*` wildcard `#@#` to CSS runtime.
            var unexceptedGlobalSelectors: [String] = []
            for sel in uniqueGlobalCosmeticSelectors {
                if let excDoms = allDomainCosmeticExceptions[sel], !excDoms.isEmpty {
                    if excDoms.contains(where: { $0.hasSuffix(".*") }) {
                        rawCSSInjections.append(
                            WebKitRuleCompiler.CompiledCSSInjectionRule(
                                positiveDomains: [],
                                excludedDomains: Array(Set(excDoms)).sorted(),
                                selector: sel,
                                declarations: "display: none !important;",
                                isGeneric: true
                            )
                        )
                        continue
                    }
                    let concreteUnless = Array(Set(excDoms.compactMap { WebKitRuleCompiler.sanitizeDomainWildcard($0) })).sorted()
                    if !concreteUnless.isEmpty {
                        genericCosmeticRules.append([
                            "trigger": [
                                "url-filter": "^https?://",
                                "unless-domain": concreteUnless
                            ],
                            "action": [
                                "type": "css-display-none",
                                "selector": sel
                            ]
                        ])
                        continue
                    }
                }
                unexceptedGlobalSelectors.append(sel)
            }
            uniqueGlobalCosmeticSelectors.removeAll(keepingCapacity: false)

            var gIdx = 0
            while gIdx < unexceptedGlobalSelectors.count {
                let gEnd = min(gIdx + 20, unexceptedGlobalSelectors.count)
                genericCosmeticRules.append([
                    "trigger": ["url-filter": "^https?://"],
                    "action": [
                        "type": "css-display-none",
                        "selector": unexceptedGlobalSelectors[gIdx..<gEnd].joined(separator: ", ")
                    ]
                ])
                gIdx = gEnd
            }
            unexceptedGlobalSelectors.removeAll(keepingCapacity: false)

            // Apply cross-list `#@#` exclusions across `unless-domain` generic cosmetic rules.
            if allGlobalCosmeticExclusions.isEmpty && allDomainCosmeticExceptions.isEmpty {
                genericCosmeticRules.append(contentsOf: rawGenericUnlessCosmeticRules)
            } else {
                for rule in rawGenericUnlessCosmeticRules {
                    guard let trigger = rule["trigger"] as? [String: Any],
                          let unlessDomains = trigger["unless-domain"] as? [String],
                          let action = rule["action"] as? [String: Any],
                          let selCSV = action["selector"] as? String else {
                        genericCosmeticRules.append(rule)
                        continue
                    }
                    let rawSels = WebKitRuleCompiler.splitTopLevelCSSSelectors(selCSV)
                    let activeSels = allGlobalCosmeticExclusions.isEmpty
                        ? rawSels
                        : rawSels.filter { !allGlobalCosmeticExclusions.contains($0) }
                    guard !activeSels.isEmpty else { continue }

                    var cleanBatch: [String] = []
                    for sel in activeSels {
                        if let excDoms = allDomainCosmeticExceptions[sel], !excDoms.isEmpty {
                            if excDoms.contains(where: { $0.hasSuffix(".*") }) {
                                let existingExcl = unlessDomains.map { $0.hasPrefix("*") ? String($0.dropFirst()) : $0 }
                                rawCSSInjections.append(
                                    WebKitRuleCompiler.CompiledCSSInjectionRule(
                                        positiveDomains: [],
                                        excludedDomains: Array(Set(existingExcl + excDoms)).sorted(),
                                        selector: sel,
                                        declarations: "display: none !important;",
                                        isGeneric: true
                                    )
                                )
                            } else {
                                let extraUnless = excDoms.compactMap { WebKitRuleCompiler.sanitizeDomainWildcard($0) }
                                let mergedUnless = Array(Set(unlessDomains + extraUnless)).sorted()
                                genericCosmeticRules.append([
                                    "trigger": ["url-filter": "^https?://", "unless-domain": mergedUnless],
                                    "action": ["type": "css-display-none", "selector": sel]
                                ])
                            }
                        } else {
                            cleanBatch.append(sel)
                        }
                    }
                    if !cleanBatch.isEmpty {
                        genericCosmeticRules.append([
                            "trigger": trigger,
                            "action": ["type": "css-display-none", "selector": cleanBatch.joined(separator: ", ")]
                        ])
                    }
                }
            }
            rawGenericUnlessCosmeticRules.removeAll(keepingCapacity: false)

            // Apply cross-list `#@#` exceptions (including subdomain narrowing) to domain-scoped `if-domain` cosmetic rules.
            var specificCosmeticRules: [[String: Any]] = []
            if allGlobalCosmeticExclusions.isEmpty && allDomainCosmeticExceptions.isEmpty {
                specificCosmeticRules = rawSpecificCosmeticRules
            } else {
                specificCosmeticRules.reserveCapacity(rawSpecificCosmeticRules.count)
                for rule in rawSpecificCosmeticRules {
                    guard let trigger = rule["trigger"] as? [String: Any],
                          let ifDomains = trigger["if-domain"] as? [String],
                          let action = rule["action"] as? [String: Any],
                          let selCSV = action["selector"] as? String else {
                        specificCosmeticRules.append(rule)
                        continue
                    }
                    let rawSels = WebKitRuleCompiler.splitTopLevelCSSSelectors(selCSV)
                    let activeSels = allGlobalCosmeticExclusions.isEmpty
                        ? rawSels
                        : rawSels.filter { !allGlobalCosmeticExclusions.contains($0) }
                    guard !activeSels.isEmpty else { continue }

                    let hasAnyDomainException = !allDomainCosmeticExceptions.isEmpty
                        && activeSels.contains { allDomainCosmeticExceptions[$0] != nil }
                    if !hasAnyDomainException {
                        if activeSels.count == rawSels.count {
                            specificCosmeticRules.append(rule)
                        } else {
                            specificCosmeticRules.append([
                                "trigger": trigger,
                                "action": ["type": "css-display-none", "selector": activeSels.joined(separator: ", ")]
                            ])
                        }
                        continue
                    }

                    var cleanBatch: [String] = []
                    for sel in activeSels {
                        if let excDoms = allDomainCosmeticExceptions[sel], !excDoms.isEmpty {
                            var remainingDFAIf: [String] = []
                            for wildcardDom in ifDomains {
                                let cleanIf = wildcardDom.hasPrefix("*") ? String(wildcardDom.dropFirst()) : wildcardDom
                                let cancelled = excDoms.contains { ex in
                                    if ex.hasSuffix(".*") {
                                        return DomainNormalizer.host(cleanIf, matchesWildcardTLD: ex)
                                    }
                                    return cleanIf == ex || cleanIf.hasSuffix(".\(ex)")
                                }
                                if cancelled { continue }
                                let narrowingExcls = excDoms.filter { ex in
                                    !ex.hasSuffix(".*") && ex.hasSuffix(".\(cleanIf)")
                                }
                                if !narrowingExcls.isEmpty {
                                    rawCSSInjections.append(
                                        WebKitRuleCompiler.CompiledCSSInjectionRule(
                                            positiveDomains: [cleanIf],
                                            excludedDomains: Array(Set(narrowingExcls)).sorted(),
                                            selector: sel,
                                            declarations: "display: none !important;",
                                            isGeneric: false
                                        )
                                    )
                                } else {
                                    remainingDFAIf.append(wildcardDom)
                                }
                            }
                            if !remainingDFAIf.isEmpty {
                                specificCosmeticRules.append([
                                    "trigger": ["url-filter": "^https?://", "if-domain": remainingDFAIf],
                                    "action": ["type": "css-display-none", "selector": sel]
                                ])
                            }
                        } else {
                            cleanBatch.append(sel)
                        }
                    }
                    if !cleanBatch.isEmpty {
                        specificCosmeticRules.append([
                            "trigger": trigger,
                            "action": ["type": "css-display-none", "selector": cleanBatch.joined(separator: ", ")]
                        ])
                    }
                }
            }
            rawSpecificCosmeticRules.removeAll(keepingCapacity: false)

            if !allGlobalCosmeticExclusions.isEmpty || !allDomainCosmeticExceptions.isEmpty {
                for sel in allGlobalCosmeticExclusions {
                    rawCSSExceptions.append(
                        WebKitRuleCompiler.CSSInjectionExceptionRule(
                            domains: [],
                            selector: sel,
                            declarations: "display: none !important;"
                        )
                    )
                    rawProceduralExceptions.append(
                        WebKitRuleCompiler.ProceduralExceptionRule(domains: [], rawSelector: sel)
                    )
                }
                for (sel, doms) in allDomainCosmeticExceptions where !doms.isEmpty {
                    let domList = Array(doms)
                    rawCSSExceptions.append(
                        WebKitRuleCompiler.CSSInjectionExceptionRule(
                            domains: domList,
                            selector: sel,
                            declarations: "display: none !important;"
                        )
                    )
                    rawProceduralExceptions.append(
                        WebKitRuleCompiler.ProceduralExceptionRule(domains: domList, rawSelector: sel)
                    )
                }
            }
            allGlobalCosmeticExclusions.removeAll(keepingCapacity: false)
            allDomainCosmeticExceptions.removeAll(keepingCapacity: false)

            let finalScriptlets = WebKitRuleCompiler.resolveScriptletRules(
                rawScriptlets,
                exceptions: rawScriptletExceptions,
                maxRules: maxScriptlets
            )
            rawScriptlets.removeAll(keepingCapacity: false)
            rawScriptletExceptions.removeAll(keepingCapacity: false)
            if let encodedScriptlets = try? JSONEncoder().encode(finalScriptlets) {
                Self.writeDataIfChanged(encodedScriptlets, to: scriptletsOutputURL)
            }

            let finalCSSInjections = WebKitRuleCompiler.resolveCSSInjectionRules(
                rawCSSInjections,
                exceptions: rawCSSExceptions
            )
            rawCSSInjections.removeAll(keepingCapacity: false)
            rawCSSExceptions.removeAll(keepingCapacity: false)
            if let encodedCSS = try? JSONEncoder().encode(finalCSSInjections) {
                Self.writeDataIfChanged(encodedCSS, to: cssOutputURL)
            }

            let finalProceduralRules = WebKitRuleCompiler.resolveProceduralRules(
                rawProceduralRules,
                exceptions: rawProceduralExceptions
            )
            rawProceduralRules.removeAll(keepingCapacity: false)
            rawProceduralExceptions.removeAll(keepingCapacity: false)
            if let encodedProc = try? JSONEncoder().encode(finalProceduralRules) {
                Self.writeDataIfChanged(encodedProc, to: procOutputURL)
            }

            let persistedFlags = WebKitRuleCompiler.PersistedHostFlags(
                exact: exactHostFlags,
                wildcards: wildcardHostFlags
            )
            if let encodedFlags = try? JSONEncoder().encode(persistedFlags) {
                Self.writeDataIfChanged(encodedFlags, to: hostFlagsOutputURL)
            }

            if let encodedPopups = try? JSONEncoder().encode(combinedPopupRules) {
                Self.writeDataIfChanged(encodedPopups, to: popupRulesOutputURL)
            }

            let persistedURLHygiene = WebKitRuleCompiler.PersistedURLHygieneRules(
                urlSkipRules: combinedURLSkipRules,
                removeParamRules: combinedRemoveParamRules
            )
            if let encodedURLHygiene = try? JSONEncoder().encode(persistedURLHygiene) {
                Self.writeDataIfChanged(encodedURLHygiene, to: urlHygieneOutputURL)
            }

            let totalScopedDNRRules = scopedOrderedDNRGroups.reduce(0) { $0 + $1.count }
            let totalNetworkBlocks = anchoredNetworkBlocks.count + wildcardNetworkBlocks.count + totalScopedDNRRules
            let totalDFARules = totalNetworkBlocks + genericCosmeticRules.count + specificCosmeticRules.count + combinedAllows.count

            var netPayloads: [EncodedChunkPayload] = []
            var gcosPayloads: [EncodedChunkPayload] = []
            var scosPayloads: [EncodedChunkPayload] = []

            if totalDFARules > 0 {
                func appendChunked(_ rules: [[String: Any]], allowTail: [[String: Any]], maxPerChunk: Int, into target: inout [EncodedChunkPayload]) {
                    guard !rules.isEmpty else { return }
                    let stride = max(4_000, maxPerChunk - allowTail.count)
                    var cursor = 0
                    while cursor < rules.count {
                        let end = min(cursor + stride, rules.count)
                        let chunkRules = allowTail.isEmpty ? Array(rules[cursor..<end]) : (Array(rules[cursor..<end]) + allowTail)
                        if let encoded = Self.encodeChunkPayload(chunkRules) {
                            target.append(encoded)
                        }
                        cursor = end
                    }
                }

                func appendGroupedChunked(
                    _ groups: [[[String: Any]]],
                    allowTail: [[String: Any]],
                    maxPerChunk: Int,
                    into target: inout [EncodedChunkPayload]
                ) {
                    guard !groups.isEmpty else { return }
                    let maxBody = max(4_000, maxPerChunk - allowTail.count)
                    var batch: [[String: Any]] = []
                    for group in groups where !group.isEmpty {
                        if !batch.isEmpty && (batch.count + group.count > maxBody) {
                            let chunkRules = allowTail.isEmpty ? batch : (batch + allowTail)
                            if let encoded = Self.encodeChunkPayload(chunkRules) {
                                target.append(encoded)
                            }
                            batch.removeAll(keepingCapacity: true)
                        }
                        batch.append(contentsOf: group)
                    }
                    if !batch.isEmpty {
                        let chunkRules = allowTail.isEmpty ? batch : (batch + allowTail)
                        if let encoded = Self.encodeChunkPayload(chunkRules) {
                            target.append(encoded)
                        }
                    }
                }

                // 1. Atomic omitted-URL DNR groups + Wildcard & path-wildcard network list + ALL network allow rules.
                if !scopedOrderedDNRGroups.isEmpty && (totalScopedDNRRules + wildcardNetworkBlocks.count + combinedAllows.count <= maxWildcardPerChunk) {
                    var mergedWildcard: [[String: Any]] = []
                    mergedWildcard.reserveCapacity(totalScopedDNRRules + wildcardNetworkBlocks.count)
                    for group in scopedOrderedDNRGroups {
                        mergedWildcard.append(contentsOf: group)
                    }
                    mergedWildcard.append(contentsOf: wildcardNetworkBlocks)
                    appendChunked(mergedWildcard, allowTail: combinedAllows, maxPerChunk: maxWildcardPerChunk, into: &netPayloads)
                } else {
                    if !scopedOrderedDNRGroups.isEmpty {
                        appendGroupedChunked(scopedOrderedDNRGroups, allowTail: combinedAllows, maxPerChunk: maxWildcardPerChunk, into: &netPayloads)
                    }
                    if !wildcardNetworkBlocks.isEmpty {
                        appendChunked(wildcardNetworkBlocks, allowTail: combinedAllows, maxPerChunk: maxWildcardPerChunk, into: &netPayloads)
                    }
                }
                scopedOrderedDNRGroups.removeAll(keepingCapacity: false)
                wildcardNetworkBlocks.removeAll(keepingCapacity: false)

                // 2. Registrable-domain-sharded anchored network chunks (`<= 65k` each + unanchored allow tail).
                if !anchoredNetworkBlocks.isEmpty {
                    let shardCount = max(1, min(4, (anchoredNetworkBlocks.count + 54_999) / 55_000))
                    var blockShards = Array(repeating: [[String: Any]](), count: shardCount)
                    var allowShards = Array(repeating: [[String: Any]](), count: shardCount)
                    var unanchoredAllows: [[String: Any]] = []

                    for rule in anchoredNetworkBlocks {
                        let urlFilter = ((rule["trigger"] as? [String: Any])?["url-filter"] as? String) ?? ""
                        if let host = Self.extractAnchoredHost(from: urlFilter) {
                            let regDom = DomainNormalizer.registrableDomain(for: host)
                            let shardIdx = Int(Self.stableFNV1aHash(regDom) % UInt64(shardCount))
                            blockShards[shardIdx].append(rule)
                        } else {
                            blockShards[0].append(rule)
                        }
                    }
                    anchoredNetworkBlocks.removeAll(keepingCapacity: false)

                    for allowRule in combinedAllows {
                        let urlFilter = ((allowRule["trigger"] as? [String: Any])?["url-filter"] as? String) ?? ""
                        if !urlFilter.contains(".*"), let host = Self.extractAnchoredHost(from: urlFilter) {
                            let regDom = DomainNormalizer.registrableDomain(for: host)
                            let shardIdx = Int(Self.stableFNV1aHash(regDom) % UInt64(shardCount))
                            allowShards[shardIdx].append(allowRule)
                        } else {
                            unanchoredAllows.append(allowRule)
                        }
                    }

                    for shardIdx in 0..<shardCount where !blockShards[shardIdx].isEmpty {
                        let shardAllows = allowShards[shardIdx] + unanchoredAllows
                        appendChunked(blockShards[shardIdx], allowTail: shardAllows, maxPerChunk: maxAnchoredPerChunk, into: &netPayloads)
                        blockShards[shardIdx] = []
                        allowShards[shardIdx] = []
                    }
                    unanchoredAllows.removeAll(keepingCapacity: false)
                } else if wildcardNetworkBlocks.isEmpty && totalScopedDNRRules == 0 && !combinedAllows.isEmpty {
                    if let encoded = Self.encodeChunkPayload(combinedAllows) {
                        netPayloads.append(encoded)
                    }
                }
                combinedAllows.removeAll(keepingCapacity: false)

                // 3. Separated cosmetic lists (`genericCosmeticLists` vs `specificCosmeticLists`) with split allow tails
                // so `$specifichide` never disables generic cosmetics.
                appendChunked(genericCosmeticRules, allowTail: genericCosmeticAllows, maxPerChunk: maxWildcardPerChunk, into: &gcosPayloads)
                appendChunked(specificCosmeticRules, allowTail: specificCosmeticAllows, maxPerChunk: maxWildcardPerChunk, into: &scosPayloads)
                genericCosmeticRules.removeAll(keepingCapacity: false)
                specificCosmeticRules.removeAll(keepingCapacity: false)
                genericCosmeticAllows.removeAll(keepingCapacity: false)
                specificCosmeticAllows.removeAll(keepingCapacity: false)
            }

            let snapshot = Self.buildCompiledRuntimeSnapshot(
                communityScriptlets: finalScriptlets,
                communityCSSInjections: finalCSSInjections,
                communityProceduralRules: finalProceduralRules,
                communityHostFlags: persistedFlags,
                communityPopupRules: combinedPopupRules,
                communityURLSkipRules: combinedURLSkipRules,
                communityRemoveParamRules: combinedRemoveParamRules,
                userOverlay: userOverlay
            )

            return BackgroundCompileOutput(
                countsByID: counts,
                netPayloads: netPayloads,
                gcosPayloads: gcosPayloads,
                scosPayloads: scosPayloads,
                totalDFARules: totalDFARules,
                scriptletRules: finalScriptlets,
                cssInjectionRules: finalCSSInjections,
                proceduralRules: finalProceduralRules,
                hostFlags: persistedFlags,
                popupRules: combinedPopupRules,
                urlSkipRules: combinedURLSkipRules,
                removeParamRules: combinedRemoveParamRules,
                runtimeSnapshot: snapshot
            )
        }.value

        self.communityScriptlets = parsed.scriptletRules
        self.communityCSSInjections = parsed.cssInjectionRules
        self.communityProceduralRules = parsed.proceduralRules
        self.communityHostFlags = parsed.hostFlags
        self.communityPopupRules = parsed.popupRules
        self.communityURLSkipRules = parsed.urlSkipRules
        self.communityRemoveParamRules = parsed.removeParamRules
        self.applyRuntimeSnapshot(parsed.runtimeSnapshot)

        for idx in subscriptions.indices {
            subscriptions[idx].compiledRuleCount = parsed.countsByID[subscriptions[idx].id] ?? 0
        }
        await persistSubscriptionsAsync()

        let sigKey = Self.compiledSignatureKey + stateDefaultsNamespace
        let verKey = Self.compiledCompilerVersionKey + stateDefaultsNamespace
        let chunkKey = Self.compiledChunkCountKey + stateDefaultsNamespace
        let chunkIDsKey = Self.compiledChunkIDsKey + stateDefaultsNamespace
        let netIDsKey = Self.compiledNetChunkIDsKey + stateDefaultsNamespace
        let gcosIDsKey = Self.compiledGCosChunkIDsKey + stateDefaultsNamespace
        let scosIDsKey = Self.compiledSCosChunkIDsKey + stateDefaultsNamespace
        let totalKey = Self.compiledRuleTotalKey + stateDefaultsNamespace
        let previousChunkIDs = Set(persistedChunkIdentifiers())
        let userChunkID = "\(Self.userChunkIdentifierPrefix)\(stateDefaultsNamespace)"
        var chunkDigests = loadCompiledChunkDigests()

        var netPayloads: [EncodedChunkPayload] = []
        var gcosPayloads: [EncodedChunkPayload] = []
        var scosPayloads: [EncodedChunkPayload] = []
        swap(&netPayloads, &parsed.netPayloads)
        swap(&gcosPayloads, &parsed.gcosPayloads)
        swap(&scosPayloads, &parsed.scosPayloads)
        let totalDFARules = parsed.totalDFARules
        let scriptletRuleCount = parsed.scriptletRules.count

        guard let store = WKContentRuleListStore.default() else {
            self.activeRuleCount = scriptletRuleCount
            return
        }

        if netPayloads.isEmpty && gcosPayloads.isEmpty && scosPayloads.isEmpty {
            for staleID in previousChunkIDs {
                try? await store.removeContentRuleList(forIdentifier: staleID)
                chunkDigests.removeValue(forKey: staleID)
            }
            self.compiledNetworkLists = []
            self.compiledGenericCosmeticLists = []
            self.compiledSpecificCosmeticLists = []
            self.compiledLists = self.compiledUserRuleList.map { [$0] } ?? []
            self.compiledListsGeneration &+= 1
            self.activeRuleCount = scriptletRuleCount
            UserDefaults.standard.set(computeStateSignature(), forKey: sigKey)
            UserDefaults.standard.set(Self.compilerSchemaVersion, forKey: verKey)
            UserDefaults.standard.set(0, forKey: chunkKey)
            UserDefaults.standard.set([String](), forKey: chunkIDsKey)
            UserDefaults.standard.set([String](), forKey: netIDsKey)
            UserDefaults.standard.set([String](), forKey: gcosIDsKey)
            UserDefaults.standard.set([String](), forKey: scosIDsKey)
            UserDefaults.standard.set(self.activeRuleCount, forKey: totalKey)
            saveCompiledChunkDigests(chunkDigests.filter { $0.key == userChunkID })
            return
        }

        let (builtNetLists, builtNetIDs) = await compilePayloads(
            &netPayloads,
            identifierPrefix: Self.netChunkIdentifierPrefix,
            store: store,
            digests: &chunkDigests
        )
        let (builtGCosLists, builtGCosIDs) = await compilePayloads(
            &gcosPayloads,
            identifierPrefix: Self.gcosChunkIdentifierPrefix,
            store: store,
            digests: &chunkDigests
        )
        let (builtSCosLists, builtSCosIDs) = await compilePayloads(
            &scosPayloads,
            identifierPrefix: Self.scosChunkIdentifierPrefix,
            store: store,
            digests: &chunkDigests
        )

        let builtIDs = builtNetIDs + builtGCosIDs + builtSCosIDs
        let builtIDSet = Set(builtIDs)
        for staleID in previousChunkIDs.subtracting(builtIDSet) {
            try? await store.removeContentRuleList(forIdentifier: staleID)
            chunkDigests.removeValue(forKey: staleID)
        }
        let retainedDigestIDs = builtIDSet.union([userChunkID])
        chunkDigests = chunkDigests.filter { retainedDigestIDs.contains($0.key) }

        self.compiledNetworkLists = builtNetLists
        self.compiledGenericCosmeticLists = builtGCosLists
        self.compiledSpecificCosmeticLists = builtSCosLists
        let allLists = builtNetLists + builtGCosLists + builtSCosLists + (self.compiledUserRuleList.map { [$0] } ?? [])
        self.compiledLists = allLists
        self.compiledListsGeneration &+= 1
        let dfaTotal = allLists.isEmpty ? 0 : totalDFARules
        self.activeRuleCount = dfaTotal + scriptletRuleCount
        UserDefaults.standard.set(computeStateSignature(), forKey: sigKey)
        UserDefaults.standard.set(Self.compilerSchemaVersion, forKey: verKey)
        UserDefaults.standard.set(builtIDs.count, forKey: chunkKey)
        UserDefaults.standard.set(builtIDs, forKey: chunkIDsKey)
        UserDefaults.standard.set(builtNetIDs, forKey: netIDsKey)
        UserDefaults.standard.set(builtGCosIDs, forKey: gcosIDsKey)
        UserDefaults.standard.set(builtSCosIDs, forKey: scosIDsKey)
        UserDefaults.standard.set(self.activeRuleCount, forKey: totalKey)
        saveCompiledChunkDigests(chunkDigests)
    }

    private struct RuleIsolationState {
        var isolatedBadCount = 0
        var probesUsed = 0
        let maxBadRulesToIsolate = 16
        let maxCompileProbes = 40
        let probeID = "dysprosium.filters.probe.0"
    }

    private func compileEncodedChunkResiliently(
        jsonPayload: String,
        identifier: String,
        store: WKContentRuleListStore,
        digests: inout [String: String]
    ) async -> WKContentRuleList? {
        let payloadDigest = await Task.detached(priority: .utility) {
            Self.sha256Hex(jsonPayload)
        }.value
        if digests[identifier] == payloadDigest,
           // Swift async overlay bridges ObjC `lookUpContentRuleListForIdentifier:` to `contentRuleList(forIdentifier:)`.
           let existing = try? await store.contentRuleList(forIdentifier: identifier) {
            return existing
        }
        if let compiled = try? await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: jsonPayload) {
            digests[identifier] = payloadDigest
            return compiled
        }
        guard let data = jsonPayload.data(using: .utf8),
              let rules = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            digests.removeValue(forKey: identifier)
            return nil
        }
        var isolationState = RuleIsolationState()
        let cleanSubset = await isolateValidRules(rules, state: &isolationState, store: store)
        try? await store.removeContentRuleList(forIdentifier: isolationState.probeID)
        guard !cleanSubset.isEmpty,
              let encoded = Self.encodeJSONString(cleanSubset),
              let compiled = try? await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: encoded) else {
            digests.removeValue(forKey: identifier)
            return nil
        }
        digests[identifier] = payloadDigest
        return compiled
    }

    private func probeSliceCompiles(
        _ slice: [[String: Any]],
        state: inout RuleIsolationState,
        store: WKContentRuleListStore
    ) async -> Bool {
        guard !slice.isEmpty, state.probesUsed < state.maxCompileProbes else { return false }
        guard let encoded = Self.encodeJSONString(slice) else { return false }
        state.probesUsed += 1
        return (try? await store.compileContentRuleList(
            forIdentifier: state.probeID,
            encodedContentRuleList: encoded
        )) != nil
    }

    /// Bisects a known-failing rule slice without dropping healthy halves or exceeding probe/fault budgets.
    private func isolateValidRules(
        _ slice: [[String: Any]],
        state: inout RuleIsolationState,
        store: WKContentRuleListStore
    ) async -> [[String: Any]] {
        guard !slice.isEmpty else { return [] }
        if slice.count == 1 {
            state.isolatedBadCount += 1
            return []
        }
        guard state.isolatedBadCount < state.maxBadRulesToIsolate,
              state.probesUsed < state.maxCompileProbes else {
            return []
        }
        let mid = slice.count / 2
        let left = Array(slice[..<mid])
        let right = Array(slice[mid...])
        if await probeSliceCompiles(left, state: &state, store: store) {
            // `left` compiled cleanly; since `slice` failed, the fault lives in `right`.
            let cleanRight = await isolateValidRules(right, state: &state, store: store)
            return left + cleanRight
        }
        guard state.probesUsed < state.maxCompileProbes else {
            return []
        }
        let cleanLeft = await isolateValidRules(left, state: &state, store: store)
        guard state.isolatedBadCount < state.maxBadRulesToIsolate,
              state.probesUsed < state.maxCompileProbes else {
            return cleanLeft
        }
        if await probeSliceCompiles(right, state: &state, store: store) {
            return cleanLeft + right
        }
        guard state.probesUsed < state.maxCompileProbes else {
            return cleanLeft
        }
        let cleanRight = await isolateValidRules(right, state: &state, store: store)
        return cleanLeft + cleanRight
    }

    private func propagateUpdatedListsToControllers() async {
        attachedControllers.removeAll { $0.controller == nil }
        let entries = attachedControllers
        for entry in entries {
            guard let controller = entry.controller else { continue }
            let host = entry.currentHostProvider()
            let rawEnabled = entry.isEnabledProvider()
            let effectiveEnabled = entry.profileID != nil
                ? rawEnabled
                : effectiveShieldEnabled(globalEnabled: rawEnabled, forHost: host)
            let seed = entry.fingerprintSeedProvider() ?? entry.storedExplicitSeedOverride
            let ua = entry.userAgentProfileProvider() ?? entry.lastUserAgentProfile
            let autoDark = entry.autoWebPageDarkModeProvider() ?? entry.lastAutoWebPageDarkMode
            let tier = cosmeticTier(forHost: host)
            let shieldEngine = FingerprintShieldEngine.shared
            let resolvedSeed = seed ?? (shieldEngine.isEnabled ? shieldEngine.standardSeed : nil)
            let resolvedMask = entry.lastMaskFoldableScreenOverride ?? shieldEngine.maskFoldableScreen
            let resolvedUA = ua ?? BrowserUserAgentProfile.persistedCurrent
            let resolvedAutoDark = autoDark ?? CleanroomBrowserStore.persistedAutoWebPageDarkMode
            let desiredScriptState = computeScriptInstallState(
                effectiveShield: effectiveEnabled,
                forHost: host,
                includeFingerprintShield: true,
                resolvedSeed: resolvedSeed,
                maskScreen: resolvedMask,
                effectiveUAProfile: resolvedUA,
                effectiveAutoDark: resolvedAutoDark,
                resolvedTier: effectiveEnabled ? tier : nil
            )
            if entry.lastInstalledScriptState != desiredScriptState {
                installUserScripts(
                    on: controller,
                    shieldEnabled: effectiveEnabled,
                    forHost: host,
                    includeFingerprintShield: true,
                    fingerprintSeedOverride: seed,
                    maskFoldableScreenOverride: entry.lastMaskFoldableScreenOverride,
                    userAgentProfileOverride: ua,
                    autoWebPageDarkModeOverride: autoDark,
                    cosmeticTierOverride: effectiveEnabled ? tier : nil
                )
            }
            let currentIndex = attachedControllers.firstIndex(where: { $0.controller === controller })
            let currentEntry = currentIndex.map { attachedControllers[$0] }
            let canSurgicalSwapUserList = effectiveEnabled
                && currentEntry?.lastAppliedRuleListEnabled == true
                && currentEntry?.lastAppliedRuleListGeneration == compiledListsGeneration
                && currentEntry?.lastAppliedUserRuleListGeneration != nil
                && currentEntry?.lastAppliedCosmeticTier == tier

            if canSurgicalSwapUserList {
                if currentEntry?.lastAppliedUserRuleListGeneration != userRuleListGeneration
                    || currentEntry?.lastAppliedUserRuleList !== compiledUserRuleList {
                    if let oldUser = currentEntry?.lastAppliedUserRuleList {
                        controller.remove(oldUser)
                    }
                    if let newUser = compiledUserRuleList {
                        controller.add(newUser)
                    }
                    if let idx = currentIndex {
                        attachedControllers[idx].lastAppliedUserRuleListGeneration = userRuleListGeneration
                        attachedControllers[idx].lastAppliedUserRuleList = compiledUserRuleList
                    }
                }
            } else {
                controller.removeAllContentRuleLists()
                if effectiveEnabled {
                    for list in ruleLists(for: tier) {
                        controller.add(list)
                    }
                }
                if let idx = currentIndex {
                    attachedControllers[idx].lastAppliedRuleListEnabled = effectiveEnabled
                    attachedControllers[idx].lastAppliedRuleListGeneration = compiledListsGeneration
                    attachedControllers[idx].lastAppliedUserRuleListGeneration = effectiveEnabled ? userRuleListGeneration : nil
                    attachedControllers[idx].lastAppliedUserRuleList = effectiveEnabled ? compiledUserRuleList : nil
                    attachedControllers[idx].lastAppliedCosmeticTier = effectiveEnabled ? tier : nil
                }
            }
        }
    }

    // MARK: - Persistence & Seed Subscription Catalog

    public nonisolated static var defaultCommunitySubscriptions: [FilterSubscription] {
        [
            // 1. Core Global Ad Networks (Enabled by Default)
            FilterSubscription(
                id: "ubol-core",
                title: "uBlock Origin Lite · Core Filters",
                subtitle: "uBOL-home MV3 network & video ad ruleset",
                sourceURL: URL(string: "https://cdn.jsdelivr.net/gh/uBlockOrigin/uBOL-home@main/chromium/rulesets/main/ublock-filters.json")!,
                category: .ads,
                format: .dnrJSON,
                maxRuleBudget: 18_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "adguard-ios-base",
                title: "AdGuard Base + EasyList (iOS)",
                subtitle: "WebKit-optimized global ad & pre-roll filter feed",
                sourceURL: URL(string: "https://filters.adtidy.org/ios/filters/2_optimized.txt")!,
                category: .ads,
                format: .abpFilterList,
                maxRuleBudget: 45_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),

            // 2. Chinese Regional & App-Redirect Annoyance Filters (Enabled by Default)
            FilterSubscription(
                id: "adguard-ios-chinese",
                title: "AdGuard Chinese Filter (iOS)",
                subtitle: "WebKit-optimized domestic ad SDKs & 'Open in App' overlays",
                sourceURL: URL(string: "https://filters.adtidy.org/ios/filters/224_optimized.txt")!,
                category: .regional,
                format: .abpFilterList,
                maxRuleBudget: 28_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "cjx-annoyance",
                title: "CJX's Annoyance List",
                subtitle: "Removes Chinese self-promo banners, QR prompts & nags",
                sourceURL: URL(string: "https://raw.githubusercontent.com/cjx82630/cjxlist/master/cjx-annoyance.txt")!,
                category: .regional,
                format: .abpFilterList,
                maxRuleBudget: 8_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),

            // 3. Privacy, Telemetry & Fingerprinting Protection (Enabled by Default)
            FilterSubscription(
                id: "ubo-privacy",
                title: "uBlock Origin · Privacy",
                subtitle: "Blocks telemetry beacons, session replay & analytics scripts",
                sourceURL: URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/privacy.txt")!,
                category: .privacy,
                format: .abpFilterList,
                maxRuleBudget: 12_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "adguard-ios-tracking",
                title: "AdGuard Tracking Protection (iOS)",
                subtitle: "WebKit-optimized tracker, pixel & fingerprinting defense",
                sourceURL: URL(string: "https://filters.adtidy.org/ios/filters/3_optimized.txt")!,
                category: .privacy,
                format: .abpFilterList,
                maxRuleBudget: 135_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),

            // 4. Malware, Phishing & Cryptojacking Defense (Enabled by Default)
            FilterSubscription(
                id: "ubo-badware",
                title: "uBlock Origin · Badware Risks",
                subtitle: "Blocks known malware, phishing & browser-mining hosts",
                sourceURL: URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/badware.txt")!,
                category: .security,
                format: .abpFilterList,
                maxRuleBudget: 12_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),

            // 5. Popups, Overlays & Anti-Adblock Scriptlets (Enabled by Default)
            FilterSubscription(
                id: "ubol-annoyances",
                title: "uBlock Origin Lite · Popups & Overlays",
                subtitle: "uBOL-home popunder, modal & overlay shield",
                sourceURL: URL(string: "https://cdn.jsdelivr.net/gh/uBlockOrigin/uBOL-home@main/chromium/rulesets/main/annoyances-overlays.json")!,
                category: .popups,
                format: .dnrJSON,
                maxRuleBudget: 5_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "adguard-ios-annoyances",
                title: "AdGuard Popups & Annoyances (iOS)",
                subtitle: "Blocks hostile popups ($popup) & floating banners",
                sourceURL: URL(string: "https://filters.adtidy.org/ios/filters/14_optimized.txt")!,
                category: .popups,
                format: .abpFilterList,
                maxRuleBudget: 30_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "easylist-anti-adblock",
                title: "Anti-Adblock Warning Removal",
                subtitle: "Community rules bypassing anti-adblock walls",
                sourceURL: URL(string: "https://easylist-downloads.adblockplus.org/antiadblockfilters.txt")!,
                category: .antiAdblock,
                format: .abpFilterList,
                maxRuleBudget: 8_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "ubo-unbreak",
                title: "uBlock Origin · Unbreak",
                subtitle: "Scriptlets fixing broken media players & anti-adblock walls",
                sourceURL: URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/unbreak.txt")!,
                category: .antiAdblock,
                format: .abpFilterList,
                maxRuleBudget: 12_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "ubo-quick-fixes",
                title: "uBlock Origin · Quick Fixes",
                subtitle: "Rapid-response anti-adblock & video player scriptlets",
                sourceURL: URL(string: "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt")!,
                category: .antiAdblock,
                format: .abpFilterList,
                maxRuleBudget: 12_000,
                isEnabled: true,
                isBuiltInSeed: true
            ),

            // 6. Pre-Seeded Optional Presets (Off by Default — Zero Memory Cost Until Toggled On)
            FilterSubscription(
                id: "adguard-ios-mobile",
                title: "AdGuard Mobile Ads Filter (iOS)",
                subtitle: "Optional mobile WAP/banner ad network rules",
                sourceURL: URL(string: "https://filters.adtidy.org/ios/filters/11_optimized.txt")!,
                category: .ads,
                format: .abpFilterList,
                maxRuleBudget: 20_000,
                isEnabled: false,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "adguard-ios-cookies",
                title: "AdGuard Cookie Notices (iOS)",
                subtitle: "Optional GDPR / EU cookie consent banner suppressor",
                sourceURL: URL(string: "https://filters.adtidy.org/ios/filters/18_optimized.txt")!,
                category: .popups,
                format: .abpFilterList,
                maxRuleBudget: 24_000,
                isEnabled: false,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "adguard-ios-social",
                title: "AdGuard Social Media Widgets (iOS)",
                subtitle: "Optional third-party share buttons & social embed blocker",
                sourceURL: URL(string: "https://filters.adtidy.org/ios/filters/4_optimized.txt")!,
                category: .popups,
                format: .abpFilterList,
                maxRuleBudget: 16_000,
                isEnabled: false,
                isBuiltInSeed: true
            ),
            FilterSubscription(
                id: "peter-lowe-blocklist",
                title: "Peter Lowe's Ad & Tracking Server List",
                subtitle: "Optional compact host-level ad & tracker domain list",
                sourceURL: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext")!,
                category: .privacy,
                format: .abpFilterList,
                maxRuleBudget: 6_000,
                isEnabled: false,
                isBuiltInSeed: true
            )
        ]
    }

    private func reloadPersistedScriptletsFromDisk() async {
        let scriptletsURL = compiledScriptletsURL
        let cssURL = compiledCSSInjectionsURL
        let procURL = compiledProceduralURL
        let flagsURL = compiledHostFlagsURL
        let popupsURL = compiledPopupRulesURL
        let urlHygieneURL = compiledURLHygieneURL
        let userFileURL = userRulesURL
        struct DiskReloadResult: Sendable {
            let scriptlets: [WebKitRuleCompiler.CompiledScriptletRule]?
            let cssInjections: [WebKitRuleCompiler.CompiledCSSInjectionRule]?
            let proceduralRules: [WebKitRuleCompiler.CompiledProceduralRule]?
            let hostFlags: WebKitRuleCompiler.PersistedHostFlags?
            let popupRules: [WebKitRuleCompiler.CompiledPopupRule]?
            let urlHygiene: WebKitRuleCompiler.PersistedURLHygieneRules?
            let loadedUserText: String
            let userCompiledLineCount: Int
            let userOverlay: UserRuleOverlaySnapshot?
            let snapshot: CompiledRuntimeSnapshot
        }
        let result = await Task.detached(priority: .userInitiated) {
            let decodedScriptlets = (try? Data(contentsOf: scriptletsURL))
                .flatMap { try? JSONDecoder().decode([WebKitRuleCompiler.CompiledScriptletRule].self, from: $0) }
            let decodedCSS = (try? Data(contentsOf: cssURL))
                .flatMap { try? JSONDecoder().decode([WebKitRuleCompiler.CompiledCSSInjectionRule].self, from: $0) }
            let decodedProc = (try? Data(contentsOf: procURL))
                .flatMap { try? JSONDecoder().decode([WebKitRuleCompiler.CompiledProceduralRule].self, from: $0) }
            let decodedFlags = (try? Data(contentsOf: flagsURL))
                .flatMap { try? JSONDecoder().decode(WebKitRuleCompiler.PersistedHostFlags.self, from: $0) }
            let decodedPopups = (try? Data(contentsOf: popupsURL))
                .flatMap { try? JSONDecoder().decode([WebKitRuleCompiler.CompiledPopupRule].self, from: $0) }
            let decodedURLHygiene = (try? Data(contentsOf: urlHygieneURL))
                .flatMap { try? JSONDecoder().decode(WebKitRuleCompiler.PersistedURLHygieneRules.self, from: $0) }
            let loadedUserText = (try? String(contentsOf: userFileURL, encoding: .utf8)) ?? ""
            var userCompiledCount = 0
            let userOverlay: UserRuleOverlaySnapshot? = loadedUserText.isEmpty ? nil : {
                let parsed = WebKitRuleCompiler.parseUserRulesText(loadedUserText)
                userCompiledCount = parsed.compiledLineCount
                let flags = Self.buildPersistedHostFlags(from: parsed.buckets.hostFlagEntries)
                return Self.makeUserOverlaySnapshot(from: parsed.buckets, hostFlags: flags)
            }()
            let snapshot = Self.buildCompiledRuntimeSnapshot(
                communityScriptlets: decodedScriptlets ?? [],
                communityCSSInjections: decodedCSS ?? [],
                communityProceduralRules: decodedProc ?? [],
                communityHostFlags: decodedFlags ?? WebKitRuleCompiler.PersistedHostFlags(),
                communityPopupRules: decodedPopups ?? [],
                communityURLSkipRules: decodedURLHygiene?.urlSkipRules ?? [],
                communityRemoveParamRules: decodedURLHygiene?.removeParamRules ?? [],
                userOverlay: userOverlay ?? .empty
            )
            return DiskReloadResult(
                scriptlets: decodedScriptlets,
                cssInjections: decodedCSS,
                proceduralRules: decodedProc,
                hostFlags: decodedFlags,
                popupRules: decodedPopups,
                urlHygiene: decodedURLHygiene,
                loadedUserText: loadedUserText,
                userCompiledLineCount: userCompiledCount,
                userOverlay: userOverlay,
                snapshot: snapshot
            )
        }.value

        if let decodedScriptlets = result.scriptlets {
            self.communityScriptlets = decodedScriptlets
        }
        if let decodedCSS = result.cssInjections {
            self.communityCSSInjections = decodedCSS
        }
        if let decodedProc = result.proceduralRules {
            self.communityProceduralRules = decodedProc
        }
        if let decodedFlags = result.hostFlags {
            self.communityHostFlags = decodedFlags
        }
        if let decodedPopups = result.popupRules {
            self.communityPopupRules = decodedPopups
        }
        if let decodedURLHygiene = result.urlHygiene {
            self.communityURLSkipRules = decodedURLHygiene.urlSkipRules
            self.communityRemoveParamRules = decodedURLHygiene.removeParamRules
        }
        var canUsePrebuiltSnapshot = (result.scriptlets != nil || self.communityScriptlets.isEmpty)
            && (result.cssInjections != nil || self.communityCSSInjections.isEmpty)
            && (result.proceduralRules != nil || self.communityProceduralRules.isEmpty)
            && (result.hostFlags != nil || (self.communityHostFlags.exact.isEmpty && self.communityHostFlags.wildcards.isEmpty))
            && (result.popupRules != nil || self.communityPopupRules.isEmpty)
            && (result.urlHygiene != nil || (self.communityURLSkipRules.isEmpty && self.communityRemoveParamRules.isEmpty))
        if self.userRulesText.isEmpty && !result.loadedUserText.isEmpty, let userOverlay = result.userOverlay {
            self.userRulesText = result.loadedUserText
            self.userRulesActiveCount = result.userCompiledLineCount
            self.applyUserOverlayState(userOverlay)
            self.userRulesVersion &+= 1
        } else if !self.userRulesText.isEmpty && self.userRulesText != result.loadedUserText {
            canUsePrebuiltSnapshot = false
        }
        if canUsePrebuiltSnapshot {
            self.applyRuntimeSnapshot(result.snapshot)
        } else {
            rebuildMergedArtifacts()
        }
    }

    private func cacheFileURL(for id: String) -> URL {
        let safe = id.replacingOccurrences(of: "/", with: "_")
        return storageDirectory.appendingPathComponent("\(safe).cache", isDirectory: false)
    }

    private func computeStateSignature() -> String {
        var joined = "\(Self.compilerSchemaVersion)|\(stateDefaultsNamespace)|" + subscriptions
            .filter(\.isEnabled)
            .map {
                "\($0.id):\($0.maxRuleBudget):\($0.compiledRuleCount):\($0.etag ?? ""):\($0.lastModified ?? ""):\($0.isTrusted ? 1 : 0)"
            }
            .joined(separator: "|")
        if userHasDFAOverrides {
            joined += "|uov:\(userDFAOverrideHash)"
        }
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func persistSubscriptionsAsync() async {
        let snapshot = subscriptions
        let url = manifestURL
        await Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }.value
    }

    nonisolated private static func loadOrSeedSubscriptions(from manifestURL: URL) -> [FilterSubscription] {
        let seeds = defaultCommunitySubscriptions
        let seedByID = Dictionary(uniqueKeysWithValues: seeds.map { ($0.id, $0) })
        if let data = try? Data(contentsOf: manifestURL),
           var decoded = try? JSONDecoder().decode([FilterSubscription].self, from: data),
           !decoded.isEmpty {
            var didMutate = false
            for idx in decoded.indices {
                if decoded[idx].isBuiltInSeed, let latestSeed = seedByID[decoded[idx].id] {
                    if decoded[idx].maxRuleBudget < latestSeed.maxRuleBudget {
                        decoded[idx].maxRuleBudget = latestSeed.maxRuleBudget
                        didMutate = true
                    }
                }
            }
            let existingIDs = Set(decoded.map(\.id))
            for seed in seeds where !existingIDs.contains(seed.id) {
                decoded.append(seed)
                didMutate = true
            }
            if didMutate {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let updated = try? encoder.encode(decoded) {
                    try? updated.write(to: manifestURL, options: .atomic)
                }
            }
            return decoded
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(seeds) {
            try? data.write(to: manifestURL, options: .atomic)
        }
        return seeds
    }

    nonisolated private static func prepareStorageDirectory(_ dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var mutable = dir
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? mutable.setResourceValues(rv)
    }

    nonisolated private static func encodeChunkPayload(_ object: Any) -> EncodedChunkPayload? {
        autoreleasepool {
            guard let data = try? JSONSerialization.data(withJSONObject: object) else {
                return nil
            }
            if data.count > 65_536,
               let compressed = try? (data as NSData).compressed(using: .lz4) as Data {
                return .lz4(compressed)
            }
            guard let string = String(data: data, encoding: .utf8) else {
                return nil
            }
            return .plain(string)
        }
    }

    nonisolated private static func encodeJSONString(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
