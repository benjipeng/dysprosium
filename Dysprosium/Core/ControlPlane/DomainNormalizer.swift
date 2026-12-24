import Darwin
import Foundation

/// Pure, thread-safe (`Sendable`) domain normalization, compound-PSL eTLD+1 extraction,
/// and `domain.*` wildcard-TLD matching utilities shared across filter compilation,
/// popup defense, and session host tracking.
public enum DomainNormalizer: Sendable {
    private static let siteRuleHostTrimSet = CharacterSet(charactersIn: "[] \t\r\n.")
    private static let ruleMatchHostTrimSet = CharacterSet(charactersIn: "[] .")
    private static let dotCharacterSet = CharacterSet(charactersIn: ".")

    private static let compoundPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk", "nhs.uk", "police.uk", "sch.uk",
        "mod.uk", "ltd.uk", "plc.uk",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "ed.jp", "gr.jp", "lg.jp",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "csiro.au", "id.au",
        "com.tw", "org.tw", "edu.tw", "gov.tw", "net.tw", "idv.tw",
        "com.hk", "org.hk", "edu.hk", "gov.hk", "net.hk", "idv.hk",
        "co.kr", "or.kr", "ac.kr", "go.kr", "mil.kr", "ne.kr",
        "com.sg", "org.sg", "net.sg", "gov.sg", "edu.sg",
        "co.th", "ac.th", "go.th", "or.th", "in.th",
        "com.pl", "net.pl", "org.pl", "edu.pl", "gov.pl",
        "co.at", "or.at", "gv.at", "ac.at",
        "com.es", "nom.es", "org.es", "edu.es", "gob.es",
        "com.pt", "edu.pt", "org.pt", "gov.pt",
        "com.br", "net.br", "org.br", "gov.br", "edu.br",
        "com.mx", "org.mx", "edu.mx", "gob.mx",
        "co.in", "net.in", "org.in", "gov.in", "ac.in", "edu.in",
        "co.nz", "net.nz", "org.nz", "gov.nz", "ac.nz",
        "co.za", "org.za", "gov.za", "ac.za", "net.za",
        "com.tr", "org.tr", "net.tr", "gov.tr", "edu.tr",
        "com.ua", "org.ua", "net.ua", "gov.ua",
        "co.il", "org.il", "net.il", "ac.il", "gov.il",
        "com.ar", "org.ar", "net.ar", "gov.ar",
        "com.co", "org.co", "net.co", "edu.co", "gov.co",
        "com.pe", "org.pe", "net.pe", "edu.pe", "gov.pe",
        "com.vn", "net.vn", "org.vn", "edu.vn", "gov.vn",
        "co.id", "or.id", "web.id", "go.id", "ac.id",
        "com.my", "net.my", "org.my", "edu.my", "gov.my",
        "com.ph", "org.ph", "net.ph", "edu.ph", "gov.ph",
        "com.pk", "net.pk", "org.pk", "edu.pk", "gov.pk"
    ]

    /// Multi-tenant hosting and dynamic-DNS suffixes where each subdomain belongs to an independent
    /// tenant and must never share cookies, site rules, or vault credentials with sibling subdomains.
    private static let multiTenantPublicSuffixes: Set<String> = [
        // 2-label multi-tenant suffixes
        "github.io", "gitlab.io", "pages.dev", "workers.dev", "vercel.app", "netlify.app",
        "netlify.com", "web.app", "firebaseapp.com", "herokuapp.com", "onrender.com",
        "fly.dev", "appspot.com", "blogspot.com", "blogspot.de", "blogspot.jp", "blogspot.fr",
        "blogspot.ca", "blogspot.in", "cloudfront.net", "azurewebsites.net", "azureedge.net",
        "duckdns.org", "ddns.net", "no-ip.org", "ts.net", "ngrok-free.app", "ngrok.io",
        "ngrok.app", "trycloudflare.com", "eu.org", "js.org", "deno.dev", "railway.app",
        "replit.app", "repl.co", "glitch.me", "surge.sh", "bitbucket.io", "sourceforge.io",
        "codeberg.page", "githubpreview.dev", "myshopify.com", "notion.site", "webflow.io",
        "wixsite.com", "carrd.co", "streamlit.app", "hf.space", "run.app", "cloudfunctions.net",
        // 3-label multi-tenant suffixes
        "blogspot.co.uk", "blogspot.com.au", "s3.amazonaws.com", "s3-website.amazonaws.com"
    ]

    /// Normalizes a hostname for user-facing per-site toggles (bypass list, Dark Reader, site rules)
    /// by lowercasing, stripping outer dots/brackets, and removing redundant `www.`/`m.`/`mobile.` prefixes.
    public static func normalizeSiteRuleHost(_ rawHost: String?) -> String? {
        guard let rawHost else { return nil }
        let trimmed = rawHost.trimmingCharacters(in: siteRuleHostTrimSet)
        guard !trimmed.isEmpty else { return nil }
        let normalized = LiveContainerEnvironment.HostNormalizer.normalize(trimmed)
            .trimmingCharacters(in: dotCharacterSet)
        return normalized.isEmpty ? nil : normalized
    }

    /// Normalizes a hostname for filter-rule matching (`##+js`, `##`, `#@#`, `$generichide`, `$popup`)
    /// while preserving `www.`, `m.`, and `mobile.` labels so host-pinned rules match accurately.
    public static func normalizeRuleMatchHost(_ rawHost: String?) -> String? {
        guard let rawHost else { return nil }
        let cleaned = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: ruleMatchHostTrimSet)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Returns `true` if a two-label suffix (e.g. `"co.uk"`, `"com.cn"`) is a known compound public suffix.
    public static func isCompoundPublicSuffix(_ twoLabelSuffix: String) -> Bool {
        compoundPublicSuffixes.contains(twoLabelSuffix.lowercased())
    }

    /// Returns `true` if a suffix (e.g. `"github.io"`, `"blogspot.co.uk"`, `"s3.amazonaws.com"`)
    /// is a known multi-tenant public suffix where subdomains are isolated tenants.
    public static func isMultiTenantPublicSuffix(_ suffix: String) -> Bool {
        guard let clean = normalizeRuleMatchHost(suffix) else { return false }
        return multiTenantPublicSuffixes.contains(clean)
    }

    /// Computes the registrable eTLD+1 domain using compound-PSL and multi-tenant suffix awareness
    /// (e.g. `accounts.shop.co.uk` -> `shop.co.uk`, `attacker.github.io` -> `attacker.github.io`,
    /// `attacker.blogspot.co.uk` -> `attacker.blogspot.co.uk`).
    public static func registrableDomain(for host: String) -> String {
        guard let clean = normalizeRuleMatchHost(host) else { return "" }
        if clean == "localhost" || clean.contains(":") || isIPv4Literal(clean) {
            return clean
        }

        // Fast zero-array path when there are no consecutive dots in the trailing labels.
        let utf8 = clean.utf8
        let dotByte = UInt8(ascii: ".")
        var idx = utf8.endIndex
        var dotCount = 0
        var lastTwoStart: String.UTF8View.Index?
        var lastThreeStart: String.UTF8View.Index?
        var lastFourStart: String.UTF8View.Index?
        var prevWasDot = false
        var hasDoubleDotInTail = false

        while idx > utf8.startIndex {
            let prev = utf8.index(before: idx)
            if utf8[prev] == dotByte {
                if prevWasDot {
                    hasDoubleDotInTail = true
                    break
                }
                prevWasDot = true
                dotCount += 1
                if dotCount == 2 {
                    lastTwoStart = idx
                } else if dotCount == 3 {
                    lastThreeStart = idx
                } else if dotCount == 4 {
                    lastFourStart = idx
                    break
                }
            } else {
                prevWasDot = false
            }
            idx = prev
        }

        if !hasDoubleDotInTail {
            guard dotCount >= 1 else { return clean }
            guard let secondStart = lastTwoStart else {
                // Exactly 1 dot -> 2 labels -> whole host is already eTLD+1.
                return clean
            }
            // Check 3-label multi-tenant suffixes before 2-label compound suffixes so
            // `attacker.blogspot.co.uk` resolves to `attacker.blogspot.co.uk` rather than `blogspot.co.uk`,
            // and bare `s3.amazonaws.com` stays intact rather than collapsing to `amazonaws.com`.
            if let thirdStart = lastThreeStart {
                let lastThree = String(clean[thirdStart...])
                if multiTenantPublicSuffixes.contains(lastThree) {
                    if let fourthStart = lastFourStart {
                        return String(clean[fourthStart...])
                    }
                    return clean
                }
            } else if multiTenantPublicSuffixes.contains(clean) {
                return clean
            }
            let lastTwo = String(clean[secondStart...])
            if compoundPublicSuffixes.contains(lastTwo) || multiTenantPublicSuffixes.contains(lastTwo) {
                if let thirdStart = lastThreeStart {
                    return String(clean[thirdStart...])
                }
                return clean
            }
            return lastTwo
        }

        let labels = clean.split(separator: ".")
        guard labels.count >= 2 else { return clean }
        if labels.count >= 3 {
            let lastThree = labels.suffix(3).joined(separator: ".")
            if multiTenantPublicSuffixes.contains(lastThree) {
                return labels.count >= 4 ? labels.suffix(4).joined(separator: ".") : clean
            }
        }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if labels.count >= 3 && (compoundPublicSuffixes.contains(lastTwo) || multiTenantPublicSuffixes.contains(lastTwo)) {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    /// Returns `true` when two hostnames share the same non-empty registrable eTLD+1 domain.
    public static func sharesRegistrableDomain(_ lhs: String, _ rhs: String) -> Bool {
        let leftDom = registrableDomain(for: lhs)
        let rightDom = registrableDomain(for: rhs)
        return !leftDom.isEmpty && leftDom == rightDom
    }

    /// Matches a hostname against either a concrete domain (exact or subdomain) or an AdGuard/uBO
    /// `domain.*` wildcard-TLD pattern (e.g. `viprow.*` matches `viprow.nu` and `www.viprow.co.uk`
    /// without matching `evil-viprow.com` or `viprow.evil.com`).
    public static func host(_ host: String, matchesWildcardTLD pattern: String) -> Bool {
        guard let cleanHost = normalizeRuleMatchHost(host) else { return false }
        var cleanPattern = pattern
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        while cleanPattern.hasPrefix("*.") {
            cleanPattern.removeFirst(2)
        }
        guard !cleanPattern.isEmpty else { return false }

        if !cleanPattern.hasSuffix(".*") {
            let exact = cleanPattern.trimmingCharacters(in: dotCharacterSet)
            guard !exact.isEmpty, !exact.contains("*") else { return false }
            return stemMatchesPrefix(cleanHost[...], prefix: exact)
        }

        let prefix = String(cleanPattern.dropLast(2)).trimmingCharacters(in: dotCharacterSet)
        guard !prefix.isEmpty, !prefix.contains("*"), !prefix.contains("..") else { return false }

        if !cleanHost.contains("..") {
            guard let lastDot = cleanHost.lastIndex(of: ".") else { return false }
            let stemOne = cleanHost[..<lastDot]
            if stemMatchesPrefix(stemOne, prefix: prefix) {
                return true
            }
            if let prevDot = cleanHost[..<lastDot].lastIndex(of: ".") {
                let twoLabelStart = cleanHost.index(after: prevDot)
                let twoLabel = String(cleanHost[twoLabelStart...])
                if compoundPublicSuffixes.contains(twoLabel) {
                    let stemTwo = cleanHost[..<prevDot]
                    if stemMatchesPrefix(stemTwo, prefix: prefix) {
                        return true
                    }
                }
            }
            return false
        }

        let hostLabels = cleanHost.split(separator: ".")
        let prefixLabels = prefix.split(separator: ".")
        guard !prefixLabels.isEmpty, hostLabels.count > prefixLabels.count else { return false }

        let maxStart = hostLabels.count - prefixLabels.count - 1
        guard maxStart >= 0 else { return false }

        for start in 0...maxStart {
            if hostLabels[start..<(start + prefixLabels.count)].elementsEqual(prefixLabels) {
                let suffixStart = start + prefixLabels.count
                let suffixCount = hostLabels.count - suffixStart
                if suffixCount == 1 {
                    return true
                }
                if suffixCount == 2 {
                    let twoLabel = "\(hostLabels[suffixStart]).\(hostLabels[suffixStart + 1])"
                    if compoundPublicSuffixes.contains(twoLabel) {
                        return true
                    }
                }
            }
        }
        return false
    }

    @inline(__always)
    private static func stemMatchesPrefix(_ stem: Substring, prefix: String) -> Bool {
        if stem == prefix { return true }
        let sUTF8 = stem.utf8
        let pUTF8 = prefix.utf8
        guard sUTF8.count > pUTF8.count, stem.hasSuffix(prefix) else { return false }
        let dotIdx = sUTF8.index(sUTF8.endIndex, offsetBy: -pUTF8.count - 1)
        return sUTF8[dotIdx] == UInt8(ascii: ".")
    }

    private static func isIPv4Literal(_ host: String) -> Bool {
        var addr = in_addr()
        return host.withCString { inet_pton(AF_INET, $0, &addr) } == 1
    }
}
