import Foundation

/// Pure, thread-safe (`nonisolated`) compiler translating MV3 Declarative Net Request JSON
/// and Adblock Plus / AdGuard / EasyList filter syntax into WebKit C++ DFA rule dictionaries.
/// Decoupled from `@MainActor` so 50k–150k+ community filter rules parse off the UI thread with zero hitch.
public enum WebKitRuleCompiler {
    public static let maxCompiledScriptletRules = 24_000
    public static let maxScriptletDomains = 2_500
    public static let maxCosmeticDomains = 1_500
    public static let maxCosmeticDomainsPerDFARule = 200
    public static let maxNetworkOptionDomains = 250
    private static let dotCharacterSet = CharacterSet(charactersIn: ".")
    private static let dotAndSpaceCharacterSet = CharacterSet(charactersIn: ". ")
    private static let optionDollarStartCharacterSet = CharacterSet.letters.union(CharacterSet(charactersIn: "~13_"))
    private static let forbiddenWebKitCSSSelectorTokens = [
        ":has-text(", ":contains(", ":-abp-", ":xpath(", ":upward(",
        ":matches-css(", ":matches-css-before(", ":matches-css-after(",
        ":matches-attr(", ":matches-property(", ":matches-path(",
        ":min-text-length(", ":nth-ancestor(", ":others(", ":watch-attr(",
        ":remove(", ":remove-attr(", ":remove-class(", ":style(", "{"
    ]

    public struct HostRuleFlags: Codable, Equatable, Hashable, Sendable {
        public var generichide: Bool
        public var elemhide: Bool
        public var specifichide: Bool

        public init(
            generichide: Bool = false,
            elemhide: Bool = false,
            specifichide: Bool = false
        ) {
            self.generichide = generichide
            self.elemhide = elemhide
            self.specifichide = specifichide
        }

        public mutating func merge(_ other: HostRuleFlags) {
            if other.generichide { generichide = true }
            if other.elemhide { elemhide = true }
            if other.specifichide { specifichide = true }
        }
    }

    public struct HostFlagEntry: Codable, Equatable, Hashable, Sendable {
        public let domain: String
        public let flags: HostRuleFlags
        public let canonicalKey: String

        public init(domain: String, flags: HostRuleFlags, canonicalKey: String) {
            self.domain = domain
            self.flags = flags
            self.canonicalKey = canonicalKey
        }
    }

    public struct PersistedHostFlags: Codable, Equatable, Sendable {
        public var exact: [String: HostRuleFlags]
        public var wildcards: [String: HostRuleFlags]

        public init(exact: [String: HostRuleFlags] = [:], wildcards: [String: HostRuleFlags] = [:]) {
            self.exact = exact
            self.wildcards = wildcards
        }
    }

    public struct CompiledPopupRule: Codable, Equatable, Hashable, Sendable {
        public let isAllow: Bool
        public let urlPattern: String
        public let isRegex: Bool
        public let matchCase: Bool
        public let thirdParty: Bool?
        public let positiveDomains: [String]
        public let excludedDomains: [String]
        public let canonicalKey: String

        public init(
            isAllow: Bool,
            urlPattern: String,
            isRegex: Bool,
            matchCase: Bool,
            thirdParty: Bool?,
            positiveDomains: [String],
            excludedDomains: [String],
            canonicalKey: String
        ) {
            self.isAllow = isAllow
            self.urlPattern = urlPattern
            self.isRegex = isRegex
            self.matchCase = matchCase
            self.thirdParty = thirdParty
            self.positiveDomains = positiveDomains
            self.excludedDomains = excludedDomains
            self.canonicalKey = canonicalKey
        }
    }

    public struct CompiledScriptletRule: Codable, Equatable, Hashable, Sendable {
        public let positiveDomains: [String]
        public let excludedDomains: [String]
        public let primitive: String
        public let args: [String]

        public init(
            positiveDomains: [String],
            excludedDomains: [String],
            primitive: String,
            args: [String]
        ) {
            self.positiveDomains = positiveDomains
            self.excludedDomains = excludedDomains
            self.primitive = primitive
            self.args = args
        }
    }

    public struct ScriptletExceptionRule: Equatable, Hashable, Sendable {
        public let domains: [String]
        public let primitive: String?
        public let args: [String]

        public init(domains: [String], primitive: String?, args: [String]) {
            self.domains = domains
            self.primitive = primitive
            self.args = args
        }
    }

    public struct CompiledCSSInjectionRule: Codable, Equatable, Hashable, Sendable {
        public let positiveDomains: [String]
        public let excludedDomains: [String]
        public let selector: String
        public let declarations: String
        public let isGeneric: Bool

        public init(
            positiveDomains: [String],
            excludedDomains: [String],
            selector: String,
            declarations: String,
            isGeneric: Bool
        ) {
            self.positiveDomains = positiveDomains
            self.excludedDomains = excludedDomains
            self.selector = selector
            self.declarations = declarations
            self.isGeneric = isGeneric
        }
    }

    public struct CSSInjectionExceptionRule: Codable, Equatable, Hashable, Sendable {
        public let domains: [String]
        public let selector: String
        public let declarations: String?

        public init(domains: [String], selector: String, declarations: String? = nil) {
            self.domains = domains
            self.selector = selector
            self.declarations = declarations
        }
    }

    public struct ProceduralStep: Codable, Equatable, Hashable, Sendable {
        public let op: String
        public let arg: String
        public let subSelector: String?

        public init(op: String, arg: String, subSelector: String? = nil) {
            self.op = op
            self.arg = arg
            self.subSelector = subSelector
        }
    }

    public struct ProceduralAction: Codable, Equatable, Hashable, Sendable {
        public let kind: String
        public let value: String?

        public init(kind: String, value: String? = nil) {
            self.kind = kind
            self.value = value
        }
    }

    public struct CompiledProceduralRule: Codable, Equatable, Hashable, Sendable {
        public let positiveDomains: [String]
        public let excludedDomains: [String]
        public let baseSelector: String
        public let steps: [ProceduralStep]
        public let action: ProceduralAction
        public let isGeneric: Bool
        public let rawSelector: String

        public init(
            positiveDomains: [String],
            excludedDomains: [String],
            baseSelector: String,
            steps: [ProceduralStep],
            action: ProceduralAction,
            isGeneric: Bool,
            rawSelector: String = ""
        ) {
            self.positiveDomains = positiveDomains
            self.excludedDomains = excludedDomains
            self.baseSelector = baseSelector
            self.steps = steps
            self.action = action
            self.isGeneric = isGeneric
            self.rawSelector = rawSelector
        }
    }

    public struct ProceduralExceptionRule: Codable, Equatable, Hashable, Sendable {
        public let domains: [String]
        public let rawSelector: String

        public init(domains: [String], rawSelector: String) {
            self.domains = domains
            self.rawSelector = rawSelector
        }
    }

    public struct CompiledRemoveParamRule: Codable, Equatable, Hashable, Sendable {
        public enum ParamMatcher: Codable, Equatable, Hashable, Sendable {
            case all
            case exact(String, caseSensitive: Bool)
            case regex(String, caseInsensitive: Bool)
            case negatedExact(String, caseSensitive: Bool)
            case negatedRegex(String, caseInsensitive: Bool)
        }

        public let isException: Bool
        public let urlPattern: String
        public let isRegexPattern: Bool
        public let matchCase: Bool
        public let anchoredTargetHost: String?
        public let anchoredTargetWildcard: String?
        public let paramMatcher: ParamMatcher
        public let toTLDs: [String]
        public let excludedToDomains: [String]
        public let positiveDomains: [String]
        public let excludedDomains: [String]
        public let thirdParty: Bool?
        public let badfilterKey: String

        public init(
            isException: Bool,
            urlPattern: String,
            isRegexPattern: Bool = false,
            matchCase: Bool = false,
            anchoredTargetHost: String?,
            anchoredTargetWildcard: String?,
            paramMatcher: ParamMatcher,
            toTLDs: [String] = [],
            excludedToDomains: [String] = [],
            positiveDomains: [String],
            excludedDomains: [String],
            thirdParty: Bool?,
            badfilterKey: String
        ) {
            self.isException = isException
            self.urlPattern = urlPattern
            self.isRegexPattern = isRegexPattern
            self.matchCase = matchCase
            self.anchoredTargetHost = anchoredTargetHost
            self.anchoredTargetWildcard = anchoredTargetWildcard
            self.paramMatcher = paramMatcher
            self.toTLDs = toTLDs
            self.excludedToDomains = excludedToDomains
            self.positiveDomains = positiveDomains
            self.excludedDomains = excludedDomains
            self.thirdParty = thirdParty
            self.badfilterKey = badfilterKey
        }
    }

    public struct CompiledURLSkipRule: Codable, Equatable, Hashable, Sendable {
        public enum SkipSpec: Codable, Equatable, Hashable, Sendable {
            case queryParam(String)
            case regexCapture(String)
        }

        public let isException: Bool
        public let urlPattern: String
        public let isRegexPattern: Bool
        public let matchCase: Bool
        public let anchoredTargetHost: String?
        public let anchoredTargetWildcard: String?
        public let skipSpec: SkipSpec
        public let postExtractRegex: String?
        public let postDecodeRegex: String?
        public let decodeURIComponent: Bool
        public let decodeBase64: Bool
        public let decodeHTML: Bool
        public let ensureHTTPS: Bool
        public let toTLDs: [String]
        public let excludedToDomains: [String]
        public let positiveDomains: [String]
        public let excludedDomains: [String]
        public let thirdParty: Bool?
        public let badfilterKey: String

        public init(
            isException: Bool,
            urlPattern: String,
            isRegexPattern: Bool = false,
            matchCase: Bool = false,
            anchoredTargetHost: String?,
            anchoredTargetWildcard: String?,
            skipSpec: SkipSpec,
            postExtractRegex: String? = nil,
            postDecodeRegex: String? = nil,
            decodeURIComponent: Bool,
            decodeBase64: Bool,
            decodeHTML: Bool,
            ensureHTTPS: Bool = false,
            toTLDs: [String],
            excludedToDomains: [String] = [],
            positiveDomains: [String],
            excludedDomains: [String],
            thirdParty: Bool?,
            badfilterKey: String
        ) {
            self.isException = isException
            self.urlPattern = urlPattern
            self.isRegexPattern = isRegexPattern
            self.matchCase = matchCase
            self.anchoredTargetHost = anchoredTargetHost
            self.anchoredTargetWildcard = anchoredTargetWildcard
            self.skipSpec = skipSpec
            self.postExtractRegex = postExtractRegex
            self.postDecodeRegex = postDecodeRegex
            self.decodeURIComponent = decodeURIComponent
            self.decodeBase64 = decodeBase64
            self.decodeHTML = decodeHTML
            self.ensureHTTPS = ensureHTTPS
            self.toTLDs = toTLDs
            self.excludedToDomains = excludedToDomains
            self.positiveDomains = positiveDomains
            self.excludedDomains = excludedDomains
            self.thirdParty = thirdParty
            self.badfilterKey = badfilterKey
        }
    }

    public struct PersistedURLHygieneRules: Codable, Equatable, Sendable {
        public var urlSkipRules: [CompiledURLSkipRule]
        public var removeParamRules: [CompiledRemoveParamRule]

        public init(
            urlSkipRules: [CompiledURLSkipRule] = [],
            removeParamRules: [CompiledRemoveParamRule] = []
        ) {
            self.urlSkipRules = urlSkipRules
            self.removeParamRules = removeParamRules
        }
    }

    public struct CompiledRuleBuckets {
        public var blockAndCosmeticRules: [[String: Any]] = []
        public var allowRules: [[String: Any]] = []
        public var cosmeticAllowRules: [[String: Any]] = []
        public var genericCosmeticAllowRules: [[String: Any]] = []
        public var specificCosmeticAllowRules: [[String: Any]] = []
        public var scopedOrderedDNRGroups: [[[String: Any]]] = []
        /// Flattened compatibility view derived from `scopedOrderedDNRGroups` to avoid storing duplicate rule dicts.
        public var scopedOrderedDNRRules: [[String: Any]] {
            get { scopedOrderedDNRGroups.flatMap { $0 } }
            set { scopedOrderedDNRGroups = newValue.isEmpty ? [] : [newValue] }
        }
        public var scriptletRules: [CompiledScriptletRule] = []
        public var scriptletExceptions: [ScriptletExceptionRule] = []
        public var cssInjectionRules: [CompiledCSSInjectionRule] = []
        public var cssInjectionExceptions: [CSSInjectionExceptionRule] = []
        public var proceduralRules: [CompiledProceduralRule] = []
        public var proceduralExceptions: [ProceduralExceptionRule] = []
        public var blockAndCosmeticBadfilterKeys: [Int: String] = [:]
        public var allowRuleBadfilterKeys: [Int: String] = [:]
        public var cosmeticAllowBadfilterKeys: [Int: String] = [:]
        public var genericCosmeticAllowBadfilterKeys: [Int: String] = [:]
        public var specificCosmeticAllowBadfilterKeys: [Int: String] = [:]
        public var scopedOrderedDNRGroupBadfilterKeys: [Int: String] = [:]
        public var scriptletBadfilterKeys: [Int: String] = [:]
        public var badfilterKeys: Set<String> = []
        public var globalCosmeticExclusions: Set<String> = []
        public var domainCosmeticExceptions: [String: [String]] = [:]
        public var hostFlagEntries: [HostFlagEntry] = []
        public var popupRules: [CompiledPopupRule] = []
        public var removeParamRules: [CompiledRemoveParamRule] = []
        public var urlSkipRules: [CompiledURLSkipRule] = []

        public init(
            blockAndCosmeticRules: [[String: Any]] = [],
            allowRules: [[String: Any]] = [],
            cosmeticAllowRules: [[String: Any]] = [],
            genericCosmeticAllowRules: [[String: Any]] = [],
            specificCosmeticAllowRules: [[String: Any]] = [],
            scopedOrderedDNRRules: [[String: Any]] = [],
            scopedOrderedDNRGroups: [[[String: Any]]] = [],
            scriptletRules: [CompiledScriptletRule] = [],
            scriptletExceptions: [ScriptletExceptionRule] = [],
            cssInjectionRules: [CompiledCSSInjectionRule] = [],
            cssInjectionExceptions: [CSSInjectionExceptionRule] = [],
            proceduralRules: [CompiledProceduralRule] = [],
            proceduralExceptions: [ProceduralExceptionRule] = [],
            blockAndCosmeticBadfilterKeys: [Int: String] = [:],
            allowRuleBadfilterKeys: [Int: String] = [:],
            cosmeticAllowBadfilterKeys: [Int: String] = [:],
            genericCosmeticAllowBadfilterKeys: [Int: String] = [:],
            specificCosmeticAllowBadfilterKeys: [Int: String] = [:],
            scopedOrderedDNRGroupBadfilterKeys: [Int: String] = [:],
            scriptletBadfilterKeys: [Int: String] = [:],
            badfilterKeys: Set<String> = [],
            globalCosmeticExclusions: Set<String> = [],
            domainCosmeticExceptions: [String: [String]] = [:],
            hostFlagEntries: [HostFlagEntry] = [],
            popupRules: [CompiledPopupRule] = [],
            removeParamRules: [CompiledRemoveParamRule] = [],
            urlSkipRules: [CompiledURLSkipRule] = []
        ) {
            self.blockAndCosmeticRules = blockAndCosmeticRules
            self.allowRules = allowRules
            self.cosmeticAllowRules = cosmeticAllowRules
            self.genericCosmeticAllowRules = genericCosmeticAllowRules
            self.specificCosmeticAllowRules = specificCosmeticAllowRules
            if !scopedOrderedDNRGroups.isEmpty {
                self.scopedOrderedDNRGroups = scopedOrderedDNRGroups
            } else if !scopedOrderedDNRRules.isEmpty {
                self.scopedOrderedDNRGroups = [scopedOrderedDNRRules]
            } else {
                self.scopedOrderedDNRGroups = []
            }
            self.scriptletRules = scriptletRules
            self.scriptletExceptions = scriptletExceptions
            self.cssInjectionRules = cssInjectionRules
            self.cssInjectionExceptions = cssInjectionExceptions
            self.proceduralRules = proceduralRules
            self.proceduralExceptions = proceduralExceptions
            self.blockAndCosmeticBadfilterKeys = blockAndCosmeticBadfilterKeys
            self.allowRuleBadfilterKeys = allowRuleBadfilterKeys
            self.cosmeticAllowBadfilterKeys = cosmeticAllowBadfilterKeys
            self.genericCosmeticAllowBadfilterKeys = genericCosmeticAllowBadfilterKeys
            self.specificCosmeticAllowBadfilterKeys = specificCosmeticAllowBadfilterKeys
            self.scopedOrderedDNRGroupBadfilterKeys = scopedOrderedDNRGroupBadfilterKeys
            self.scriptletBadfilterKeys = scriptletBadfilterKeys
            self.badfilterKeys = badfilterKeys
            self.globalCosmeticExclusions = globalCosmeticExclusions
            self.domainCosmeticExceptions = domainCosmeticExceptions
            self.hostFlagEntries = hostFlagEntries
            self.popupRules = popupRules
            self.removeParamRules = removeParamRules
            self.urlSkipRules = urlSkipRules
        }

        public var totalCount: Int {
            blockAndCosmeticRules.count
                + allowRules.count
                + scopedOrderedDNRGroups.reduce(0) { $0 + $1.count }
                + scriptletRules.count
        }
    }

    // MARK: - 1. MV3 Declarative Net Request JSON Translator

    public static func parseDNRJSONToBuckets(_ jsonData: Data, maxRules: Int = 14_000) -> CompiledRuleBuckets {
        guard let rawArray = try? JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]] else {
            return CompiledRuleBuckets()
        }

        var buckets = CompiledRuleBuckets()
        var scopedDNRRuleCount = 0

        for item in rawArray {
            let currentRuleCount = buckets.blockAndCosmeticRules.count
                + buckets.allowRules.count
                + scopedDNRRuleCount
                + buckets.scriptletRules.count
            if currentRuleCount >= maxRules { break }
            guard let action = item["action"] as? [String: Any],
                  let actionType = action["type"] as? String,
                  (actionType == "block" || actionType == "allow" || actionType == "allowAllRequests"),
                  let condition = item["condition"] as? [String: Any] else {
                continue
            }

            let initDomains = condition["initiatorDomains"] as? [String]
            let exclDomains = condition["excludedInitiatorDomains"] as? [String]
            if let initDomains, initDomains.count > maxNetworkOptionDomains { continue }
            if let exclDomains, exclDomains.count > maxNetworkOptionDomains { continue }

            let isBlock = (actionType == "block")
            let isAllow = !isBlock
            var candidatePatterns: [String] = []
            var isOmittedURLScopedRule = false
            if let urlFilter = condition["urlFilter"] as? String {
                if let dfa = convertDNRURLFilterToWebKitDFA(urlFilter, isAllow: isAllow) {
                    candidatePatterns.append(dfa)
                }
            } else if let reqDomains = condition["requestDomains"] as? [String],
                      !reqDomains.isEmpty,
                      (reqDomains.count <= 25 || (initDomains?.count ?? 0) <= 40),
                      reqDomains.count <= 2_000 {
                for dom in reqDomains {
                    if let dfa = convertDomainToWebKitDFA(dom) {
                        candidatePatterns.append(dfa)
                    }
                }
            } else if isBlock,
                      let initDomains, !initDomains.isEmpty,
                      (exclDomains == nil || exclDomains?.isEmpty == true) {
                isOmittedURLScopedRule = true
                candidatePatterns.append("^https?://")
            }

            guard !candidatePatterns.isEmpty else { continue }

            var baseTrigger: [String: Any] = [:]
            if let isCase = condition["isUrlFilterCaseSensitive"] as? Bool, isCase {
                baseTrigger["url-filter-is-case-sensitive"] = true
            }
            if let domainType = condition["domainType"] as? String {
                if domainType == "thirdParty" {
                    baseTrigger["load-type"] = ["third-party"]
                } else if domainType == "firstParty" {
                    baseTrigger["load-type"] = ["first-party"]
                }
            }
            let resTypes = condition["resourceTypes"] as? [String]
            if let resTypes {
                let mapped = mapDNRResourceTypes(resTypes)
                if !mapped.isEmpty {
                    baseTrigger["resource-type"] = mapped
                }
            }

            if let initDomains, !initDomains.isEmpty {
                let ascii = initDomains.compactMap(sanitizeDomainWildcard)
                guard !ascii.isEmpty else { continue }
                baseTrigger["if-domain"] = ascii
            } else if let exclDomains, !exclDomains.isEmpty {
                let ascii = exclDomains.compactMap(sanitizeDomainWildcard)
                guard !ascii.isEmpty else { continue }
                baseTrigger["unless-domain"] = ascii
            }

            let scopedTriggers = expandFrameLoadContextTriggers(from: baseTrigger, rawResourceTypes: resTypes)

            if isOmittedURLScopedRule,
               let excludedReq = condition["excludedRequestDomains"] as? [String],
               !excludedReq.isEmpty,
               let asciiInit = baseTrigger["if-domain"] as? [String],
               !asciiInit.isEmpty {
                var group: [[String: Any]] = []
                group.reserveCapacity(scopedTriggers.count * (1 + excludedReq.count))
                for trigTemplate in scopedTriggers {
                    var blockTrig = trigTemplate
                    blockTrig["url-filter"] = "^https?://"
                    group.append(["trigger": blockTrig, "action": ["type": "block"]])
                }
                for dom in excludedReq {
                    guard let allowDFA = convertDomainToWebKitDFA(dom) else { continue }
                    for trigTemplate in scopedTriggers {
                        var allowTrig: [String: Any] = [
                            "url-filter": allowDFA,
                            "if-domain": asciiInit
                        ]
                        if let resTypes = trigTemplate["resource-type"] {
                            allowTrig["resource-type"] = resTypes
                        }
                        if let loadContext = trigTemplate["load-context"] {
                            allowTrig["load-context"] = loadContext
                        }
                        if let loadType = trigTemplate["load-type"] {
                            allowTrig["load-type"] = loadType
                        }
                        if let caseSensitive = trigTemplate["url-filter-is-case-sensitive"] {
                            allowTrig["url-filter-is-case-sensitive"] = caseSensitive
                        }
                        group.append([
                            "trigger": allowTrig,
                            "action": ["type": "ignore-previous-rules"]
                        ])
                    }
                }
                let countBeforeGroup = buckets.blockAndCosmeticRules.count
                    + buckets.allowRules.count
                    + scopedDNRRuleCount
                    + buckets.scriptletRules.count
                if countBeforeGroup < maxRules, !group.isEmpty {
                    buckets.scopedOrderedDNRGroups.append(group)
                    scopedDNRRuleCount += group.count
                }
                continue
            }

            let wkAction: [String: Any] = ["type": isBlock ? "block" : "ignore-previous-rules"]
            let isCosmeticAllow = actionType == "allowAllRequests"
                || (actionType == "allow" && (resTypes?.contains("main_frame") == true))

            outerPatternLoop: for pattern in candidatePatterns {
                for trigTemplate in scopedTriggers {
                    let countNow = buckets.blockAndCosmeticRules.count
                        + buckets.allowRules.count
                        + scopedDNRRuleCount
                        + buckets.scriptletRules.count
                    if countNow >= maxRules { break outerPatternLoop }
                    var trigger = trigTemplate
                    trigger["url-filter"] = pattern
                    let rule: [String: Any] = ["trigger": trigger, "action": wkAction]
                    if isBlock {
                        buckets.blockAndCosmeticRules.append(rule)
                    } else {
                        buckets.allowRules.append(rule)
                        if isCosmeticAllow {
                            buckets.cosmeticAllowRules.append(rule)
                            buckets.genericCosmeticAllowRules.append(rule)
                            buckets.specificCosmeticAllowRules.append(rule)
                        }
                    }
                }
            }
        }

        return buckets
    }

    // MARK: - 2. Adblock Plus / AdGuard iOS / EasyList Syntax Compiler

    public static func parseABPFilterTextToBuckets(
        _ text: String,
        maxRules: Int = 24_000,
        allowTrustedScriptlets: Bool = true
    ) -> CompiledRuleBuckets {
        parseABPFilterTextInternal(
            text,
            maxRules: maxRules,
            allowTrustedScriptlets: allowTrustedScriptlets,
            trackDiagnostics: false
        ).buckets
    }

    public static func parseUserRulesText(
        _ text: String,
        maxRules: Int = 5_000
    ) -> (buckets: CompiledRuleBuckets, totalNonCommentLines: Int, compiledLineCount: Int, unsupportedLines: [String]) {
        parseABPFilterTextInternal(
            text,
            maxRules: maxRules,
            allowTrustedScriptlets: true,
            trackDiagnostics: true
        )
    }

    private static func parseABPFilterTextInternal(
        _ text: String,
        maxRules: Int,
        allowTrustedScriptlets: Bool,
        trackDiagnostics: Bool
    ) -> (buckets: CompiledRuleBuckets, totalNonCommentLines: Int, compiledLineCount: Int, unsupportedLines: [String]) {
        var buckets = CompiledRuleBuckets()
        var globalCosmeticSelectors: [String] = []
        var excludedGlobalSelectors: Set<String> = []
        var seenGlobalSelectors: Set<String> = []
        var domainCosmeticExceptions: [String: [String]] = [:]
        var domainCosmeticExceptionSeen: [String: Set<String>] = [:]
        var domainCosmeticOrder: [String] = []
        var domainCosmeticTriggers: [String: [String: Any]] = [:]
        var domainCosmeticSelectors: [String: [String]] = [:]
        var domainCosmeticSeen: [String: Set<String>] = [:]
        var rawScriptletRules: [CompiledScriptletRule] = []
        var rawScriptletBadfilterKeys: [String?] = []
        var scriptletExceptions: [ScriptletExceptionRule] = []
        var rawCSSInjectionRules: [CompiledCSSInjectionRule] = []
        var cssInjectionExceptions: [CSSInjectionExceptionRule] = []
        var rawProceduralRules: [CompiledProceduralRule] = []
        var proceduralExceptions: [ProceduralExceptionRule] = []
        var networkBlockCount = 0
        var totalNonCommentLines = 0
        var compiledLineCount = 0
        var unsupportedLines: [String] = []

        @inline(__always)
        func markLineResult(_ line: String, compiled: Bool) {
            guard trackDiagnostics else { return }
            totalNonCommentLines += 1
            if compiled {
                compiledLineCount += 1
            } else {
                unsupportedLines.append(line)
            }
        }

        var lineCursor = text.startIndex
        while lineCursor < text.endIndex {
            let lineEnd = text[lineCursor...].firstIndex(where: \.isNewline) ?? text.endIndex
            let rawLine = text[lineCursor..<lineEnd]
            lineCursor = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
            if rawLine.isEmpty { continue }

            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") {
                continue
            }

            if line.contains("#@#+js(") || line.contains("#@%#") {
                if let scriptletExc = parseScriptletExceptionLine(line) {
                    scriptletExceptions.append(scriptletExc)
                    markLineResult(line, compiled: true)
                } else {
                    markLineResult(line, compiled: false)
                }
                continue
            }

            if let cssExcRange = line.range(of: "#@$#") {
                let domPart = String(line[..<cssExcRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let body = String(line[cssExcRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if let exc = parseCSSInjectionException(domainPart: domPart, body: body) {
                    cssInjectionExceptions.append(exc)
                    markLineResult(line, compiled: true)
                } else {
                    markLineResult(line, compiled: false)
                }
                continue
            }

            if let procExcRange = line.range(of: "#@?#") {
                let domPart = String(line[..<procExcRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let body = String(line[procExcRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let excList = parseProceduralExceptions(domainPart: domPart, body: body)
                if !excList.isEmpty {
                    proceduralExceptions.append(contentsOf: excList)
                    markLineResult(line, compiled: true)
                } else {
                    markLineResult(line, compiled: false)
                }
                continue
            }

            if let excRange = line.range(of: "#@#") {
                let prefix = String(line[..<excRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let sel = String(line[excRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !sel.isEmpty, !sel.hasPrefix("+js(") {
                    if prefix.isEmpty || prefix == "*" {
                        excludedGlobalSelectors.insert(sel)
                        markLineResult(line, compiled: true)
                    } else {
                        let tokens = prefix.split(separator: ",").map {
                            String($0).trimmingCharacters(in: .whitespaces)
                        }.filter { !$0.isEmpty && !$0.hasPrefix("~") }
                        var addedAny = false
                        for tok in tokens {
                            guard let cleanDom = sanitizeConcreteOrWildcardDomain(tok) else { continue }
                            if domainCosmeticExceptionSeen[sel, default: []].insert(cleanDom).inserted {
                                domainCosmeticExceptions[sel, default: []].append(cleanDom)
                            }
                            addedAny = true
                        }
                        markLineResult(line, compiled: addedAny)
                    }
                } else {
                    markLineResult(line, compiled: false)
                }
                continue
            }

            if line.contains("##+js(") || line.contains("#%#") {
                if rawScriptletRules.count < Self.maxCompiledScriptletRules,
                   let compiledScriptlet = parseScriptletInjectionLine(line, allowTrusted: allowTrustedScriptlets) {
                    rawScriptletRules.append(compiledScriptlet)
                    rawScriptletBadfilterKeys.append(nil)
                    markLineResult(line, compiled: true)
                } else {
                    markLineResult(line, compiled: false)
                }
                continue
            }

            if let extCSSRange = line.range(of: "#$?#") ?? line.range(of: "#$#") {
                let domPart = String(line[..<extCSSRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let body = String(line[extCSSRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let handled = parseExtendedCSSInjectionLine(
                    domainPart: domPart,
                    body: body,
                    cssOut: &rawCSSInjectionRules,
                    proceduralOut: &rawProceduralRules
                )
                markLineResult(line, compiled: handled)
                continue
            }

            if let procRange = line.range(of: "#?#") {
                let domPart = String(line[..<procRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let body = String(line[procRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let parsedProcs = parseProceduralRules(domainPart: domPart, selectorBody: body, explicitStyleDecls: nil)
                if !parsedProcs.isEmpty {
                    rawProceduralRules.append(contentsOf: parsedProcs)
                    markLineResult(line, compiled: true)
                } else {
                    markLineResult(line, compiled: false)
                }
                continue
            }

            if line.contains("##^") {
                markLineResult(line, compiled: false)
                continue
            }

            if let cosmeticRange = line.range(of: "##") {
                let domainPart = String(line[..<cosmeticRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let selector = String(line[cosmeticRange.upperBound...]).trimmingCharacters(in: .whitespaces)

                if !isValidWebKitCSSSelector(selector) {
                    // Reject unscoped global `:has(...)` (unless it also contains procedural steps/actions).
                    if domainPart.isEmpty && selector.lowercased().contains(":has(") && !containsProceduralToken(selector) {
                        markLineResult(line, compiled: false)
                        continue
                    }
                    let parsedProcs = parseProceduralRules(domainPart: domainPart, selectorBody: selector, explicitStyleDecls: nil)
                    if !parsedProcs.isEmpty {
                        rawProceduralRules.append(contentsOf: parsedProcs)
                        markLineResult(line, compiled: true)
                    } else {
                        markLineResult(line, compiled: false)
                    }
                    continue
                }

                if domainPart.isEmpty {
                    // Reject unscoped global `:has(...)` selectors so WebKit never evaluates relational
                    // pseudo-classes across every DOM node on every page; domain-scoped `:has(...)` stays enabled.
                    guard !selector.lowercased().contains(":has(") else {
                        markLineResult(line, compiled: false)
                        continue
                    }
                    if seenGlobalSelectors.insert(selector).inserted {
                        globalCosmeticSelectors.append(selector)
                    }
                    markLineResult(line, compiled: true)
                } else {
                    let tokens = domainPart.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    guard !tokens.isEmpty, tokens.count <= Self.maxCosmeticDomains else {
                        markLineResult(line, compiled: false)
                        continue
                    }
                    let allNegated = tokens.allSatisfy { $0.hasPrefix("~") }
                    let allPositive = tokens.allSatisfy { !$0.hasPrefix("~") }

                    if allPositive {
                        // Preserve concrete sibling domains in WebKit DFA and route `.*` tokens to CSS injection.
                        let concreteDomains = tokens.compactMap(sanitizeDomainWildcard)
                        let wildcardTLDs = tokens.compactMap { tok -> String? in
                            guard let clean = sanitizeConcreteOrWildcardDomain(tok), clean.hasSuffix(".*") else { return nil }
                            return clean
                        }
                        var emittedAny = false
                        if !concreteDomains.isEmpty {
                            let sortedDomains = Array(Set(concreteDomains)).sorted()
                            var start = 0
                            while start < sortedDomains.count {
                                let end = min(start + Self.maxCosmeticDomainsPerDFARule, sortedDomains.count)
                                let slice = Array(sortedDomains[start..<end])
                                let groupKey = "if:" + slice.joined(separator: ",")
                                if domainCosmeticTriggers[groupKey] == nil {
                                    domainCosmeticOrder.append(groupKey)
                                    domainCosmeticTriggers[groupKey] = [
                                        "url-filter": "^https?://",
                                        "if-domain": slice
                                    ]
                                }
                                if domainCosmeticSeen[groupKey, default: []].insert(selector).inserted {
                                    domainCosmeticSelectors[groupKey, default: []].append(selector)
                                }
                                start = end
                            }
                            emittedAny = true
                        }
                        if !wildcardTLDs.isEmpty {
                            rawCSSInjectionRules.append(
                                CompiledCSSInjectionRule(
                                    positiveDomains: Array(Set(wildcardTLDs)).sorted(),
                                    excludedDomains: [],
                                    selector: selector,
                                    declarations: "display: none !important;",
                                    isGeneric: false
                                )
                            )
                            emittedAny = true
                        }
                        markLineResult(line, compiled: emittedAny)
                    } else if allNegated {
                        let concreteNegs = tokens.compactMap { sanitizeDomainWildcard(String($0.dropFirst())) }
                        if concreteNegs.count == tokens.count {
                            let sortedDomains = Array(Set(concreteNegs)).sorted()
                            let groupKey = "unless:" + sortedDomains.joined(separator: ",")
                            if domainCosmeticTriggers[groupKey] == nil {
                                domainCosmeticOrder.append(groupKey)
                                domainCosmeticTriggers[groupKey] = [
                                    "url-filter": "^https?://",
                                    "unless-domain": sortedDomains
                                ]
                            }
                            if domainCosmeticSeen[groupKey, default: []].insert(selector).inserted {
                                domainCosmeticSelectors[groupKey, default: []].append(selector)
                            }
                            markLineResult(line, compiled: true)
                        } else {
                            let runtimeNegs = tokens.compactMap { sanitizeConcreteOrWildcardDomain(String($0.dropFirst())) }
                            if runtimeNegs.count == tokens.count {
                                rawCSSInjectionRules.append(
                                    CompiledCSSInjectionRule(
                                        positiveDomains: [],
                                        excludedDomains: Array(Set(runtimeNegs)).sorted(),
                                        selector: selector,
                                        declarations: "display: none !important;",
                                        isGeneric: true
                                    )
                                )
                                markLineResult(line, compiled: true)
                            } else {
                                markLineResult(line, compiled: false)
                            }
                        }
                    } else {
                        // Mixed positive + negated domains routed cleanly to per-host CSS injection.
                        let (posRuntime, negRuntime) = parseRuntimeDomains(domainPart)
                        if !posRuntime.isEmpty {
                            rawCSSInjectionRules.append(
                                CompiledCSSInjectionRule(
                                    positiveDomains: posRuntime,
                                    excludedDomains: negRuntime,
                                    selector: selector,
                                    declarations: "display: none !important;",
                                    isGeneric: false
                                )
                            )
                            markLineResult(line, compiled: true)
                        } else {
                            markLineResult(line, compiled: false)
                        }
                    }
                }
                continue
            }

            var working = line
            var isAllow = false
            if working.hasPrefix("@@") {
                isAllow = true
                working.removeFirst(2)
            }

            var patternPart = working
            var optionsPart: String?
            if let dollarIdx = findOptionDollarDelimiter(in: working) {
                patternPart = String(working[..<dollarIdx])
                optionsPart = String(working[working.index(after: dollarIdx)...])
            }

            let canonKey = canonicalNetworkRuleKey(pattern: patternPart, isAllow: isAllow, options: optionsPart)

            if let opts = optionsPart, hasOptionToken("badfilter", in: opts) {
                buckets.badfilterKeys.insert(canonKey)
                markLineResult(line, compiled: true)
                continue
            }

            if isAllow, let opts = optionsPart, let flagParse = parseHostFlagOptions(opts) {
                var addedFlag = false
                if !flagParse.isSubdocumentOnly {
                    var flagTargets: [String] = []
                    if patternPart.isEmpty || patternPart == "*" {
                        flagTargets = flagParse.positiveDomains
                    } else if let wholeHost = extractWholeHostFromABPPattern(patternPart) {
                        flagTargets = [wholeHost]
                    }
                    for dom in flagTargets {
                        buckets.hostFlagEntries.append(
                            HostFlagEntry(domain: dom, flags: flagParse.flags, canonicalKey: canonKey)
                        )
                        addedFlag = true
                    }
                }
                if (flagParse.hasDocument || flagParse.flags.elemhide || flagParse.flags.specifichide),
                   !flagParse.isSubdocumentOnly,
                   let dfaPat = (patternPart.isEmpty || patternPart == "*") ? "^https?://" : convertDNRURLFilterToWebKitDFA(patternPart, isAllow: true) {
                    var trig: [String: Any] = ["url-filter": dfaPat, "resource-type": ["document"]]
                    let concreteInit = flagParse.positiveDomains.compactMap(sanitizeDomainWildcard)
                    if !concreteInit.isEmpty {
                        trig["if-domain"] = concreteInit
                    }
                    if flagParse.positiveDomains.isEmpty || !concreteInit.isEmpty {
                        let docAllowRule: [String: Any] = [
                            "trigger": trig,
                            "action": ["type": "ignore-previous-rules"]
                        ]
                        if flagParse.hasDocument {
                            let allowIdx = buckets.allowRules.count
                            buckets.allowRules.append(docAllowRule)
                            buckets.allowRuleBadfilterKeys[allowIdx] = canonKey
                        }
                        if flagParse.hasDocument || flagParse.flags.elemhide {
                            let gIdx = buckets.genericCosmeticAllowRules.count
                            buckets.genericCosmeticAllowRules.append(docAllowRule)
                            buckets.genericCosmeticAllowBadfilterKeys[gIdx] = canonKey

                            let sIdx = buckets.specificCosmeticAllowRules.count
                            buckets.specificCosmeticAllowRules.append(docAllowRule)
                            buckets.specificCosmeticAllowBadfilterKeys[sIdx] = canonKey

                            let cIdx = buckets.cosmeticAllowRules.count
                            buckets.cosmeticAllowRules.append(docAllowRule)
                            buckets.cosmeticAllowBadfilterKeys[cIdx] = canonKey
                        } else if flagParse.flags.specifichide {
                            let sIdx = buckets.specificCosmeticAllowRules.count
                            buckets.specificCosmeticAllowRules.append(docAllowRule)
                            buckets.specificCosmeticAllowBadfilterKeys[sIdx] = canonKey

                            let cIdx = buckets.cosmeticAllowRules.count
                            buckets.cosmeticAllowRules.append(docAllowRule)
                            buckets.cosmeticAllowBadfilterKeys[cIdx] = canonKey
                        }
                        addedFlag = true
                    }
                }
                markLineResult(line, compiled: addedFlag)
                continue
            }

            let isRegexPattern = patternPart.hasPrefix("/") && patternPart.hasSuffix("/") && patternPart.count > 2

            if let opts = optionsPart {
                let optionTokens = splitABPOptionTokens(opts)
                if hasAnyOptionKey(["urlskip", "removeparam"], in: optionTokens) {
                    let hygieneOutcome = parseURLHygieneRule(
                        patternPart: patternPart,
                        isRegexPattern: isRegexPattern,
                        isAllow: isAllow,
                        optionTokens: optionTokens,
                        canonKey: canonKey
                    )
                    if let skipRule = hygieneOutcome.urlSkipRule {
                        buckets.urlSkipRules.append(skipRule)
                        markLineResult(line, compiled: true)
                    } else if let rpRule = hygieneOutcome.removeParamRule {
                        buckets.removeParamRules.append(rpRule)
                        markLineResult(line, compiled: true)
                    } else {
                        markLineResult(line, compiled: false)
                    }
                    continue
                }

                if hasAnyOptionKey(["redirect", "redirect-rule"], in: optionTokens) {
                    let handled = handleRedirectRule(
                        patternPart: patternPart,
                        isRegexPattern: isRegexPattern,
                        isAllow: isAllow,
                        rawOptions: opts,
                        optionTokens: optionTokens,
                        canonKey: canonKey,
                        maxRules: maxRules,
                        networkBlockCount: &networkBlockCount,
                        buckets: &buckets,
                        rawScriptletRules: &rawScriptletRules,
                        rawScriptletBadfilterKeys: &rawScriptletBadfilterKeys,
                        scriptletExceptions: &scriptletExceptions
                    )
                    markLineResult(line, compiled: handled)
                    continue
                }
            }

            var parsedOpts = ParsedABPOptions()
            if let opts = optionsPart {
                guard applyABPOptions(opts, isAllow: isAllow, into: &parsedOpts) else {
                    markLineResult(line, compiled: false)
                    continue
                }
            }

            if !parsedOpts.denyallowDomains.isEmpty {
                guard !isAllow, !isRegexPattern, networkBlockCount < maxRules else {
                    markLineResult(line, compiled: false)
                    continue
                }
                guard let ifDomains = parsedOpts.trigger["if-domain"] as? [String], !ifDomains.isEmpty else {
                    markLineResult(line, compiled: false)
                    continue
                }
                var blockTrigger = parsedOpts.trigger
                let dfaPattern: String?
                if patternPart.isEmpty || patternPart == "*" {
                    dfaPattern = "^https?://"
                } else {
                    dfaPattern = convertDNRURLFilterToWebKitDFA(patternPart, isAllow: false)
                }
                guard let validDFA = dfaPattern else {
                    markLineResult(line, compiled: false)
                    continue
                }
                blockTrigger["url-filter"] = validDFA

                var group: [[String: Any]] = [[
                    "trigger": blockTrigger,
                    "action": ["type": "block"]
                ]]
                for allowHost in parsedOpts.denyallowDomains {
                    guard let allowDFA = convertDomainToWebKitDFA(allowHost) else { continue }
                    var allowTrigger: [String: Any] = [
                        "url-filter": allowDFA,
                        "if-domain": ifDomains
                    ]
                    if let resTypes = blockTrigger["resource-type"] {
                        allowTrigger["resource-type"] = resTypes
                    }
                    if let loadType = blockTrigger["load-type"] {
                        allowTrigger["load-type"] = loadType
                    }
                    if let caseSensitive = blockTrigger["url-filter-is-case-sensitive"] {
                        allowTrigger["url-filter-is-case-sensitive"] = caseSensitive
                    }
                    group.append([
                        "trigger": allowTrigger,
                        "action": ["type": "ignore-previous-rules"]
                    ])
                }
                guard group.count > 1 else {
                    markLineResult(line, compiled: false)
                    continue
                }
                let groupIdx = buckets.scopedOrderedDNRGroups.count
                buckets.scopedOrderedDNRGroups.append(group)
                buckets.scopedOrderedDNRGroupBadfilterKeys[groupIdx] = canonKey
                networkBlockCount += 1
                markLineResult(line, compiled: true)
                continue
            }

            if parsedOpts.isPopup && !parsedOpts.hasExcludedPopup {
                let popupRule = CompiledPopupRule(
                    isAllow: isAllow,
                    urlPattern: patternPart,
                    isRegex: isRegexPattern,
                    matchCase: parsedOpts.matchCase,
                    thirdParty: parsedOpts.thirdParty,
                    positiveDomains: parsedOpts.rawPositiveDomains,
                    excludedDomains: parsedOpts.rawExcludedDomains,
                    canonicalKey: canonKey
                )
                buckets.popupRules.append(popupRule)

                // Omit `.*`-tainted or regex `$popup` rules from WebKit DFA so `evaluatePopup` enforces
                // allow > block precedence without WebKit pre-canceling `@@...$popup,domain=foo.*`.
                let patternHasDotStar = patternPart.contains(".*")
                if !isRegexPattern && !parsedOpts.hasWildcardTLDInOptions && !patternHasDotStar {
                    if isAllow || networkBlockCount < maxRules {
                        var trigger = parsedOpts.trigger
                        let dfaPattern: String?
                        if patternPart.isEmpty || patternPart == "*" || patternPart == "||*" || patternPart == "||" {
                            dfaPattern = "^https?://"
                        } else {
                            dfaPattern = convertDNRURLFilterToWebKitDFA(patternPart, isAllow: isAllow)
                        }
                        if let validDFA = dfaPattern {
                            trigger["url-filter"] = validDFA
                            let rule: [String: Any] = [
                                "trigger": trigger,
                                "action": ["type": isAllow ? "ignore-previous-rules" : "block"]
                            ]
                            if isAllow {
                                let idx = buckets.allowRules.count
                                buckets.allowRules.append(rule)
                                buckets.allowRuleBadfilterKeys[idx] = canonKey
                            } else {
                                let idx = buckets.blockAndCosmeticRules.count
                                buckets.blockAndCosmeticRules.append(rule)
                                buckets.blockAndCosmeticBadfilterKeys[idx] = canonKey
                                networkBlockCount += 1
                            }
                        }
                    }
                }
                markLineResult(line, compiled: true)
                continue
            }

            if isRegexPattern {
                markLineResult(line, compiled: false)
                continue
            }

            if !isAllow && networkBlockCount >= maxRules {
                markLineResult(line, compiled: false)
                continue
            }

            var trigger = parsedOpts.trigger
            let dfaPattern: String?
            if (patternPart.isEmpty || patternPart == "*"), trigger["resource-type"] != nil || trigger["if-domain"] != nil {
                dfaPattern = "^https?://"
            } else {
                dfaPattern = convertDNRURLFilterToWebKitDFA(patternPart, isAllow: isAllow)
            }

            guard let validDFA = dfaPattern else {
                markLineResult(line, compiled: false)
                continue
            }
            trigger["url-filter"] = validDFA

            let rule: [String: Any] = [
                "trigger": trigger,
                "action": ["type": isAllow ? "ignore-previous-rules" : "block"]
            ]

            if isAllow {
                let isCosmeticOnlyHostFlag = (parsedOpts.hostFlags.generichide || parsedOpts.hostFlags.elemhide || parsedOpts.hostFlags.specifichide)
                    && !parsedOpts.hasDocument && !parsedOpts.hasAll && !parsedOpts.hasOtherNetworkTypes
                if !isCosmeticOnlyHostFlag {
                    let idx = buckets.allowRules.count
                    buckets.allowRules.append(rule)
                    buckets.allowRuleBadfilterKeys[idx] = canonKey
                }
                if parsedOpts.isGenericCosmeticAllowEligible {
                    let gIdx = buckets.genericCosmeticAllowRules.count
                    buckets.genericCosmeticAllowRules.append(rule)
                    buckets.genericCosmeticAllowBadfilterKeys[gIdx] = canonKey
                }
                if parsedOpts.isSpecificCosmeticAllowEligible {
                    let sIdx = buckets.specificCosmeticAllowRules.count
                    buckets.specificCosmeticAllowRules.append(rule)
                    buckets.specificCosmeticAllowBadfilterKeys[sIdx] = canonKey
                }
                if parsedOpts.isCosmeticAllowEligible {
                    let cIdx = buckets.cosmeticAllowRules.count
                    buckets.cosmeticAllowRules.append(rule)
                    buckets.cosmeticAllowBadfilterKeys[cIdx] = canonKey
                }
                if (parsedOpts.hasDocument || parsedOpts.hasAll || parsedOpts.hostFlags.generichide || parsedOpts.hostFlags.elemhide || parsedOpts.hostFlags.specifichide),
                   !parsedOpts.hasSubdocumentOnly,
                   parsedOpts.thirdParty == nil,
                   parsedOpts.rawPositiveDomains.isEmpty,
                   parsedOpts.rawExcludedDomains.isEmpty,
                   let wholeHost = extractWholeHostFromABPPattern(patternPart) {
                    var effectiveFlags = parsedOpts.hostFlags
                    if parsedOpts.hasDocument || parsedOpts.hasAll {
                        effectiveFlags.elemhide = true
                    }
                    buckets.hostFlagEntries.append(
                        HostFlagEntry(domain: wholeHost, flags: effectiveFlags, canonicalKey: canonKey)
                    )
                }
            } else {
                let idx = buckets.blockAndCosmeticRules.count
                buckets.blockAndCosmeticRules.append(rule)
                buckets.blockAndCosmeticBadfilterKeys[idx] = canonKey
                networkBlockCount += 1
            }
            markLineResult(line, compiled: true)
        }

        buckets.globalCosmeticExclusions = excludedGlobalSelectors
        buckets.domainCosmeticExceptions = domainCosmeticExceptions

        for groupKey in domainCosmeticOrder {
            guard (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) < maxRules,
                  let trigger = domainCosmeticTriggers[groupKey],
                  let selectors = domainCosmeticSelectors[groupKey],
                  !selectors.isEmpty else {
                continue
            }

            let activeSelectors = excludedGlobalSelectors.isEmpty
                ? selectors
                : selectors.filter { !excludedGlobalSelectors.contains($0) }
            guard !activeSelectors.isEmpty else { continue }

            if let ifDomains = trigger["if-domain"] as? [String], !domainCosmeticExceptions.isEmpty {
                var cleanBatch: [String] = []
                var cleanChars = 0
                for sel in activeSelectors {
                    if let excDomains = domainCosmeticExceptions[sel], !excDomains.isEmpty {
                        var remainingDFAIf: [String] = []
                        for wildcardDom in ifDomains {
                            let cleanIf = wildcardDom.hasPrefix("*") ? String(wildcardDom.dropFirst()) : wildcardDom
                            let cancelled = excDomains.contains { ex in
                                if ex.hasSuffix(".*") {
                                    return DomainNormalizer.host(cleanIf, matchesWildcardTLD: ex)
                                }
                                return cleanIf == ex || cleanIf.hasSuffix(".\(ex)")
                            }
                            if cancelled { continue }
                            let narrowingExcls = excDomains.filter { ex in
                                !ex.hasSuffix(".*") && ex.hasSuffix(".\(cleanIf)")
                            }
                            if !narrowingExcls.isEmpty {
                                rawCSSInjectionRules.append(
                                    CompiledCSSInjectionRule(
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
                        if !remainingDFAIf.isEmpty, (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) < maxRules {
                            buckets.blockAndCosmeticRules.append([
                                "trigger": ["url-filter": "^https?://", "if-domain": remainingDFAIf],
                                "action": ["type": "css-display-none", "selector": sel]
                            ])
                        }
                        continue
                    }
                    let addedLen = cleanBatch.isEmpty ? sel.count : (sel.count + 2)
                    if !cleanBatch.isEmpty && (cleanBatch.count >= 16 || cleanChars + addedLen > 900) {
                        if (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) >= maxRules { break }
                        buckets.blockAndCosmeticRules.append([
                            "trigger": trigger,
                            "action": ["type": "css-display-none", "selector": cleanBatch.joined(separator: ", ")]
                        ])
                        cleanBatch.removeAll(keepingCapacity: true)
                        cleanChars = 0
                    }
                    cleanBatch.append(sel)
                    cleanChars += cleanBatch.count == 1 ? sel.count : (sel.count + 2)
                }
                if !cleanBatch.isEmpty && (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) < maxRules {
                    buckets.blockAndCosmeticRules.append([
                        "trigger": trigger,
                        "action": ["type": "css-display-none", "selector": cleanBatch.joined(separator: ", ")]
                    ])
                }
                continue
            }

            if let unlessDomains = trigger["unless-domain"] as? [String], !domainCosmeticExceptions.isEmpty {
                var cleanBatch: [String] = []
                var cleanChars = 0
                for sel in activeSelectors {
                    if let excDomains = domainCosmeticExceptions[sel], !excDomains.isEmpty {
                        if excDomains.contains(where: { $0.hasSuffix(".*") }) {
                            let existingExcl = unlessDomains.map { $0.hasPrefix("*") ? String($0.dropFirst()) : $0 }
                            rawCSSInjectionRules.append(
                                CompiledCSSInjectionRule(
                                    positiveDomains: [],
                                    excludedDomains: Array(Set(existingExcl + excDomains)).sorted(),
                                    selector: sel,
                                    declarations: "display: none !important;",
                                    isGeneric: true
                                )
                            )
                        } else {
                            let extraUnless = excDomains.compactMap(sanitizeDomainWildcard)
                            let mergedUnless = Array(Set(unlessDomains + extraUnless)).sorted()
                            if (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) < maxRules {
                                buckets.blockAndCosmeticRules.append([
                                    "trigger": ["url-filter": "^https?://", "unless-domain": mergedUnless],
                                    "action": ["type": "css-display-none", "selector": sel]
                                ])
                            }
                        }
                        continue
                    }
                    let addedLen = cleanBatch.isEmpty ? sel.count : (sel.count + 2)
                    if !cleanBatch.isEmpty && (cleanBatch.count >= 16 || cleanChars + addedLen > 900) {
                        if (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) >= maxRules { break }
                        buckets.blockAndCosmeticRules.append([
                            "trigger": trigger,
                            "action": ["type": "css-display-none", "selector": cleanBatch.joined(separator: ", ")]
                        ])
                        cleanBatch.removeAll(keepingCapacity: true)
                        cleanChars = 0
                    }
                    cleanBatch.append(sel)
                    cleanChars += cleanBatch.count == 1 ? sel.count : (sel.count + 2)
                }
                if !cleanBatch.isEmpty && (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) < maxRules {
                    buckets.blockAndCosmeticRules.append([
                        "trigger": trigger,
                        "action": ["type": "css-display-none", "selector": cleanBatch.joined(separator: ", ")]
                    ])
                }
                continue
            }

            var batch: [String] = []
            var charCount = 0
            for sel in activeSelectors {
                let addedLen = batch.isEmpty ? sel.count : (sel.count + 2)
                if !batch.isEmpty && (batch.count >= 16 || charCount + addedLen > 900) {
                    if (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) >= maxRules { break }
                    buckets.blockAndCosmeticRules.append([
                        "trigger": trigger,
                        "action": [
                            "type": "css-display-none",
                            "selector": batch.joined(separator: ", ")
                        ]
                    ])
                    batch.removeAll(keepingCapacity: true)
                    charCount = 0
                }
                batch.append(sel)
                charCount += batch.count == 1 ? sel.count : (sel.count + 2)
            }
            if !batch.isEmpty && (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) < maxRules {
                buckets.blockAndCosmeticRules.append([
                    "trigger": trigger,
                    "action": [
                        "type": "css-display-none",
                        "selector": batch.joined(separator: ", ")
                    ]
                ])
            }
        }

        if !excludedGlobalSelectors.isEmpty {
            globalCosmeticSelectors.removeAll { excludedGlobalSelectors.contains($0) }
        }

        var unexceptedGlobalSelectors: [String] = []
        for sel in globalCosmeticSelectors {
            if let excDomains = domainCosmeticExceptions[sel], !excDomains.isEmpty {
                if excDomains.contains(where: { $0.hasSuffix(".*") }) {
                    rawCSSInjectionRules.append(
                        CompiledCSSInjectionRule(
                            positiveDomains: [],
                            excludedDomains: Array(Set(excDomains)).sorted(),
                            selector: sel,
                            declarations: "display: none !important;",
                            isGeneric: true
                        )
                    )
                    continue
                }
                let concreteUnless = Array(Set(excDomains.compactMap(sanitizeDomainWildcard))).sorted()
                if !concreteUnless.isEmpty {
                    if (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) < maxRules {
                        buckets.blockAndCosmeticRules.append([
                            "trigger": [
                                "url-filter": "^https?://",
                                "unless-domain": concreteUnless
                            ],
                            "action": [
                                "type": "css-display-none",
                                "selector": sel
                            ]
                        ])
                    }
                    continue
                }
            }
            unexceptedGlobalSelectors.append(sel)
        }

        let batchSize = 20
        var idx = 0
        while idx < unexceptedGlobalSelectors.count && (buckets.blockAndCosmeticRules.count + buckets.allowRules.count) < maxRules {
            let end = min(idx + batchSize, unexceptedGlobalSelectors.count)
            let joined = unexceptedGlobalSelectors[idx..<end].joined(separator: ", ")
            buckets.blockAndCosmeticRules.append([
                "trigger": ["url-filter": "^https?://"],
                "action": [
                    "type": "css-display-none",
                    "selector": joined
                ]
            ])
            idx = end
        }

        let resolvedScriptlets = resolveScriptletRulesWithKeys(
            rawScriptletRules,
            badfilterKeys: rawScriptletBadfilterKeys,
            exceptions: scriptletExceptions,
            maxRules: Self.maxCompiledScriptletRules
        )
        buckets.scriptletRules = resolvedScriptlets.rules
        buckets.scriptletBadfilterKeys = resolvedScriptlets.badfilterKeys
        buckets.scriptletExceptions = scriptletExceptions

        var effectiveCSSExceptions = cssInjectionExceptions
        var effectiveProceduralExceptions = proceduralExceptions
        if !excludedGlobalSelectors.isEmpty {
            for sel in excludedGlobalSelectors {
                effectiveCSSExceptions.append(
                    CSSInjectionExceptionRule(domains: [], selector: sel, declarations: "display: none !important;")
                )
                effectiveProceduralExceptions.append(
                    ProceduralExceptionRule(domains: [], rawSelector: sel)
                )
            }
        }
        if !domainCosmeticExceptions.isEmpty {
            for (sel, doms) in domainCosmeticExceptions {
                effectiveCSSExceptions.append(
                    CSSInjectionExceptionRule(domains: doms, selector: sel, declarations: "display: none !important;")
                )
                effectiveProceduralExceptions.append(
                    ProceduralExceptionRule(domains: doms, rawSelector: sel)
                )
            }
        }

        buckets.cssInjectionRules = resolveCSSInjectionRules(
            rawCSSInjectionRules,
            exceptions: effectiveCSSExceptions
        )
        buckets.cssInjectionExceptions = cssInjectionExceptions

        buckets.proceduralRules = resolveProceduralRules(
            rawProceduralRules,
            exceptions: effectiveProceduralExceptions
        )
        buckets.proceduralExceptions = proceduralExceptions

        if !buckets.badfilterKeys.isEmpty {
            applyBadfilters(buckets.badfilterKeys, to: &buckets)
        }

        return (buckets, totalNonCommentLines, compiledLineCount, unsupportedLines)
    }

    public static func applyBadfilters(_ badfilterKeys: Set<String>, to buckets: inout CompiledRuleBuckets) {
        guard !badfilterKeys.isEmpty else { return }

        if !buckets.blockAndCosmeticBadfilterKeys.isEmpty {
            var filtered: [[String: Any]] = []
            filtered.reserveCapacity(buckets.blockAndCosmeticRules.count)
            var remappedKeys: [Int: String] = [:]
            for (idx, rule) in buckets.blockAndCosmeticRules.enumerated() {
                if let key = buckets.blockAndCosmeticBadfilterKeys[idx] {
                    if badfilterKeys.contains(key) { continue }
                    remappedKeys[filtered.count] = key
                }
                filtered.append(rule)
            }
            buckets.blockAndCosmeticRules = filtered
            buckets.blockAndCosmeticBadfilterKeys = remappedKeys
        }

        if !buckets.allowRuleBadfilterKeys.isEmpty {
            var filtered: [[String: Any]] = []
            filtered.reserveCapacity(buckets.allowRules.count)
            var remappedKeys: [Int: String] = [:]
            for (idx, rule) in buckets.allowRules.enumerated() {
                if let key = buckets.allowRuleBadfilterKeys[idx] {
                    if badfilterKeys.contains(key) { continue }
                    remappedKeys[filtered.count] = key
                }
                filtered.append(rule)
            }
            buckets.allowRules = filtered
            buckets.allowRuleBadfilterKeys = remappedKeys
        }

        if !buckets.cosmeticAllowBadfilterKeys.isEmpty {
            var filtered: [[String: Any]] = []
            filtered.reserveCapacity(buckets.cosmeticAllowRules.count)
            var remappedKeys: [Int: String] = [:]
            for (idx, rule) in buckets.cosmeticAllowRules.enumerated() {
                if let key = buckets.cosmeticAllowBadfilterKeys[idx] {
                    if badfilterKeys.contains(key) { continue }
                    remappedKeys[filtered.count] = key
                }
                filtered.append(rule)
            }
            buckets.cosmeticAllowRules = filtered
            buckets.cosmeticAllowBadfilterKeys = remappedKeys
        }

        if !buckets.genericCosmeticAllowBadfilterKeys.isEmpty {
            var filtered: [[String: Any]] = []
            filtered.reserveCapacity(buckets.genericCosmeticAllowRules.count)
            var remappedKeys: [Int: String] = [:]
            for (idx, rule) in buckets.genericCosmeticAllowRules.enumerated() {
                if let key = buckets.genericCosmeticAllowBadfilterKeys[idx] {
                    if badfilterKeys.contains(key) { continue }
                    remappedKeys[filtered.count] = key
                }
                filtered.append(rule)
            }
            buckets.genericCosmeticAllowRules = filtered
            buckets.genericCosmeticAllowBadfilterKeys = remappedKeys
        }

        if !buckets.specificCosmeticAllowBadfilterKeys.isEmpty {
            var filtered: [[String: Any]] = []
            filtered.reserveCapacity(buckets.specificCosmeticAllowRules.count)
            var remappedKeys: [Int: String] = [:]
            for (idx, rule) in buckets.specificCosmeticAllowRules.enumerated() {
                if let key = buckets.specificCosmeticAllowBadfilterKeys[idx] {
                    if badfilterKeys.contains(key) { continue }
                    remappedKeys[filtered.count] = key
                }
                filtered.append(rule)
            }
            buckets.specificCosmeticAllowRules = filtered
            buckets.specificCosmeticAllowBadfilterKeys = remappedKeys
        }

        if !buckets.hostFlagEntries.isEmpty {
            buckets.hostFlagEntries.removeAll { badfilterKeys.contains($0.canonicalKey) }
        }
        if !buckets.popupRules.isEmpty {
            buckets.popupRules.removeAll { badfilterKeys.contains($0.canonicalKey) }
        }
        if !buckets.removeParamRules.isEmpty {
            buckets.removeParamRules.removeAll { badfilterKeys.contains($0.badfilterKey) }
        }
        if !buckets.urlSkipRules.isEmpty {
            buckets.urlSkipRules.removeAll { badfilterKeys.contains($0.badfilterKey) }
        }
        if !buckets.scopedOrderedDNRGroupBadfilterKeys.isEmpty {
            var filteredGroups: [[[String: Any]]] = []
            filteredGroups.reserveCapacity(buckets.scopedOrderedDNRGroups.count)
            var remappedKeys: [Int: String] = [:]
            for (idx, group) in buckets.scopedOrderedDNRGroups.enumerated() {
                if let key = buckets.scopedOrderedDNRGroupBadfilterKeys[idx] {
                    if badfilterKeys.contains(key) { continue }
                    remappedKeys[filteredGroups.count] = key
                }
                filteredGroups.append(group)
            }
            buckets.scopedOrderedDNRGroups = filteredGroups
            buckets.scopedOrderedDNRGroupBadfilterKeys = remappedKeys
        }
        if !buckets.scriptletBadfilterKeys.isEmpty {
            var filteredScriptlets: [CompiledScriptletRule] = []
            filteredScriptlets.reserveCapacity(buckets.scriptletRules.count)
            var remappedKeys: [Int: String] = [:]
            for (idx, rule) in buckets.scriptletRules.enumerated() {
                if let key = buckets.scriptletBadfilterKeys[idx] {
                    if badfilterKeys.contains(key) { continue }
                    remappedKeys[filteredScriptlets.count] = key
                }
                filteredScriptlets.append(rule)
            }
            buckets.scriptletRules = filteredScriptlets
            buckets.scriptletBadfilterKeys = remappedKeys
        }
    }

    // MARK: - 3. uBlock Origin & AdGuard Scriptlet Compiler

    public static func canonicalizeScriptletPrimitive(_ rawName: String) -> String? {
        var cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }
        if cleaned.hasSuffix(".js") {
            cleaned.removeLast(3)
        }
        if cleaned.hasPrefix("ubo-") {
            cleaned.removeFirst(4)
        } else if cleaned.hasPrefix("abp-") {
            cleaned.removeFirst(4)
        } else if cleaned.hasPrefix("adg-") {
            cleaned.removeFirst(4)
        }
        if cleaned.hasSuffix(".js") {
            cleaned.removeLast(3)
        }

        switch cleaned {
        case "set-constant", "set":
            return "set-constant"
        case "abort-on-property-read", "aopr":
            return "abort-on-property-read"
        case "abort-on-property-write", "aopw":
            return "abort-on-property-write"
        case "abort-current-inline-script", "acis", "acs", "abort-current-script":
            return "abort-current-inline-script"
        case "abort-on-stack-trace", "aost":
            return "abort-on-stack-trace"
        case "addeventlistener-defuser", "aeld", "prevent-addeventlistener":
            return "addEventListener-defuser"
        case "no-settimeout-if", "nostif", "settimeout-defuser", "prevent-settimeout":
            return "no-setTimeout-if"
        case "no-setinterval-if", "nosiif", "setinterval-defuser", "prevent-setinterval":
            return "no-setInterval-if"
        case "adjust-settimeout", "nano-stb", "nano-settimeout-booster":
            return "adjust-setTimeout"
        case "adjust-setinterval", "nano-sib", "nano-setinterval-booster":
            return "adjust-setInterval"
        case "no-window-open-if", "nowoif", "prevent-window-open", "window.open-defuser":
            return "no-window-open-if"
        case "no-fetch-if", "prevent-fetch":
            return "no-fetch-if"
        case "no-xhr-if", "prevent-xhr":
            return "no-xhr-if"
        case "json-prune":
            return "json-prune"
        case "json-prune-fetch-response":
            return "json-prune-fetch-response"
        case "json-prune-xhr-response":
            return "json-prune-xhr-response"
        case "remove-attr", "ra":
            return "remove-attr"
        case "remove-class", "rc":
            return "remove-class"
        case "remove-node-text", "rmnt":
            return "remove-node-text"
        case "replace-node-text", "rpnt", "trusted-replace-node-text", "trusted-rpnt":
            return "trusted-replace-node-text"
        case "set-local-storage-item":
            return "set-local-storage-item"
        case "trusted-set-local-storage-item":
            return "trusted-set-local-storage-item"
        case "set-session-storage-item":
            return "set-session-storage-item"
        case "trusted-set-session-storage-item":
            return "trusted-set-session-storage-item"
        case "set-cookie":
            return "set-cookie"
        case "set-cookie-reload":
            return "set-cookie-reload"
        case "trusted-set-cookie":
            return "trusted-set-cookie"
        case "trusted-set-cookie-reload":
            return "trusted-set-cookie-reload"
        case "remove-cookie", "cookie-remover":
            return "remove-cookie"
        case "href-sanitizer":
            return "href-sanitizer"
        case "prevent-element-src-loading":
            return "prevent-element-src-loading"
        case "noeval", "silent-noeval", "noeval-if", "prevent-eval-if":
            return "noeval-if"
        case "prevent-fab-3.2.0", "nofab", "fuckadblock", "prevent-fab":
            return "prevent-fab-3.2.0"
        case "prevent-bab", "nobab", "bab", "blockadblock", "prevent-bab2":
            return "prevent-bab"
        case "set-attr":
            return "set-attr"
        case "trusted-set-attr":
            return "trusted-set-attr"
        case "spoof-css":
            return "spoof-css"
        case "prevent-constructor":
            return "prevent-constructor"
        case "prevent-navigation":
            return "prevent-navigation"
        case "prevent-refresh":
            return "prevent-refresh"
        case "google-ima3", "google-ima":
            return "google-ima3"
        case "googletagservices-gpt", "gpt":
            return "googletagservices-gpt"
        case "googletagmanager-gtm", "googletagmanager_gtm", "gtm":
            return "googletagmanager-gtm"
        case "google-analytics-ga", "google-analytics_analytics", "analytics":
            return "google-analytics-ga"
        case "fingerprint2-stub", "fingerprint2", "fingerprintjs2":
            return "fingerprint2-stub"
        case "trusted-set-constant", "trusted-set":
            return "trusted-set-constant"
        case "trusted-click-element":
            return "trusted-click-element"
        case "hide-in-shadow-dom":
            return "hide-in-shadow-dom"
        case "inject-css-in-shadow-dom":
            return "inject-css-in-shadow-dom"
        case "remove-in-shadow-dom":
            return "remove-in-shadow-dom"
        case "trusted-replace-argument":
            return "trusted-replace-argument"
        case "trusted-suppress-native-method":
            return "trusted-suppress-native-method"
        case "trusted-prevent-dom-bypass":
            return "trusted-prevent-dom-bypass"
        case "trusted-replace-fetch-response", "trusted-rpfr":
            return "trusted-replace-fetch-response"
        case "trusted-replace-xhr-response", "trusted-rxhr":
            return "trusted-replace-xhr-response"
        case "xml-prune":
            return "xml-prune"
        case "m3u-prune":
            return "m3u-prune"
        default:
            return nil
        }
    }

    // MARK: - 4. CSS Injection (#$#) & Procedural Selector (#?#) Compiler

    private static let proceduralTokens: [String] = [
        ":has-text(", ":contains(", ":-abp-contains(", ":-abp-has(",
        ":upward(", ":nth-ancestor(", ":matches-css(", ":matches-css-before(",
        ":matches-css-after(", ":matches-attr(", ":matches-property(",
        ":min-text-length(", ":xpath(", ":style(", ":remove(", ":remove-attr(", ":remove-class("
    ]

    private static func containsProceduralToken(_ selector: String) -> Bool {
        let low = selector.lowercased()
        for tok in proceduralTokens where low.contains(tok) {
            return true
        }
        return false
    }

    private static func parseRuntimeDomains(_ domainPart: String) -> (positive: [String], excluded: [String]) {
        guard !domainPart.isEmpty, domainPart != "*" else { return ([], []) }
        let rawTokens = domainPart.split(separator: ",", omittingEmptySubsequences: true)
        guard !rawTokens.isEmpty, rawTokens.count <= Self.maxCosmeticDomains else { return ([], []) }
        var pos: [String] = []
        var excl: [String] = []
        var seenPos = Set<String>()
        var seenExcl = Set<String>()
        for raw in rawTokens {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("~") {
                if let clean = sanitizeConcreteOrWildcardDomain(String(trimmed.dropFirst())),
                   seenExcl.insert(clean).inserted {
                    excl.append(clean)
                }
            } else if let clean = sanitizeConcreteOrWildcardDomain(trimmed),
                      seenPos.insert(clean).inserted {
                pos.append(clean)
            }
        }
        if !excl.isEmpty {
            pos.removeAll { seenExcl.contains($0) }
        }
        return (pos, excl)
    }

    public static func splitTopLevelCSSSelectors(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var out: [String] = []
        var current = ""
        var parenDepth = 0
        var bracketDepth = 0
        var activeQuote: Character?
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex {
            let ch = trimmed[idx]
            if let q = activeQuote {
                if ch == "\\", trimmed.index(after: idx) < trimmed.endIndex {
                    current.append(ch)
                    let next = trimmed.index(after: idx)
                    current.append(trimmed[next])
                    idx = trimmed.index(after: next)
                    continue
                }
                if ch == q { activeQuote = nil }
                current.append(ch)
                idx = trimmed.index(after: idx)
                continue
            }
            if ch == "'" || ch == "\"" {
                activeQuote = ch
                current.append(ch)
                idx = trimmed.index(after: idx)
                continue
            }
            if ch == "(" {
                parenDepth += 1
            } else if ch == ")" {
                parenDepth = max(0, parenDepth - 1)
            } else if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth = max(0, bracketDepth - 1)
            } else if ch == "," && parenDepth == 0 && bracketDepth == 0 {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { out.append(piece) }
                current.removeAll(keepingCapacity: true)
                idx = trimmed.index(after: idx)
                continue
            }
            current.append(ch)
            idx = trimmed.index(after: idx)
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    private static func isAllowedDataImageBase64URL(_ rawInner: String) -> Bool {
        var inner = rawInner.trimmingCharacters(in: .whitespacesAndNewlines)
        if inner.count >= 2 {
            if (inner.hasPrefix("\"") && inner.hasSuffix("\"")) || (inner.hasPrefix("'") && inner.hasSuffix("'")) {
                inner = String(inner.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let low = inner.lowercased()
        let validPrefixes = [
            "data:image/png;base64,",
            "data:image/gif;base64,",
            "data:image/jpeg;base64,",
            "data:image/webp;base64,"
        ]
        guard let prefix = validPrefixes.first(where: { low.hasPrefix($0) }) else {
            return false
        }
        let payload = inner.dropFirst(prefix.count)
        guard !payload.isEmpty else { return false }
        var seenEquals = 0
        for byte in payload.utf8 {
            if byte == 0x3D {
                seenEquals += 1
                if seenEquals > 2 { return false }
                continue
            }
            if seenEquals > 0 { return false }
            let isBase64Char = (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2B
                || byte == 0x2F
            if !isBase64Char { return false }
        }
        return true
    }

    public static func sanitizeCSSDeclarations(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 1_200 else { return nil }
        guard !trimmed.contains("{"), !trimmed.contains("}"),
              !trimmed.contains("<"), !trimmed.contains(">"),
              !trimmed.contains("\\"),
              !trimmed.contains("/*"), !trimmed.contains("*/"),
              trimmed.contains(":") else {
            return nil
        }

        let lower = trimmed.lowercased()
        let forbidden = [
            "@import", "@charset", "@namespace",
            "expression(", "javascript:", "vbscript:",
            "-moz-binding", "behavior:",
            "image-set(", "-webkit-image-set(", "src(", "cross-fade("
        ]
        for bad in forbidden where lower.contains(bad) {
            return nil
        }

        // Strict allowlist for `url(...)`: accept ONLY `data:image/(png|gif|jpeg|webp);base64,...`.
        var searchStart = lower.startIndex
        while let urlRange = lower.range(of: "url(", range: searchStart..<lower.endIndex) {
            guard let closeIdx = lower[urlRange.upperBound...].firstIndex(of: ")") else {
                return nil
            }
            let inner = String(trimmed[urlRange.upperBound..<closeIdx])
            guard isAllowedDataImageBase64URL(inner) else {
                return nil
            }
            searchStart = lower.index(after: closeIdx)
        }
        return trimmed
    }

    private static func isValidCSSInjectionSelector(_ selector: String) -> Bool {
        guard !selector.isEmpty, selector.count <= 400 else { return false }
        guard !selector.contains("{"), !selector.contains("}"),
              !selector.contains("<"),
              !selector.contains("/*"), !selector.contains("*/") else {
            return false
        }
        let lower = selector.lowercased()
        guard !lower.contains("@import"), !lower.contains("@charset"), !lower.contains("@namespace") else {
            return false
        }
        var activeQuote: Character?
        var idx = selector.startIndex
        while idx < selector.endIndex {
            let ch = selector[idx]
            if ch.isNewline { return false }
            if let q = activeQuote {
                if ch == "\\", selector.index(after: idx) < selector.endIndex {
                    idx = selector.index(after: idx)
                    if idx < selector.endIndex && selector[idx].isNewline { return false }
                    idx = selector.index(after: idx)
                    continue
                }
                if ch == q { activeQuote = nil }
            } else if ch == "'" || ch == "\"" {
                activeQuote = ch
            } else if ch == ";" {
                return false
            }
            idx = selector.index(after: idx)
        }
        return activeQuote == nil
    }

    private static func parseCSSInjectionException(domainPart: String, body: String) -> CSSInjectionExceptionRule? {
        var selector = body.trimmingCharacters(in: .whitespacesAndNewlines)
        var decls: String?
        if let openIdx = body.firstIndex(of: "{"),
           let closeIdx = body.lastIndex(of: "}"),
           openIdx < closeIdx {
            selector = String(body[..<openIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            decls = String(body[body.index(after: openIdx)..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !selector.isEmpty else { return nil }
        let excDomains: [String]
        if domainPart.isEmpty || domainPart == "*" {
            excDomains = []
        } else {
            let (pos, _) = parseRuntimeDomains(domainPart)
            guard !pos.isEmpty else { return nil }
            excDomains = pos
        }
        return CSSInjectionExceptionRule(domains: excDomains, selector: selector, declarations: decls)
    }

    private static func parseProceduralExceptions(domainPart: String, body: String) -> [ProceduralExceptionRule] {
        let branches = splitTopLevelCSSSelectors(body)
        guard !branches.isEmpty else { return [] }
        let excDomains: [String]
        if domainPart.isEmpty || domainPart == "*" {
            excDomains = []
        } else {
            let (pos, _) = parseRuntimeDomains(domainPart)
            guard !pos.isEmpty else { return [] }
            excDomains = pos
        }
        return branches.map { ProceduralExceptionRule(domains: excDomains, rawSelector: $0) }
    }

    private static func parseExtendedCSSInjectionLine(
        domainPart: String,
        body: String,
        cssOut: inout [CompiledCSSInjectionRule],
        proceduralOut: inout [CompiledProceduralRule]
    ) -> Bool {
        guard let openIdx = body.firstIndex(of: "{"),
              let closeIdx = body.lastIndex(of: "}"),
              openIdx < closeIdx else {
            return false
        }
        let selector = String(body[..<openIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDecls = String(body[body.index(after: openIdx)..<closeIdx])
        guard let sanitizedDecls = sanitizeCSSDeclarations(rawDecls) else {
            return false
        }

        if containsProceduralToken(selector) {
            let parsed = parseProceduralRules(
                domainPart: domainPart,
                selectorBody: selector,
                explicitStyleDecls: sanitizedDecls
            )
            guard !parsed.isEmpty else { return false }
            proceduralOut.append(contentsOf: parsed)
            return true
        }

        guard isValidCSSInjectionSelector(selector) else { return false }
        let trimmedDom = domainPart.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGeneric: Bool
        let pos: [String]
        let excl: [String]
        if trimmedDom.isEmpty || trimmedDom == "*" {
            isGeneric = true
            pos = []
            excl = []
        } else {
            let parsed = parseRuntimeDomains(trimmedDom)
            if parsed.positive.isEmpty && !parsed.excluded.isEmpty {
                isGeneric = true
                pos = []
                excl = parsed.excluded
            } else if !parsed.positive.isEmpty {
                isGeneric = false
                pos = parsed.positive
                excl = parsed.excluded
            } else {
                return false
            }
        }
        cssOut.append(
            CompiledCSSInjectionRule(
                positiveDomains: pos,
                excludedDomains: excl,
                selector: selector,
                declarations: sanitizedDecls,
                isGeneric: isGeneric
            )
        )
        return true
    }

    public static func resolveCSSInjectionRules(
        _ rules: [CompiledCSSInjectionRule],
        exceptions: [CSSInjectionExceptionRule]
    ) -> [CompiledCSSInjectionRule] {
        guard !rules.isEmpty else { return [] }
        var resolved: [CompiledCSSInjectionRule] = []
        resolved.reserveCapacity(rules.count)
        var seen = Set<CompiledCSSInjectionRule>()

        var excBySelector: [String: [CSSInjectionExceptionRule]] = [:]
        for exc in exceptions {
            excBySelector[exc.selector, default: []].append(exc)
        }

        for rule in rules {
            guard let relevant = excBySelector[rule.selector], !relevant.isEmpty else {
                if seen.insert(rule).inserted {
                    resolved.append(rule)
                }
                continue
            }
            var pos = rule.positiveDomains
            var excl = rule.excludedDomains
            var cancelledAll = false
            for exc in relevant {
                if let excDecls = exc.declarations, !excDecls.isEmpty, excDecls != rule.declarations {
                    continue
                }
                if exc.domains.isEmpty {
                    cancelledAll = true
                    break
                }
                for excDom in exc.domains {
                    if rule.isGeneric {
                        if !excl.contains(excDom) {
                            excl.append(excDom)
                        }
                    } else {
                        pos.removeAll { p in
                            if excDom.hasSuffix(".*") {
                                return p == excDom || DomainNormalizer.host(p, matchesWildcardTLD: excDom)
                            }
                            return p == excDom || p.hasSuffix(".\(excDom)")
                        }
                        let narrows = pos.contains { p in
                            if p.hasSuffix(".*") {
                                return DomainNormalizer.host(excDom, matchesWildcardTLD: p)
                            }
                            return excDom.hasSuffix(".\(p)")
                        }
                        if narrows && !excl.contains(excDom) {
                            excl.append(excDom)
                        }
                    }
                }
                if !rule.isGeneric && pos.isEmpty {
                    cancelledAll = true
                    break
                }
            }
            guard !cancelledAll else { continue }
            let finalRule = CompiledCSSInjectionRule(
                positiveDomains: pos,
                excludedDomains: excl,
                selector: rule.selector,
                declarations: rule.declarations,
                isGeneric: rule.isGeneric
            )
            if seen.insert(finalRule).inserted {
                resolved.append(finalRule)
            }
        }
        return resolved
    }

    private static func parseProceduralRules(
        domainPart: String,
        selectorBody: String,
        explicitStyleDecls: String?
    ) -> [CompiledProceduralRule] {
        let branches = splitTopLevelCSSSelectors(selectorBody)
        guard !branches.isEmpty else { return [] }
        var out: [CompiledProceduralRule] = []
        for branch in branches {
            if let compiled = parseProceduralRule(
                domainPart: domainPart,
                selectorBody: branch,
                explicitStyleDecls: explicitStyleDecls
            ) {
                out.append(compiled)
            }
        }
        return out
    }

    private static func normalizeTrailingCombinator(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last, last == ">" || last == "+" || last == "~" else {
            return trimmed
        }
        return trimmed + " *"
    }

    private static func parseProceduralRule(
        domainPart: String,
        selectorBody: String,
        explicitStyleDecls: String?
    ) -> CompiledProceduralRule? {
        var working = selectorBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty, working.count <= 600,
              !working.contains("{"), !working.contains("}"),
              !working.contains("<") else {
            return nil
        }
        if working.lowercased().contains(":xpath(") {
            return nil
        }
        let originalSelector = working

        let trimmedDom = domainPart.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGeneric: Bool
        let pos: [String]
        let excl: [String]
        if trimmedDom.isEmpty || trimmedDom == "*" {
            isGeneric = true
            pos = []
            excl = []
        } else {
            let parsed = parseRuntimeDomains(trimmedDom)
            if parsed.positive.isEmpty && !parsed.excluded.isEmpty {
                isGeneric = true
                pos = []
                excl = parsed.excluded
            } else if !parsed.positive.isEmpty {
                isGeneric = false
                pos = parsed.positive
                excl = parsed.excluded
            } else {
                return nil
            }
        }

        var action = explicitStyleDecls.map { ProceduralAction(kind: "style", value: $0) }
            ?? ProceduralAction(kind: "hide", value: nil)

        // Extract trailing action operator (`:style(...)`, `:remove()`, `:remove-attr(...)`, `:remove-class(...)`)
        if explicitStyleDecls == nil {
            if let (prefixWithoutAction, extractedAction) = extractTrailingProceduralAction(working) {
                working = prefixWithoutAction
                action = extractedAction
            }
        }

        // Tokenize top-level CSS prefix + procedural steps
        guard let (rawBaseSelector, steps) = parseProceduralSteps(working) else {
            return nil
        }
        let normalizedBase = normalizeTrailingCombinator(rawBaseSelector)
        if let first = normalizedBase.first, first == ">" || first == "+" || first == "~" {
            return nil
        }
        if containsProceduralToken(normalizedBase) {
            return nil
        }
        if steps.isEmpty && action.kind == "hide" && !containsProceduralToken(working) && !working.lowercased().contains(":has(") {
            return nil
        }
        let finalBase = normalizedBase.isEmpty ? "*" : normalizedBase
        if isGeneric && finalBase == "*" {
            return nil
        }

        return CompiledProceduralRule(
            positiveDomains: pos,
            excludedDomains: excl,
            baseSelector: finalBase,
            steps: steps,
            action: action,
            isGeneric: isGeneric,
            rawSelector: originalSelector
        )
    }

    private static func extractTrailingProceduralAction(_ selector: String) -> (String, ProceduralAction)? {
        let lower = selector.lowercased()
        let actionSuffixes: [(prefix: String, kind: String)] = [
            (":style(", "style"),
            (":remove(", "remove"),
            (":remove-attr(", "removeAttr"),
            (":remove-class(", "removeClass")
        ]
        guard selector.hasSuffix(")") else { return nil }

        // Find matching opening paren for the final ')'
        var depth = 0
        var activeQuote: Character?
        var openIdx: String.Index?
        var i = selector.index(before: selector.endIndex)
        while true {
            let ch = selector[i]
            if let q = activeQuote {
                if ch == q { activeQuote = nil }
            } else if ch == "'" || ch == "\"" {
                activeQuote = ch
            } else if ch == ")" {
                depth += 1
            } else if ch == "(" {
                depth -= 1
                if depth == 0 {
                    openIdx = i
                    break
                }
            }
            if i == selector.startIndex { break }
            i = selector.index(before: i)
        }
        guard let openIdx else { return nil }
        let prefixUpToOpen = lower[...openIdx]
        for (tok, kind) in actionSuffixes where prefixUpToOpen.hasSuffix(tok) {
            let actionStart = selector.index(openIdx, offsetBy: 1 - tok.count)
            let beforeAction = String(selector[..<actionStart]).trimmingCharacters(in: .whitespaces)
            let innerArg = String(selector[selector.index(after: openIdx)..<selector.index(before: selector.endIndex)])

                .trimmingCharacters(in: .whitespacesAndNewlines)
            if kind == "style" {
                guard let sanitized = sanitizeCSSDeclarations(innerArg) else { return nil }
                return (beforeAction, ProceduralAction(kind: "style", value: sanitized))
            } else if kind == "remove" {
                return (beforeAction, ProceduralAction(kind: "remove", value: nil))
            } else {
                guard !innerArg.isEmpty else { return nil }
                return (beforeAction, ProceduralAction(kind: kind, value: innerArg))
            }
        }
        return nil
    }

    private static func parseProceduralSteps(_ selector: String) -> (baseSelector: String, steps: [ProceduralStep])? {
        let pseudoMap: [(token: String, op: String)] = [
            (":has-text(", "hasText"),
            (":contains(", "hasText"),
            (":-abp-contains(", "hasText"),
            (":-abp-has(", "has"),
            (":upward(", "upward"),
            (":nth-ancestor(", "upward"),
            (":matches-css(", "matchesCSS"),
            (":matches-css-before(", "matchesCSSBefore"),
            (":matches-css-after(", "matchesCSSAfter"),
            (":matches-attr(", "matchesAttr"),
            (":matches-property(", "matchesProp"),
            (":min-text-length(", "minTextLength"),
            (":has(", "has"),
            (":not(", "not")
        ]

        var idx = selector.startIndex
        var parenDepth = 0
        var bracketDepth = 0
        var quote: Character?
        var baseEnd: String.Index?
        var steps: [ProceduralStep] = []
        var pendingLiteralStart = selector.startIndex

        while idx < selector.endIndex {
            let ch = selector[idx]
            if let q = quote {
                if ch == "\\", selector.index(after: idx) < selector.endIndex {
                    idx = selector.index(idx, offsetBy: 2)
                    continue
                }
                if ch == q { quote = nil }
                idx = selector.index(after: idx)
                continue
            }
            if ch == "'" || ch == "\"" {
                quote = ch
                idx = selector.index(after: idx)
                continue
            }
            if ch == "[" {
                bracketDepth += 1
                idx = selector.index(after: idx)
                continue
            }
            if ch == "]" {
                bracketDepth = max(0, bracketDepth - 1)
                idx = selector.index(after: idx)
                continue
            }
            if bracketDepth == 0 && parenDepth == 0 && ch == ":" {
                let tailLower = selector[idx...].lowercased()
                var matchedPseudo: (token: String, op: String)?
                for cand in pseudoMap where tailLower.hasPrefix(cand.token) {
                    matchedPseudo = cand
                    break
                }
                if let matched = matchedPseudo {
                    // Find matching closing paren for matched.token
                    let openParenIdx = selector.index(idx, offsetBy: matched.token.count - 1)
                    var subDepth = 0
                    var subQuote: Character?
                    var cursor = openParenIdx
                    var closeParenIdx: String.Index?
                    while cursor < selector.endIndex {
                        let sc = selector[cursor]
                        if let sq = subQuote {
                            if sc == "\\", selector.index(after: cursor) < selector.endIndex {
                                cursor = selector.index(cursor, offsetBy: 2)
                                continue
                            }
                            if sc == sq { subQuote = nil }
                        } else if sc == "'" || sc == "\"" {
                            subQuote = sc
                        } else if sc == "(" {
                            subDepth += 1
                        } else if sc == ")" {
                            subDepth -= 1
                            if subDepth == 0 {
                                closeParenIdx = cursor
                                break
                            }
                        }
                        cursor = selector.index(after: cursor)
                    }
                    guard let closeIdx = closeParenIdx else { return nil }
                    let innerArg = String(selector[selector.index(after: openParenIdx)..<closeIdx])
                    let shouldTreatAsProcedural: Bool
                    if matched.op == "has" || matched.op == "not" {
                        shouldTreatAsProcedural = matched.token == ":-abp-has(" || containsProceduralToken(innerArg)
                    } else {
                        shouldTreatAsProcedural = true
                    }

                    if shouldTreatAsProcedural {
                        if baseEnd == nil {
                            baseEnd = idx
                        } else {
                            let inter = normalizeTrailingCombinator(String(selector[pendingLiteralStart..<idx]))
                            if !inter.isEmpty {
                                let stepOp = (inter.hasPrefix(">") || inter.hasPrefix("+") || inter.hasPrefix("~") || selector[pendingLiteralStart].isWhitespace) ? "childChain" : "matches"
                                steps.append(ProceduralStep(op: stepOp, arg: inter))
                            }
                        }
                        steps.append(ProceduralStep(op: matched.op, arg: innerArg.trimmingCharacters(in: .whitespacesAndNewlines)))
                        idx = selector.index(after: closeIdx)
                        pendingLiteralStart = idx
                        continue
                    }
                }
            }
            if ch == "(" { parenDepth += 1 }
            else if ch == ")" { parenDepth = max(0, parenDepth - 1) }
            idx = selector.index(after: idx)
        }

        let base = baseEnd.map { String(selector[..<$0]).trimmingCharacters(in: .whitespaces) } ?? selector.trimmingCharacters(in: .whitespaces)
        if baseEnd != nil, pendingLiteralStart < selector.endIndex {
            let tail = normalizeTrailingCombinator(String(selector[pendingLiteralStart...]))
            if !tail.isEmpty {
                let stepOp = (tail.hasPrefix(">") || tail.hasPrefix("+") || tail.hasPrefix("~") || selector[pendingLiteralStart].isWhitespace) ? "childChain" : "matches"
                steps.append(ProceduralStep(op: stepOp, arg: tail))
            }
        }
        return (base, steps)
    }

    public static func resolveProceduralRules(
        _ rules: [CompiledProceduralRule],
        exceptions: [ProceduralExceptionRule]
    ) -> [CompiledProceduralRule] {
        guard !rules.isEmpty else { return [] }
        var resolved: [CompiledProceduralRule] = []
        resolved.reserveCapacity(rules.count)
        var seen = Set<CompiledProceduralRule>()

        // Index exceptions cleanly by trimmed selector string
        var excBySel: [String: [ProceduralExceptionRule]] = [:]
        for exc in exceptions {
            excBySel[exc.rawSelector, default: []].append(exc)
        }

        for rule in rules {
            var matchingExcs: [ProceduralExceptionRule] = []
            if !rule.rawSelector.isEmpty, let list = excBySel[rule.rawSelector] {
                matchingExcs.append(contentsOf: list)
            } else if rule.steps.isEmpty, let list = excBySel[rule.baseSelector] {
                matchingExcs.append(contentsOf: list)
            }
            if matchingExcs.isEmpty {
                if seen.insert(rule).inserted {
                    resolved.append(rule)
                }
                continue
            }
            var pos = rule.positiveDomains
            var excl = rule.excludedDomains
            var cancelledAll = false
            for exc in matchingExcs {
                if exc.domains.isEmpty {
                    cancelledAll = true
                    break
                }
                for excDom in exc.domains {
                    if rule.isGeneric {
                        if !excl.contains(excDom) { excl.append(excDom) }
                    } else {
                        pos.removeAll { p in
                            if excDom.hasSuffix(".*") {
                                return p == excDom || DomainNormalizer.host(p, matchesWildcardTLD: excDom)
                            }
                            return p == excDom || p.hasSuffix(".\(excDom)")
                        }
                        let narrowsRemainingPositive = pos.contains { p in
                            if p.hasSuffix(".*") {
                                return DomainNormalizer.host(excDom, matchesWildcardTLD: p)
                            }
                            return excDom.hasSuffix(".\(p)")
                        }
                        if narrowsRemainingPositive && !excl.contains(excDom) {
                            excl.append(excDom)
                        }
                        if pos.isEmpty {
                            cancelledAll = true
                            break
                        }
                    }
                }
                if cancelledAll { break }
            }
            guard !cancelledAll else { continue }
            let finalRule = CompiledProceduralRule(
                positiveDomains: pos,
                excludedDomains: excl,
                baseSelector: rule.baseSelector,
                steps: rule.steps,
                action: rule.action,
                isGeneric: rule.isGeneric,
                rawSelector: rule.rawSelector
            )
            if seen.insert(finalRule).inserted {
                resolved.append(finalRule)
            }
        }
        return resolved
    }

    public static func isTrustedScriptletPrimitive(_ canonicalName: String) -> Bool {
        canonicalName.hasPrefix("trusted-")
    }

    public static func resolveScriptletRules(
        _ rules: [CompiledScriptletRule],
        exceptions: [ScriptletExceptionRule],
        maxRules: Int = maxCompiledScriptletRules
    ) -> [CompiledScriptletRule] {
        resolveScriptletRulesWithKeys(
            rules,
            badfilterKeys: Array(repeating: nil, count: rules.count),
            exceptions: exceptions,
            maxRules: maxRules
        ).rules
    }

    private static func resolveScriptletRulesWithKeys(
        _ rules: [CompiledScriptletRule],
        badfilterKeys: [String?],
        exceptions: [ScriptletExceptionRule],
        maxRules: Int = maxCompiledScriptletRules
    ) -> (rules: [CompiledScriptletRule], badfilterKeys: [Int: String]) {
        guard maxRules > 0, !rules.isEmpty else { return ([], [:]) }
        var resolved: [CompiledScriptletRule] = []
        resolved.reserveCapacity(min(rules.count, maxRules))
        var resolvedKeys: [Int: String] = [:]
        var seen = Set<CompiledScriptletRule>()

        var wildcardExceptions: [ScriptletExceptionRule] = []
        var exceptionsByPrimitive: [String: [ScriptletExceptionRule]] = [:]
        for exc in exceptions {
            if let prim = exc.primitive {
                exceptionsByPrimitive[prim, default: []].append(exc)
            } else {
                wildcardExceptions.append(exc)
            }
        }

        for (ruleIdx, rule) in rules.enumerated() {
            if resolved.count >= maxRules { break }
            var posDomains = rule.positiveDomains
            var exclDomains = rule.excludedDomains
            var cancelledAll = false

            let relevantExceptions: [ScriptletExceptionRule]
            if let primBucket = exceptionsByPrimitive[rule.primitive] {
                relevantExceptions = wildcardExceptions.isEmpty ? primBucket : (wildcardExceptions + primBucket)
            } else {
                relevantExceptions = wildcardExceptions
            }

            for exc in relevantExceptions {
                if exc.primitive != nil && !exc.args.isEmpty && exc.args != rule.args {
                    continue
                }

                if exc.domains.isEmpty {
                    cancelledAll = true
                    break
                }

                for excDom in exc.domains {
                    posDomains.removeAll { pos in
                        if excDom.hasSuffix(".*") {
                            return pos == excDom || DomainNormalizer.host(pos, matchesWildcardTLD: excDom)
                        }
                        return pos == excDom || pos.hasSuffix(".\(excDom)")
                    }
                    let narrowsRemainingPositive = posDomains.contains { pos in
                        if pos.hasSuffix(".*") {
                            return DomainNormalizer.host(excDom, matchesWildcardTLD: pos)
                        }
                        return excDom.hasSuffix(".\(pos)")
                    }
                    if narrowsRemainingPositive && !exclDomains.contains(excDom) {
                        exclDomains.append(excDom)
                    }
                }

                if posDomains.isEmpty {
                    cancelledAll = true
                    break
                }
            }

            guard !cancelledAll, !posDomains.isEmpty else { continue }
            let finalRule = CompiledScriptletRule(
                positiveDomains: posDomains,
                excludedDomains: exclDomains,
                primitive: rule.primitive,
                args: rule.args
            )
            if seen.insert(finalRule).inserted {
                let outIdx = resolved.count
                resolved.append(finalRule)
                if ruleIdx < badfilterKeys.count, let bfKey = badfilterKeys[ruleIdx] {
                    resolvedKeys[outIdx] = bfKey
                }
            }
        }

        return (resolved, resolvedKeys)
    }

    private static func parseScriptletInjectionLine(_ line: String, allowTrusted: Bool = true) -> CompiledScriptletRule? {
        if let uboRange = line.range(of: "##+js("), line.hasSuffix(")") {
            let domainPart = String(line[..<uboRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let bodyEnd = line.index(before: line.endIndex)
            guard uboRange.upperBound <= bodyEnd else { return nil }
            let body = String(line[uboRange.upperBound..<bodyEnd])
            return buildCompiledScriptletRule(domainPart: domainPart, rawCallBody: body, allowTrusted: allowTrusted)
        }

        if let agRange = line.range(of: "#%#") {
            let domainPart = String(line[..<agRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rhs = String(line[agRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            let prefix = "//scriptlet("
            guard rhs.hasPrefix(prefix), rhs.hasSuffix(")") else { return nil }
            let bodyStart = rhs.index(rhs.startIndex, offsetBy: prefix.count)
            let bodyEnd = rhs.index(before: rhs.endIndex)
            guard bodyStart <= bodyEnd else { return nil }
            let body = String(rhs[bodyStart..<bodyEnd])
            return buildCompiledScriptletRule(domainPart: domainPart, rawCallBody: body, allowTrusted: allowTrusted)
        }

        return nil
    }

    private static func parseScriptletExceptionLine(_ line: String) -> ScriptletExceptionRule? {
        let domainPart: String
        let body: String

        if let uboExc = line.range(of: "#@#+js("), line.hasSuffix(")") {
            domainPart = String(line[..<uboExc.lowerBound]).trimmingCharacters(in: .whitespaces)
            let bodyEnd = line.index(before: line.endIndex)
            guard uboExc.upperBound <= bodyEnd else { return nil }
            body = String(line[uboExc.upperBound..<bodyEnd])
        } else if let agExc = line.range(of: "#@%#") {
            domainPart = String(line[..<agExc.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rhs = String(line[agExc.upperBound...]).trimmingCharacters(in: .whitespaces)
            let prefix = "//scriptlet("
            guard rhs.hasPrefix(prefix), rhs.hasSuffix(")") else { return nil }
            let bodyStart = rhs.index(rhs.startIndex, offsetBy: prefix.count)
            let bodyEnd = rhs.index(before: rhs.endIndex)
            guard bodyStart <= bodyEnd else { return nil }
            body = String(rhs[bodyStart..<bodyEnd])
        } else {
            return nil
        }

        let excDomains: [String]
        if domainPart.isEmpty || domainPart == "*" {
            excDomains = []
        } else {
            let (positive, _) = parseScriptletDomains(domainPart)
            guard !positive.isEmpty else { return nil }
            excDomains = positive
        }

        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBody.isEmpty {
            return ScriptletExceptionRule(domains: excDomains, primitive: nil, args: [])
        }

        let tokens = splitScriptletArguments(body)
        guard let rawName = tokens.first,
              let canonical = canonicalizeScriptletPrimitive(rawName) else {
            return nil
        }
        return ScriptletExceptionRule(
            domains: excDomains,
            primitive: canonical,
            args: Array(tokens.dropFirst())
        )
    }

    private static func buildCompiledScriptletRule(
        domainPart: String,
        rawCallBody: String,
        allowTrusted: Bool = true
    ) -> CompiledScriptletRule? {
        guard !domainPart.isEmpty, domainPart != "*" else { return nil }
        let (positiveDomains, excludedDomains) = parseScriptletDomains(domainPart)
        guard !positiveDomains.isEmpty else { return nil }

        let tokens = splitScriptletArguments(rawCallBody)
        guard let rawName = tokens.first,
              let canonical = canonicalizeScriptletPrimitive(rawName) else {
            return nil
        }
        if !allowTrusted && isTrustedScriptletPrimitive(canonical) {
            return nil
        }

        return CompiledScriptletRule(
            positiveDomains: positiveDomains,
            excludedDomains: excludedDomains,
            primitive: canonical,
            args: Array(tokens.dropFirst())
        )
    }

    private static func parseScriptletDomains(_ domainPart: String) -> (positive: [String], excluded: [String]) {
        let rawTokens = domainPart.split(separator: ",", omittingEmptySubsequences: true)
        guard !rawTokens.isEmpty, rawTokens.count <= Self.maxScriptletDomains else { return ([], []) }

        var positive: [String] = []
        var excluded: [String] = []
        var seenPositive = Set<String>()
        var seenExcluded = Set<String>()

        for raw in rawTokens {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("~") {
                let candidate = String(trimmed.dropFirst())
                if let clean = sanitizeConcreteOrWildcardDomain(candidate), seenExcluded.insert(clean).inserted {
                    excluded.append(clean)
                }
            } else {
                if let clean = sanitizeConcreteOrWildcardDomain(trimmed), seenPositive.insert(clean).inserted {
                    positive.append(clean)
                }
            }
        }

        if !excluded.isEmpty {
            positive.removeAll { seenExcluded.contains($0) }
        }
        return (positive, excluded)
    }

    public static func sanitizeConcreteOrWildcardDomain(_ domain: String) -> String? {
        var clean = domain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix("*.") { clean.removeFirst(2) }
        clean = clean.trimmingCharacters(in: Self.dotAndSpaceCharacterSet)
        guard !clean.isEmpty, clean != "*" else { return nil }

        if domain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(".*") {
            let trimmedOrig = domain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            var prefix = String(trimmedOrig.dropLast(2))
            while prefix.hasPrefix("*.") { prefix.removeFirst(2) }
            prefix = prefix.trimmingCharacters(in: Self.dotAndSpaceCharacterSet)
            guard !prefix.isEmpty,
                  !prefix.contains("*"),
                  !prefix.contains(".."),
                  prefix.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }) else {
                return nil
            }
            return "\(prefix).*"
        }

        guard !clean.contains("*"),
              clean.contains("."),
              !clean.contains(".."),
              clean.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }) else {
            return nil
        }
        return clean
    }

    public static func splitScriptletArguments(_ raw: String) -> [String] {
        let trimmedOuter = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOuter.isEmpty else { return [] }

        let chars = Array(trimmedOuter)
        var results: [String] = []
        var current = ""
        var activeQuote: Character?
        var tokenStarted = false
        var tokenWasQuoted = false
        var afterClosingQuote = false
        var idx = 0

        while idx < chars.count {
            let ch = chars[idx]

            if let quote = activeQuote {
                if ch == "\\", idx + 1 < chars.count {
                    let next = chars[idx + 1]
                    if next == quote || next == "\\" || next == "," {
                        current.append(next)
                    } else if next == "n" {
                        current.append("\n")
                    } else if next == "t" {
                        current.append("\t")
                    } else {
                        current.append("\\")
                        current.append(next)
                    }
                    idx += 2
                    continue
                }
                if ch == quote {
                    activeQuote = nil
                    afterClosingQuote = true
                    idx += 1
                    continue
                }
                current.append(ch)
                idx += 1
                continue
            }

            if !tokenStarted {
                if ch.isWhitespace {
                    idx += 1
                    continue
                }
                if ch == "'" || ch == "\"" {
                    tokenStarted = true
                    tokenWasQuoted = true
                    activeQuote = ch
                    idx += 1
                    continue
                }
                if ch == "," {
                    results.append("")
                    idx += 1
                    continue
                }
                tokenStarted = true
            }

            if ch == "," {
                let finalized = tokenWasQuoted ? current : current.trimmingCharacters(in: .whitespaces)
                results.append(finalized)
                current = ""
                tokenStarted = false
                tokenWasQuoted = false
                afterClosingQuote = false
                idx += 1
                continue
            }

            if afterClosingQuote {
                idx += 1
                continue
            }

            if ch == "\\", idx + 1 < chars.count {
                let next = chars[idx + 1]
                if next == "," {
                    current.append(",")
                    idx += 2
                    continue
                }
                current.append("\\")
                current.append(next)
                idx += 2
                continue
            }

            current.append(ch)
            idx += 1
        }

        let finalized = tokenWasQuoted ? current : current.trimmingCharacters(in: .whitespaces)
        results.append(finalized)
        return results
    }

    // MARK: - Option, Selector & O(N) Prefix-Trie DFA Helpers

    private struct ParsedABPOptions {
        var trigger: [String: Any] = [:]
        var isCosmeticAllowEligible = false
        var isGenericCosmeticAllowEligible = false
        var isSpecificCosmeticAllowEligible = false
        var hasDocument = false
        var hasAll = false
        var hasSubdocumentOnly = false
        var hasOtherNetworkTypes = false
        var hostFlags = HostRuleFlags()
        var isPopup = false
        var hasExcludedPopup = false
        var thirdParty: Bool?
        var rawPositiveDomains: [String] = []
        var rawExcludedDomains: [String] = []
        var denyallowDomains: [String] = []
        var hasWildcardTLDInOptions = false
        var matchCase = false
    }

    private struct ParsedHostFlagOptions {
        var flags = HostRuleFlags()
        var isSubdocumentOnly = false
        var hasDocument = false
        var positiveDomains: [String] = []
    }

    private static let unsupportedABPOptions: Set<String> = [
        "badfilter", "csp", "removeparam", "urlskip", "redirect", "redirect-rule", "rewrite",
        "replace", "hls", "jsonprune", "generichide", "ghide", "elemhide", "ehide",
        "specifichide", "shide", "header", "permissions", "webrtc", "to", "method", "ipaddress"
    ]

    public static func canonicalizeRedirectTargetToScriptletPrimitive(_ rawTarget: String) -> String? {
        var cleaned = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }
        if let colonIdx = cleaned.lastIndex(of: ":") {
            let suffix = cleaned[cleaned.index(after: colonIdx)...]
            if !suffix.isEmpty && suffix.allSatisfy(\.isNumber) {
                cleaned = String(cleaned[..<colonIdx])
            }
        }
        switch cleaned {
        case "google-ima.js", "google-ima3", "google-ima", "imasdk.googleapis.com/js/sdkloader/ima3.js":
            return "google-ima3"
        case "googletagservices_gpt.js", "googletagservices.com/gpt.js", "googletagservices-gpt", "gpt.js":
            return "googletagservices-gpt"
        case "nofab.js", "fuckadblock.js-3.2.0", "fuckadblock-3.2.0.js", "prevent-fab-3.2.0":
            return "prevent-fab-3.2.0"
        case "nobab.js", "bab-defuser.js", "nobab2.js", "prevent-bab":
            return "prevent-bab"
        case "googletagmanager_gtm.js", "googletagmanager.com/gtm.js", "googletagmanager-gtm":
            return "googletagmanager-gtm"
        case "google-analytics_analytics.js", "google-analytics.com/analytics.js", "google-analytics-ga":
            return "google-analytics-ga"
        case "fingerprint2.js", "fingerprintjs2.js", "fingerprint2-stub":
            return "fingerprint2-stub"
        default:
            return nil
        }
    }

    private static func splitABPOptionTokens(_ rawOptions: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inRegex = false
        var inCharClass = false
        var afterEquals = false
        var prevChar: Character?
        let chars = Array(rawOptions)
        var idx = 0

        while idx < chars.count {
            let ch = chars[idx]
            if inRegex {
                if ch == "\\", idx + 1 < chars.count {
                    current.append(ch)
                    current.append(chars[idx + 1])
                    prevChar = chars[idx + 1]
                    idx += 2
                    continue
                }
                if inCharClass {
                    if ch == "]" { inCharClass = false }
                    current.append(ch)
                    prevChar = ch
                    idx += 1
                    continue
                }
                if ch == "[" {
                    inCharClass = true
                    current.append(ch)
                    prevChar = ch
                    idx += 1
                    continue
                }
                if ch == "/" {
                    inRegex = false
                }
                current.append(ch)
                prevChar = ch
                idx += 1
                continue
            }

            if ch == "," {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    out.append(trimmed)
                }
                current.removeAll(keepingCapacity: true)
                afterEquals = false
                prevChar = nil
                idx += 1
                continue
            }

            if ch == "=" && !afterEquals {
                afterEquals = true
                current.append(ch)
                prevChar = ch
                idx += 1
                continue
            }

            if ch == "/", afterEquals {
                let startsRegex = (prevChar == "=" || prevChar == "~" || prevChar?.isWhitespace == true)
                if startsRegex && hasClosingRegexSlash(in: chars, from: idx + 1) {
                    inRegex = true
                    inCharClass = false
                }
            }

            current.append(ch)
            prevChar = ch
            idx += 1
        }

        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            out.append(tail)
        }
        return out
    }

    private static func hasClosingRegexSlash(in chars: [Character], from startIdx: Int) -> Bool {
        var inCharClass = false
        var i = startIdx
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count {
                i += 2
                continue
            }
            if inCharClass {
                if c == "]" { inCharClass = false }
            } else if c == "[" {
                inCharClass = true
            } else if c == "/" {
                return true
            }
            i += 1
        }
        return false
    }

    private static func hasAnyOptionKey(_ targetKeys: Set<String>, in tokens: [String]) -> Bool {
        for tok in tokens {
            let lower = tok.lowercased()
            let key = lower.split(separator: "=", maxSplits: 1).first.map(String.init) ?? lower
            if targetKeys.contains(key) {
                return true
            }
        }
        return false
    }

    private static func parseRegexLiteral(_ raw: String) -> (pattern: String, flags: String)? {
        guard raw.hasPrefix("/"), raw.count >= 3 else { return nil }
        let chars = Array(raw)
        var inCharClass = false
        var idx = 1
        while idx < chars.count {
            let c = chars[idx]
            if c == "\\", idx + 1 < chars.count {
                idx += 2
                continue
            }
            if inCharClass {
                if c == "]" { inCharClass = false }
            } else if c == "[" {
                inCharClass = true
            } else if c == "/" {
                let pat = String(chars[1..<idx])
                let flags = String(chars[(idx + 1)...])
                guard !pat.isEmpty, flags.allSatisfy({ $0.isLetter }) else { return nil }
                return (pat, flags)
            }
            idx += 1
        }
        return nil
    }

    private static func splitWhitespaceOutsideRegex(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inRegex = false
        var inCharClass = false
        var prevWasSpaceOrStart = true
        let chars = Array(raw)
        var idx = 0

        while idx < chars.count {
            let ch = chars[idx]
            if inRegex {
                if ch == "\\", idx + 1 < chars.count {
                    current.append(ch)
                    current.append(chars[idx + 1])
                    idx += 2
                    continue
                }
                if inCharClass {
                    if ch == "]" { inCharClass = false }
                } else if ch == "[" {
                    inCharClass = true
                } else if ch == "/" {
                    inRegex = false
                }
                current.append(ch)
                prevWasSpaceOrStart = false
                idx += 1
                continue
            }

            if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                prevWasSpaceOrStart = true
                idx += 1
                continue
            }

            if ch == "/", prevWasSpaceOrStart, hasClosingRegexSlash(in: chars, from: idx + 1) {
                inRegex = true
                inCharClass = false
            }
            current.append(ch)
            prevWasSpaceOrStart = false
            idx += 1
        }

        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func extractAnchoredHostAndWildcard(
        from patternPart: String,
        isRegexPattern: Bool
    ) -> (host: String?, wildcard: String?, matchHostOnly: Bool) {
        if isRegexPattern {
            let body = String(patternPart.dropFirst().dropLast())
            let prefixes = ["^https?://", "^https://", "^http://", "^https?:\\/\\/", "^https:\\/\\/", "^http:\\/\\/"]
            for pfx in prefixes where body.hasPrefix(pfx) {
                let tail = body.dropFirst(pfx.count)
                var host = ""
                var idx = tail.startIndex
                var hitDelim = false
                while idx < tail.endIndex {
                    let ch = tail[idx]
                    if ch == "\\" {
                        let next = tail.index(after: idx)
                        guard next < tail.endIndex else { break }
                        let nCh = tail[next]
                        if nCh == "." {
                            host.append(".")
                            idx = tail.index(after: next)
                            continue
                        }
                        if nCh == "/" {
                            hitDelim = true
                            break
                        }
                        return (nil, nil, false)
                    }
                    if ch == "/" || ch == "?" || ch == "[" {
                        hitDelim = true
                        break
                    }
                    if (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9") || ch == "-" || ch == "." {
                        host.append(ch)
                        idx = tail.index(after: idx)
                    } else {
                        return (nil, nil, false)
                    }
                }
                let lower = host.lowercased()
                if hitDelim && lower.contains(".") && !lower.contains("..") && !lower.hasPrefix(".") && !lower.hasSuffix(".") {
                    return (lower, nil, false)
                }
            }
            return (nil, nil, false)
        }

        var working = patternPart.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDoublePipe: Bool
        if working.hasPrefix("||") {
            isDoublePipe = true
            working.removeFirst(2)
        } else if working.hasPrefix("|https://") {
            isDoublePipe = false
            working.removeFirst("|https://".count)
        } else if working.hasPrefix("|http://") {
            isDoublePipe = false
            working.removeFirst("|http://".count)
        } else if working.hasPrefix("://") {
            isDoublePipe = false
            working.removeFirst("://".count)
        } else {
            return (nil, nil, false)
        }

        var hostBuf = ""
        var splitIdx = working.endIndex
        for idx in working.indices {
            let ch = working[idx]
            if ch == "/" || ch == "?" || ch == "#" || ch == "^" || ch == "|" || ch == ":" {
                splitIdx = idx
                break
            }
            hostBuf.append(ch)
        }

        let remainder = working[splitIdx...]
        let lowerHost = hostBuf.lowercased()
        guard !lowerHost.isEmpty else { return (nil, nil, false) }

        if lowerHost.hasSuffix(".*") {
            let prefix = String(lowerHost.dropLast(2)).trimmingCharacters(in: Self.dotCharacterSet)
            guard !prefix.isEmpty,
                  !prefix.contains("*"),
                  !prefix.contains(".."),
                  prefix.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }) else {
                return (nil, nil, false)
            }
            return (nil, "\(prefix).*", false)
        }

        if lowerHost.hasSuffix(".") && !lowerHost.contains("*") {
            let prefix = String(lowerHost.dropLast()).trimmingCharacters(in: Self.dotCharacterSet)
            guard !prefix.isEmpty,
                  !prefix.contains(".."),
                  prefix.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }) else {
                return (nil, nil, false)
            }
            return (nil, "\(prefix).*", false)
        }

        guard !lowerHost.contains("*"),
              lowerHost.contains("."),
              !lowerHost.contains(".."),
              !lowerHost.hasPrefix("."),
              lowerHost.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }) else {
            return (nil, nil, false)
        }

        let isHostOnly = isDoublePipe && (remainder.isEmpty || remainder == "^")
        return (lowerHost, nil, isHostOnly)
    }

    private static func parseURLHygieneRule(
        patternPart: String,
        isRegexPattern: Bool,
        isAllow: Bool,
        optionTokens: [String],
        canonKey: String
    ) -> (removeParamRule: CompiledRemoveParamRule?, urlSkipRule: CompiledURLSkipRule?) {
        var hasDocument = false
        var hasAll = false
        var hasExcludedDocument = false
        var hasSubresourceType = false
        var thirdParty: Bool?
        var matchCase = false
        var positiveDomains: [String] = []
        var excludedDomains: [String] = []
        var seenPos = Set<String>()
        var seenExcl = Set<String>()
        var toTLDs: [String] = []
        var excludedToDomains: [String] = []
        var seenTo = Set<String>()
        var seenExclTo = Set<String>()

        var hasRemoveParam = false
        var removeParamRawVal: String?
        var hasURLSkip = false
        var urlSkipRawVal: String?

        for token in optionTokens {
            let lower = token.lowercased()
            if lower.isEmpty || lower == "_____" { continue }

            if lower.hasPrefix("domain=") || lower.hasPrefix("from=") {
                let prefixLen = lower.hasPrefix("domain=") ? "domain=".count : "from=".count
                let domList = token.dropFirst(prefixLen)
                let items = domList.split(separator: "|", omittingEmptySubsequences: true)
                guard !items.isEmpty, items.count <= Self.maxNetworkOptionDomains else { return (nil, nil) }
                for item in items {
                    let s = String(item)
                    if s.hasPrefix("~") {
                        if let clean = sanitizeConcreteOrWildcardDomain(String(s.dropFirst())), seenExcl.insert(clean).inserted {
                            excludedDomains.append(clean)
                        }
                    } else if let clean = sanitizeConcreteOrWildcardDomain(s), seenPos.insert(clean).inserted {
                        positiveDomains.append(clean)
                    }
                }
                continue
            }

            if lower.hasPrefix("to=") {
                let items = token.dropFirst("to=".count).split(separator: "|", omittingEmptySubsequences: true)
                guard !items.isEmpty, items.count <= Self.maxNetworkOptionDomains else { return (nil, nil) }
                for item in items {
                    let s = String(item).lowercased().trimmingCharacters(in: .whitespaces)
                    guard !s.isEmpty else { continue }
                    if s.hasPrefix("~") {
                        let inner = String(s.dropFirst())
                        if inner.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" || $0 == "." || $0 == "*" }),
                           seenExclTo.insert(inner).inserted {
                            excludedToDomains.append(inner)
                        }
                    } else {
                        if s.allSatisfy({ ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" || $0 == "." || $0 == "*" }),
                           seenTo.insert(s).inserted {
                            toTLDs.append(s)
                        }
                    }
                }
                continue
            }

            if lower == "removeparam" {
                hasRemoveParam = true
                removeParamRawVal = nil
                continue
            }
            if lower.hasPrefix("removeparam=") {
                hasRemoveParam = true
                removeParamRawVal = String(token.dropFirst("removeparam=".count))
                continue
            }
            if lower == "urlskip" {
                hasURLSkip = true
                urlSkipRawVal = nil
                continue
            }
            if lower.hasPrefix("urlskip=") {
                hasURLSkip = true
                urlSkipRawVal = String(token.dropFirst("urlskip=".count))
                continue
            }

            switch lower {
            case "document", "doc":
                hasDocument = true
            case "~document", "~doc":
                hasExcludedDocument = true
            case "all":
                hasAll = true
            case "third-party", "3p", "strict3p":
                thirdParty = true
            case "~third-party", "first-party", "1p", "~3p":
                thirdParty = false
            case "match-case":
                matchCase = true
            case "important":
                break
            case "script", "image", "stylesheet", "css", "xmlhttprequest", "xhr",
                 "ping", "other", "websocket", "beacon", "media", "font",
                 "subdocument", "subdoc", "frame", "popup":
                hasSubresourceType = true
            case "~script", "~image", "~stylesheet", "~css", "~xmlhttprequest", "~xhr",
                 "~ping", "~other", "~websocket", "~beacon", "~media", "~font",
                 "~subdocument", "~subdoc", "~frame", "~popup":
                break
            default:
                return (nil, nil)
            }
        }

        if hasRemoveParam && hasURLSkip {
            return (nil, nil)
        }
        if hasExcludedDocument && !hasDocument {
            return (nil, nil)
        }
        if hasSubresourceType && !hasDocument && !hasAll {
            return (nil, nil)
        }

        if !excludedDomains.isEmpty {
            positiveDomains.removeAll { seenExcl.contains($0) }
        }

        let anchored = extractAnchoredHostAndWildcard(from: patternPart, isRegexPattern: isRegexPattern)

        if hasRemoveParam {
            if !hasDocument && !hasAll {
                let patLow = patternPart.lowercased()
                if patLow.contains(".js?") || patLow.hasSuffix(".js") || patLow.hasSuffix(".js^") {
                    return (nil, nil)
                }
            }
            let matcher: CompiledRemoveParamRule.ParamMatcher
            if let rawVal = removeParamRawVal?.trimmingCharacters(in: .whitespaces), !rawVal.isEmpty {
                if rawVal.hasPrefix("~") {
                    let inner = String(rawVal.dropFirst())
                    guard !inner.isEmpty else { return (nil, nil) }
                    if let parsedRegex = parseRegexLiteral(inner) {
                        matcher = .negatedRegex(parsedRegex.pattern, caseInsensitive: parsedRegex.flags.contains("i"))
                    } else {
                        matcher = .negatedExact(inner, caseSensitive: true)
                    }
                } else if let parsedRegex = parseRegexLiteral(rawVal) {
                    matcher = .regex(parsedRegex.pattern, caseInsensitive: parsedRegex.flags.contains("i"))
                } else {
                    matcher = .exact(rawVal, caseSensitive: true)
                }
            } else {
                matcher = .all
            }

            let rule = CompiledRemoveParamRule(
                isException: isAllow,
                urlPattern: patternPart,
                isRegexPattern: isRegexPattern,
                matchCase: matchCase,
                anchoredTargetHost: anchored.host,
                anchoredTargetWildcard: anchored.wildcard,
                paramMatcher: matcher,
                toTLDs: toTLDs,
                excludedToDomains: excludedToDomains,
                positiveDomains: positiveDomains,
                excludedDomains: excludedDomains,
                thirdParty: thirdParty,
                badfilterKey: canonKey
            )
            return (rule, nil)
        }

        if hasURLSkip {
            let trimmedVal = urlSkipRawVal?.trimmingCharacters(in: .whitespaces) ?? ""
            if trimmedVal.isEmpty {
                guard isAllow else { return (nil, nil) }
                let excRule = CompiledURLSkipRule(
                    isException: true,
                    urlPattern: patternPart,
                    isRegexPattern: isRegexPattern,
                    matchCase: matchCase,
                    anchoredTargetHost: anchored.host,
                    anchoredTargetWildcard: anchored.wildcard,
                    skipSpec: .queryParam(""),
                    decodeURIComponent: false,
                    decodeBase64: false,
                    decodeHTML: false,
                    ensureHTTPS: false,
                    toTLDs: toTLDs,
                    excludedToDomains: excludedToDomains,
                    positiveDomains: positiveDomains,
                    excludedDomains: excludedDomains,
                    thirdParty: thirdParty,
                    badfilterKey: canonKey
                )
                return (nil, excRule)
            }

            let stepTokens = splitWhitespaceOutsideRegex(trimmedVal)
            guard let firstStep = stepTokens.first else { return (nil, nil) }

            let skipSpec: CompiledURLSkipRule.SkipSpec
            if firstStep.hasPrefix("?"), firstStep.count > 1 {
                skipSpec = .queryParam(String(firstStep.dropFirst()))
            } else if let parsedRegex = parseRegexLiteral(firstStep) {
                skipSpec = .regexCapture(parsedRegex.pattern)
            } else {
                return (nil, nil)
            }

            var decodeURIComponent = false
            var decodeBase64 = false
            var decodeHTML = false
            var ensureHTTPS = false
            var postExtractRegex: String?
            var postDecodeRegex: String?

            for tok in stepTokens.dropFirst() {
                switch tok.lowercased() {
                case "-uricomponent":
                    decodeURIComponent = true
                case "-base64", "-safebase64":
                    decodeBase64 = true
                case "-html":
                    decodeHTML = true
                case "+https":
                    ensureHTTPS = true
                case "-blocked":
                    break
                default:
                    if let extraRegex = parseRegexLiteral(tok) {
                        if !decodeBase64 && !decodeURIComponent && !decodeHTML && postExtractRegex == nil {
                            postExtractRegex = extraRegex.pattern
                        } else if postDecodeRegex == nil {
                            postDecodeRegex = extraRegex.pattern
                        } else {
                            return (nil, nil)
                        }
                    } else {
                        return (nil, nil)
                    }
                }
            }

            let rule = CompiledURLSkipRule(
                isException: isAllow,
                urlPattern: patternPart,
                isRegexPattern: isRegexPattern,
                matchCase: matchCase,
                anchoredTargetHost: anchored.host,
                anchoredTargetWildcard: anchored.wildcard,
                skipSpec: skipSpec,
                postExtractRegex: postExtractRegex,
                postDecodeRegex: postDecodeRegex,
                decodeURIComponent: decodeURIComponent,
                decodeBase64: decodeBase64,
                decodeHTML: decodeHTML,
                ensureHTTPS: ensureHTTPS,
                toTLDs: toTLDs,
                excludedToDomains: excludedToDomains,
                positiveDomains: positiveDomains,
                excludedDomains: excludedDomains,
                thirdParty: thirdParty,
                badfilterKey: canonKey
            )
            return (nil, rule)
        }

        return (nil, nil)
    }

    private static func inferRedirectPrimitiveFromURLPattern(_ patternPart: String) -> String? {
        let low = patternPart.lowercased()
        if low.contains("imasdk.googleapis.com/js/sdkloader/ima3") || low.contains("/ima3.js") {
            return "google-ima3"
        }
        if low.contains("googletagservices.com/tag/js/gpt.js") || low.contains("/gpt.js") {
            return "googletagservices-gpt"
        }
        if low.contains("googletagmanager.com/gtm.js") || low.contains("googletagmanager.com/gtag/js") {
            return "googletagmanager-gtm"
        }
        if low.contains("google-analytics.com/analytics.js") {
            return "google-analytics-ga"
        }
        if low.contains("fingerprint2") {
            return "fingerprint2-stub"
        }
        return nil
    }

    private static func handleRedirectRule(
        patternPart: String,
        isRegexPattern: Bool,
        isAllow: Bool,
        rawOptions: String,
        optionTokens: [String],
        canonKey: String,
        maxRules: Int,
        networkBlockCount: inout Int,
        buckets: inout CompiledRuleBuckets,
        rawScriptletRules: inout [CompiledScriptletRule],
        rawScriptletBadfilterKeys: inout [String?],
        scriptletExceptions: inout [ScriptletExceptionRule]
    ) -> Bool {
        var hasRedirect = false
        var hasRedirectRule = false
        var redirectTarget: String?
        var rawDomainStr: String?

        for tok in optionTokens {
            let lower = tok.lowercased()
            if lower == "redirect-rule" {
                hasRedirectRule = true
            } else if lower.hasPrefix("redirect-rule=") {
                hasRedirectRule = true
                redirectTarget = String(tok.dropFirst("redirect-rule=".count))
            } else if lower.hasPrefix("redirect=") {
                hasRedirect = true
                redirectTarget = String(tok.dropFirst("redirect=".count))
            } else if lower == "redirect" {
                hasRedirect = true
            } else if lower.hasPrefix("domain=") {
                rawDomainStr = String(tok.dropFirst("domain=".count))
            } else if lower.hasPrefix("from=") {
                rawDomainStr = String(tok.dropFirst("from=".count))
            }
        }

        var domainPositives: [String] = []
        var domainExcluded: [String] = []
        if let rawDomainStr {
            (domainPositives, domainExcluded) = parseScriptletDomains(rawDomainStr.replacingOccurrences(of: "|", with: ","))
        }

        if isAllow {
            // `@@...$redirect-rule` / `@@...$redirect` suppresses redirects ONLY; never emit a WebKit network allow rule.
            guard !domainPositives.isEmpty else {
                return hasRedirectRule
            }
            let prim = redirectTarget.flatMap(canonicalizeRedirectTargetToScriptletPrimitive)
                ?? (redirectTarget == nil ? inferRedirectPrimitiveFromURLPattern(patternPart) : nil)
            if let prim {
                scriptletExceptions.append(
                    ScriptletExceptionRule(domains: domainPositives, primitive: prim, args: [])
                )
            }
            return true
        }

        var strippedTarget = redirectTarget?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if let colonIdx = strippedTarget.lastIndex(of: ":") {
            let suffix = strippedTarget[strippedTarget.index(after: colonIdx)...]
            if !suffix.isEmpty && suffix.allSatisfy(\.isNumber) {
                strippedTarget = String(strippedTarget[..<colonIdx])
            }
        }

        var compiledAnything = false

        // Domain-scoped scriptlet folding (NEVER global-inject unanchored/domainless $redirect rules!)
        if !domainPositives.isEmpty,
           let target = redirectTarget,
           let primitive = canonicalizeRedirectTargetToScriptletPrimitive(target),
           rawScriptletRules.count < Self.maxCompiledScriptletRules {
            rawScriptletRules.append(
                CompiledScriptletRule(
                    positiveDomains: domainPositives,
                    excludedDomains: domainExcluded,
                    primitive: primitive,
                    args: []
                )
            )
            rawScriptletBadfilterKeys.append(canonKey)
            compiledAnything = true
        }

        // Underlying network block rule ONLY for `$redirect=<target>` (NOT `$redirect-rule=`), when valid for WebKit DFA.
        if hasRedirect && !hasRedirectRule && !strippedTarget.isEmpty && strippedTarget != "none" && !isRegexPattern && networkBlockCount < maxRules {
            var parsedOpts = ParsedABPOptions()
            if applyABPOptions(rawOptions, isAllow: false, into: &parsedOpts, allowRedirectOptions: true),
               parsedOpts.denyallowDomains.isEmpty {
                var trigger = parsedOpts.trigger
                let dfaPattern: String?
                if (patternPart.isEmpty || patternPart == "*"), trigger["resource-type"] != nil || trigger["if-domain"] != nil {
                    dfaPattern = "^https?://"
                } else {
                    dfaPattern = convertDNRURLFilterToWebKitDFA(patternPart, isAllow: false)
                }
                if let validDFA = dfaPattern {
                    trigger["url-filter"] = validDFA
                    let rule: [String: Any] = [
                        "trigger": trigger,
                        "action": ["type": "block"]
                    ]
                    let idx = buckets.blockAndCosmeticRules.count
                    buckets.blockAndCosmeticRules.append(rule)
                    buckets.blockAndCosmeticBadfilterKeys[idx] = canonKey
                    networkBlockCount += 1
                    compiledAnything = true
                }
            }
        }

        return compiledAnything || hasRedirectRule
    }

    public static func convertABPPatternToFoundationRegex(_ filter: String) -> String? {
        guard !filter.isEmpty, filter.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else {
            return nil
        }

        var working = filter
        var hasDomainAnchor = false
        var hasStartAnchor = false
        var hasEndAnchor = false

        if working.hasPrefix("||") {
            hasDomainAnchor = true
            working.removeFirst(2)
        } else if working.hasPrefix("|") {
            hasStartAnchor = true
            working.removeFirst()
        }

        if working.hasSuffix("|") {
            hasEndAnchor = true
            working.removeLast()
        }

        while working.hasPrefix("*") { working.removeFirst() }
        while working.hasSuffix("*") { working.removeLast() }
        while working.contains("**") {
            working = working.replacingOccurrences(of: "**", with: "*")
        }
        guard !working.isEmpty else { return nil }

        var out = ""
        if hasDomainAnchor {
            out += "^https?://+(?:[^:/?#]+\\.)?"
        } else if hasStartAnchor {
            out += "^"
        }

        let isHostOnlyDomainRule = hasDomainAnchor && !working.contains("/") && !working.contains("?")
        let chars = Array(working)
        var emittedTerminalEnd = false
        for (idx, ch) in chars.enumerated() {
            let isLast = (idx == chars.count - 1)
            switch ch {
            case "*":
                out += ".*"
            case "^":
                if isLast && isHostOnlyDomainRule {
                    out += "(?:[/:?#]|$)"
                    emittedTerminalEnd = true
                } else if isLast && hasEndAnchor {
                    out += "[/:?#&]?$"
                    emittedTerminalEnd = true
                } else if isLast {
                    out += "(?:[/:?#&].*)?$"
                    emittedTerminalEnd = true
                } else {
                    out += "[/:?#&]"
                }
            case ".", "+", "?", "$", "(", ")", "[", "]", "{", "}", "|", "\\":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }

        if hasEndAnchor && !emittedTerminalEnd {
            out += "$"
        }
        return out
    }

    public static func canonicalNetworkRuleKey(pattern: String, isAllow: Bool, options: String?) -> String {
        let prefix = isAllow ? "@@" : ""
        guard let options, !options.isEmpty else {
            return prefix + pattern
        }
        var normalizedOpts: [String] = []
        for tok in splitABPOptionTokens(options) {
            guard !tok.isEmpty else { continue }
            let lower = tok.lowercased()
            if lower == "badfilter" || lower == "_____" { continue }
            let canonOpt: String
            switch lower {
            case "3p": canonOpt = "third-party"
            case "1p", "~3p", "first-party": canonOpt = "~third-party"
            case "subdoc", "frame": canonOpt = "subdocument"
            case "~subdoc", "~frame": canonOpt = "~subdocument"
            case "doc": canonOpt = "document"
            case "~doc": canonOpt = "~document"
            case "css": canonOpt = "stylesheet"
            case "~css": canonOpt = "~stylesheet"
            case "xhr": canonOpt = "xmlhttprequest"
            case "~xhr": canonOpt = "~xmlhttprequest"
            case "ghide": canonOpt = "generichide"
            case "ehide": canonOpt = "elemhide"
            case "shide": canonOpt = "specifichide"
            default:
                if lower.hasPrefix("domain=") || lower.hasPrefix("from=") {
                    let prefixLen = lower.hasPrefix("domain=") ? "domain=".count : "from=".count
                    let doms = tok.dropFirst(prefixLen).split(separator: "|").map { $0.lowercased() }.sorted().joined(separator: "|")
                    canonOpt = "domain=\(doms)"
                } else if lower.hasPrefix("denyallow=") {
                    let doms = tok.dropFirst("denyallow=".count).split(separator: "|").map { $0.lowercased() }.sorted().joined(separator: "|")
                    canonOpt = "denyallow=\(doms)"
                } else if lower.hasPrefix("to=") {
                    let doms = tok.dropFirst("to=".count).split(separator: "|").map { $0.lowercased() }.sorted().joined(separator: "|")
                    canonOpt = "to=\(doms)"
                } else if lower.hasPrefix("removeparam=") {
                    let val = tok.dropFirst("removeparam=".count)
                    canonOpt = "removeparam=\(val)"
                } else if lower.hasPrefix("urlskip=") {
                    let val = tok.dropFirst("urlskip=".count)
                    canonOpt = "urlskip=\(val)"
                } else {
                    canonOpt = lower
                }
            }
            normalizedOpts.append(canonOpt)
        }
        normalizedOpts.sort()
        return normalizedOpts.isEmpty ? (prefix + pattern) : "\(prefix)\(pattern)$\(normalizedOpts.joined(separator: ","))"
    }

    private static func hasOptionToken(_ target: String, in rawOptions: String) -> Bool {
        for tok in splitABPOptionTokens(rawOptions) {
            if tok.lowercased() == target { return true }
        }
        return false
    }

    private static func parseHostFlagOptions(_ rawOptions: String) -> ParsedHostFlagOptions? {
        var parsed = ParsedHostFlagOptions()
        var hasHostFlag = false
        var hasSubdocument = false
        var hasDocument = false

        for rawToken in rawOptions.split(separator: ",") {
            let token = rawToken.trimmingCharacters(in: .whitespaces)
            let lower = token.lowercased()
            if lower.isEmpty { continue }

            if lower.hasPrefix("domain=") {
                let items = token.dropFirst("domain=".count).split(separator: "|")
                guard !items.isEmpty, items.count <= Self.maxNetworkOptionDomains else { return nil }
                for item in items {
                    if item.hasPrefix("~") {
                        return nil
                    }
                    if let clean = sanitizeConcreteOrWildcardDomain(String(item)) {
                        parsed.positiveDomains.append(clean)
                    }
                }
                continue
            }

            switch lower {
            case "generichide", "ghide":
                parsed.flags.generichide = true
                hasHostFlag = true
            case "elemhide", "ehide":
                parsed.flags.elemhide = true
                hasHostFlag = true
            case "specifichide", "shide":
                parsed.flags.specifichide = true
                hasHostFlag = true
            case "document", "doc":
                hasDocument = true
            case "subdocument", "subdoc", "frame":
                hasSubdocument = true
            case "important", "match-case":
                break
            default:
                return nil
            }
        }

        guard hasHostFlag else { return nil }
        if hasDocument {
            parsed.flags.elemhide = true
        }
        parsed.hasDocument = hasDocument
        parsed.isSubdocumentOnly = hasSubdocument && !hasDocument
        return parsed
    }

    private static func extractWholeHostFromABPPattern(_ rawPattern: String) -> String? {
        var working = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if working.hasPrefix("||") {
            working.removeFirst(2)
        } else if working.hasPrefix("|https://") {
            working.removeFirst("|https://".count)
        } else if working.hasPrefix("|http://") {
            working.removeFirst("|http://".count)
        } else {
            return nil
        }

        while working.hasSuffix("|") || working.hasSuffix("^") || working.hasSuffix("/") {
            working.removeLast()
        }
        guard !working.isEmpty,
              !working.contains("/"),
              !working.contains("?"),
              !working.contains("#"),
              !working.contains("^") else {
            return nil
        }
        return sanitizeConcreteOrWildcardDomain(working)
    }

    private static func applyABPOptions(
        _ rawOptions: String,
        isAllow: Bool,
        into parsed: inout ParsedABPOptions,
        allowRedirectOptions: Bool = false
    ) -> Bool {
        var resourceTypes: Set<String> = []
        var excludedResourceTypes: Set<String> = []
        var loadType: String?
        var positiveDomains: [String] = []
        var negativeDomains: [String] = []
        var positiveTokenCount = 0
        var negativeTokenCount = 0
        var hasDenyallowOption = false

        for token in splitABPOptionTokens(rawOptions) {
            let lower = token.lowercased()
            if lower.isEmpty || lower == "_____" { continue }

            let keyName = lower.split(separator: "=", maxSplits: 1).first.map(String.init) ?? lower
            let isAllowCosmeticOption = isAllow && (
                keyName == "generichide" || keyName == "ghide"
                || keyName == "elemhide" || keyName == "ehide"
                || keyName == "specifichide" || keyName == "shide"
            )
            let isPermittedRedirectOption = allowRedirectOptions && (keyName == "redirect" || keyName == "redirect-rule")
            if unsupportedABPOptions.contains(keyName) && !isAllowCosmeticOption && !isPermittedRedirectOption {
                return false
            }

            if isPermittedRedirectOption {
                continue
            }

            if lower.hasPrefix("denyallow=") {
                guard !isAllow else { return false }
                hasDenyallowOption = true
                let items = token.dropFirst("denyallow=".count).split(separator: "|", omittingEmptySubsequences: true)
                guard !items.isEmpty else { return false }
                var seenAllow = Set<String>()
                for item in items {
                    var clean = String(item).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty, !clean.hasPrefix("~"), !clean.hasSuffix(".*") else { continue }
                    while clean.hasPrefix("*.") { clean.removeFirst(2) }
                    clean = clean.trimmingCharacters(in: Self.dotAndSpaceCharacterSet)
                    // Filter out bare TLDs (`com`, `net`, `ai`, etc.) safely while preserving concrete hosts.
                    guard !clean.isEmpty,
                          !clean.contains("*"),
                          clean.contains("."),
                          !clean.contains(".."),
                          clean.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }),
                          seenAllow.insert(clean).inserted else {
                        continue
                    }
                    parsed.denyallowDomains.append(clean)
                }
                continue
            }

            if lower.hasPrefix("domain=") || lower.hasPrefix("from=") {
                let prefixLen = lower.hasPrefix("domain=") ? "domain=".count : "from=".count
                let domList = token.dropFirst(prefixLen)
                let items = domList.split(separator: "|")
                guard !items.isEmpty, items.count <= Self.maxNetworkOptionDomains else { return false }
                for item in items {
                    if item.hasPrefix("~") {
                        negativeTokenCount += 1
                        let clean = String(item.dropFirst())
                        if let runtimeDom = sanitizeConcreteOrWildcardDomain(clean) {
                            parsed.rawExcludedDomains.append(runtimeDom)
                        }
                        if clean.lowercased().hasSuffix(".*") {
                            parsed.hasWildcardTLDInOptions = true
                        }
                        if let w = sanitizeDomainWildcard(clean) {
                            negativeDomains.append(w)
                        }
                    } else {
                        positiveTokenCount += 1
                        let clean = String(item)
                        if let runtimeDom = sanitizeConcreteOrWildcardDomain(clean) {
                            parsed.rawPositiveDomains.append(runtimeDom)
                        }
                        if clean.lowercased().hasSuffix(".*") {
                            parsed.hasWildcardTLDInOptions = true
                        }
                        if let w = sanitizeDomainWildcard(clean) {
                            positiveDomains.append(w)
                        }
                    }
                }
                continue
            }

            switch lower {
            case "third-party", "3p", "strict3p":
                loadType = "third-party"
                parsed.thirdParty = true
            case "~third-party", "first-party", "1p", "~3p":
                loadType = "first-party"
                parsed.thirdParty = false
            case "match-case":
                parsed.trigger["url-filter-is-case-sensitive"] = true
                parsed.matchCase = true
            case "important":
                break
            case "all":
                parsed.isCosmeticAllowEligible = true
                parsed.isGenericCosmeticAllowEligible = true
                parsed.isSpecificCosmeticAllowEligible = true
                parsed.hasAll = true
            case "generichide", "ghide":
                parsed.hostFlags.generichide = true
            case "elemhide", "ehide":
                parsed.hostFlags.elemhide = true
                parsed.isCosmeticAllowEligible = true
                parsed.isGenericCosmeticAllowEligible = true
                parsed.isSpecificCosmeticAllowEligible = true
                resourceTypes.insert("document")
            case "specifichide", "shide":
                parsed.hostFlags.specifichide = true
                parsed.isCosmeticAllowEligible = true
                parsed.isSpecificCosmeticAllowEligible = true
                resourceTypes.insert("document")
            case "script":
                resourceTypes.insert("script")
                parsed.hasOtherNetworkTypes = true
            case "~script":
                excludedResourceTypes.insert("script")
                parsed.hasOtherNetworkTypes = true
            case "image":
                resourceTypes.insert("image")
                parsed.hasOtherNetworkTypes = true
            case "~image":
                excludedResourceTypes.insert("image")
                parsed.hasOtherNetworkTypes = true
            case "stylesheet", "css":
                resourceTypes.insert("style-sheet")
                parsed.hasOtherNetworkTypes = true
            case "~stylesheet", "~css":
                excludedResourceTypes.insert("style-sheet")
                parsed.hasOtherNetworkTypes = true
            case "xmlhttprequest", "xhr", "ping", "other", "websocket", "beacon":
                resourceTypes.insert("raw")
                parsed.hasOtherNetworkTypes = true
            case "~xmlhttprequest", "~xhr", "~ping", "~other", "~websocket", "~beacon":
                excludedResourceTypes.insert("raw")
                parsed.hasOtherNetworkTypes = true
            case "media":
                resourceTypes.insert("media")
                parsed.hasOtherNetworkTypes = true
            case "~media":
                excludedResourceTypes.insert("media")
                parsed.hasOtherNetworkTypes = true
            case "font":
                resourceTypes.insert("font")
                parsed.hasOtherNetworkTypes = true
            case "~font":
                excludedResourceTypes.insert("font")
                parsed.hasOtherNetworkTypes = true
            case "document", "doc":
                resourceTypes.insert("document")
                parsed.isCosmeticAllowEligible = true
                parsed.isGenericCosmeticAllowEligible = true
                parsed.isSpecificCosmeticAllowEligible = true
                parsed.hasDocument = true
            case "subdocument", "subdoc", "frame":
                resourceTypes.insert("document")
                if !parsed.hasDocument { parsed.hasSubdocumentOnly = true }
            case "~subdocument", "~subdoc", "~frame", "~document", "~doc":
                excludedResourceTypes.insert("document")
            case "popup":
                resourceTypes.insert("popup")
                parsed.isPopup = true
            case "~popup":
                excludedResourceTypes.insert("popup")
                parsed.hasExcludedPopup = true
            default:
                return false
            }
        }

        if positiveTokenCount > 0 && negativeTokenCount > 0 {
            return false
        }
        if negativeTokenCount > 0 && negativeDomains.count != negativeTokenCount {
            // Never widen a negated-domain rule if any `~domain.*` could not be expressed in WebKit `unless-domain`.
            if !parsed.isPopup || parsed.rawExcludedDomains.count != negativeTokenCount { return false }
        }
        if positiveTokenCount > 0 && positiveDomains.isEmpty {
            // Allow `domain=foo.*` on `$popup` (handled by `CompiledPopupRule`), fail DFA if no concrete domain survives.
            if !parsed.isPopup || parsed.rawPositiveDomains.isEmpty {
                return false
            }
        }
        if hasDenyallowOption {
            guard !isAllow, !positiveDomains.isEmpty, !parsed.denyallowDomains.isEmpty else {
                return false
            }
        }
        if !positiveDomains.isEmpty {
            parsed.trigger["if-domain"] = Array(Set(positiveDomains)).sorted()
        } else if !negativeDomains.isEmpty {
            parsed.trigger["unless-domain"] = Array(Set(negativeDomains)).sorted()
        }

        if let loadType {
            parsed.trigger["load-type"] = [loadType]
        }

        if parsed.hasDocument {
            parsed.hasSubdocumentOnly = false
        }
        if !resourceTypes.isEmpty {
            parsed.trigger["resource-type"] = Array(resourceTypes).sorted()
        } else if !excludedResourceTypes.isEmpty {
            let allWebKitTypes: Set<String> = ["document", "image", "style-sheet", "script", "font", "raw", "media", "popup"]
            let remaining = allWebKitTypes.subtracting(excludedResourceTypes)
            if !remaining.isEmpty {
                parsed.trigger["resource-type"] = Array(remaining).sorted()
            }
        }

        return true
    }

    private static func findOptionDollarDelimiter(in rule: String) -> String.Index? {
        var searchEnd = rule.endIndex
        let validStartChars = Self.optionDollarStartCharacterSet
        while let idx = rule[..<searchEnd].lastIndex(of: "$") {
            let tail = rule[rule.index(after: idx)...]
            if !tail.isEmpty,
               let firstScalar = tail.unicodeScalars.first,
               validStartChars.contains(firstScalar) {
                let tokens = splitABPOptionTokens(String(tail))
                let allKeysValid = !tokens.isEmpty && tokens.allSatisfy { tok in
                    let keyPart = tok.split(separator: "=", maxSplits: 1).first ?? Substring(tok)
                    return !keyPart.isEmpty && keyPart.utf8.allSatisfy {
                        ($0 >= 0x41 && $0 <= 0x5A)
                            || ($0 >= 0x61 && $0 <= 0x7A)
                            || ($0 >= 0x30 && $0 <= 0x39)
                            || $0 == 0x7E
                            || $0 == 0x2D
                            || $0 == 0x5F
                    }
                }
                if allKeysValid {
                    return idx
                }
            }
            searchEnd = idx
        }
        return nil
    }

    private static func isValidWebKitCSSSelector(_ selector: String) -> Bool {
        guard selector.count >= 2, selector.count <= 320 else { return false }
        guard selector.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { return false }

        let lower = selector.lowercased()
        for bad in Self.forbiddenWebKitCSSSelectorTokens where lower.contains(bad) {
            return false
        }
        return true
    }

    private static func convertDomainToWebKitDFA(_ domain: String) -> String? {
        let clean = domain.lowercased().trimmingCharacters(in: Self.dotAndSpaceCharacterSet)
        guard !clean.isEmpty,
              clean.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }) else {
            return nil
        }
        let escaped = clean.replacingOccurrences(of: ".", with: "\\.")
        // Apple / AdGuard canonical non-nested subdomain anchor: avoids nested Kleene star `([a-z0-9-]+\.)*`
        // which causes exponential NFA->DFA state explosion (100+ MB bytecode) in WebKit's CombinedURLFilters.
        return "^https?://+([^:/]+\\.)?\(escaped)[/:?#]"
    }

    public static func convertDNRURLFilterToWebKitDFA(_ filter: String, isAllow: Bool = false) -> String? {
        guard !filter.isEmpty, filter.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else {
            return nil
        }

        var working = filter
        var hasDomainAnchor = false
        var hasStartAnchor = false
        var hasEndAnchor = false

        if working.hasPrefix("||") {
            hasDomainAnchor = true
            working.removeFirst(2)
        } else if working.hasPrefix("|") {
            hasStartAnchor = true
            working.removeFirst()
        }

        if working.hasSuffix("|") {
            hasEndAnchor = true
            working.removeLast()
        }

        while working.hasPrefix("*") { working.removeFirst() }
        while working.hasSuffix("*") { working.removeLast() }

        // Collapse consecutive wildcards (`**` -> `*`) to avoid redundant Kleene loops.
        while working.contains("**") {
            working = working.replacingOccurrences(of: "**", with: "*")
        }

        if !hasDomainAnchor && !hasStartAnchor && working.count < 4 {
            return nil
        }
        guard !working.isEmpty else { return nil }

        // Guard against catastrophic DFA state blowup from multi-wildcard block patterns.
        // Exception (`@@` / `allow`) rules have a separate, generous wildcard budget (<= 1,500 rules total)
        // so legitimate multi-wildcard unbreak exceptions are never silently dropped while their
        // corresponding block rules remain active.
        let wildcardCount = working.reduce(0) { $0 + ($1 == "*" ? 1 : 0) }
        if !isAllow {
            if wildcardCount >= 3 || (!hasDomainAnchor && !hasStartAnchor && wildcardCount >= 2) {
                return nil
            }
        } else if wildcardCount >= 6 {
            return nil
        }

        var out = ""
        if hasDomainAnchor {
            out += "^https?://+([^:/]+\\.)?"
        } else if hasStartAnchor {
            out += "^"
        }

        let isHostOnlyDomainRule = hasDomainAnchor && !working.contains("/") && !working.contains("?")
        let chars = Array(working)
        var emittedTerminalEnd = false
        for (idx, ch) in chars.enumerated() {
            let isLast = (idx == chars.count - 1)
            switch ch {
            case "*":
                out += ".*"
            case "^":
                if isLast && isHostOnlyDomainRule {
                    // Canonicalized HTTP(S) URLs always contain `/` (or `:`, `?`, `#`) after the host.
                    out += "[/:?#]"
                } else if isLast && hasEndAnchor {
                    out += "[/:?#&]?$"
                    emittedTerminalEnd = true
                } else if isLast {
                    // Preserve exact ABP `^` end-of-URL semantics for path/query rules (matching BOTH
                    // `https://host/ad` and `https://host/ad?x=1` without matching `/adverse`).
                    out += "([/:?#&].*)?$"
                    emittedTerminalEnd = true
                } else {
                    out += "[/:?#&]"
                }
            case ".", "+", "?", "$", "(", ")", "[", "]", "{", "}", "|", "\\":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }

        if hasEndAnchor && !emittedTerminalEnd {
            out += "$"
        }
        return out
    }

    public static func sanitizeDomainWildcard(_ domain: String) -> String? {
        var clean = domain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix("*.") {
            clean.removeFirst(2)
        }
        while clean.hasPrefix("*") {
            clean.removeFirst()
        }
        clean = clean.trimmingCharacters(in: Self.dotAndSpaceCharacterSet)
        guard !clean.isEmpty,
              !clean.contains("*"),
              clean.contains("."),
              !clean.contains(".."),
              clean.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x2E }) else {
            return nil
        }
        return "*\(clean)"
    }

    private static func mapDNRResourceTypes(_ types: [String]) -> [String] {
        var mapped: Set<String> = []
        for t in types {
            switch t {
            case "script": mapped.insert("script")
            case "image": mapped.insert("image")
            case "stylesheet": mapped.insert("style-sheet")
            case "media": mapped.insert("media")
            case "font": mapped.insert("font")
            case "popup": mapped.insert("popup")
            case "xmlhttprequest", "ping", "other", "websocket": mapped.insert("raw")
            case "sub_frame", "main_frame": mapped.insert("document")
            default: break
            }
        }
        return Array(mapped).sorted()
    }

    private static func expandFrameLoadContextTriggers(
        from baseTrigger: [String: Any],
        rawResourceTypes: [String]?
    ) -> [[String: Any]] {
        guard let rawResourceTypes else { return [baseTrigger] }
        let hasSubFrame = rawResourceTypes.contains("sub_frame")
        let hasMainFrame = rawResourceTypes.contains("main_frame")
        guard hasSubFrame != hasMainFrame,
              let mapped = baseTrigger["resource-type"] as? [String],
              mapped.contains("document") else {
            return [baseTrigger]
        }
        let frameContext = hasSubFrame ? ["child-frame"] : ["top-frame"]
        if mapped.count == 1 {
            var trig = baseTrigger
            trig["load-context"] = frameContext
            return [trig]
        }
        // Keep non-document resource types unscoped so `["script", "sub_frame"]` still blocks top-frame scripts.
        var nonDocTrig = baseTrigger
        nonDocTrig["resource-type"] = mapped.filter { $0 != "document" }.sorted()
        var docTrig = baseTrigger
        docTrig["resource-type"] = ["document"]
        docTrig["load-context"] = frameContext
        return [nonDocTrig, docTrig]
    }
}