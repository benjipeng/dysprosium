import Foundation
import WebKit
import XCTest
@testable import Dysprosium

final class ShieldP0Tests: XCTestCase {

    @MainActor
    private func makeOfflineBlocker(
        in directory: URL,
        filterPayload: String,
        subscriptionID: String = "ubo-unbreak",
        isTrusted: Bool = true
    ) async throws -> CleanroomContentBlocker {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date()
        let subs: [FilterSubscription] = CleanroomContentBlocker.defaultCommunitySubscriptions.map { seed in
            var copy = seed
            if seed.id == subscriptionID {
                copy.isEnabled = true
                copy.lastSyncedAt = now
                copy.isTrusted = isTrusted
            } else {
                copy.isEnabled = false
            }
            return copy
        }
        try JSONEncoder().encode(subs).write(to: directory.appendingPathComponent("subscriptions.json"))
        try Data(filterPayload.utf8).write(to: directory.appendingPathComponent("\(subscriptionID).cache"))
        let blocker = CleanroomContentBlocker(storageDirectory: directory)
        _ = await blocker.ensureCompiledLists()
        return blocker
    }

    // MARK: - 1. DomainNormalizer & Compound-PSL Registrable Domain

    @MainActor
    func testDomainNormalizerPreservesVsStripsPrefixesCompoundPSLAndWildcardTLD() {
        // Site-rule host strips www./m./mobile.; rule-match host preserves them.
        XCTAssertEqual(DomainNormalizer.normalizeSiteRuleHost("WWW.YouTube.COM."), "youtube.com")
        XCTAssertEqual(DomainNormalizer.normalizeSiteRuleHost("m.example.com"), "example.com")
        XCTAssertEqual(DomainNormalizer.normalizeRuleMatchHost("WWW.YouTube.COM."), "www.youtube.com")
        XCTAssertEqual(DomainNormalizer.normalizeRuleMatchHost("m.example.com."), "m.example.com")
        XCTAssertNil(DomainNormalizer.normalizeRuleMatchHost("   ...  "))
        XCTAssertNil(DomainNormalizer.normalizeSiteRuleHost(nil))

        // Compound public suffixes (.co.uk, .com.cn, .com.au, .co.jp, .com.br)
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "www.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "evil.co.uk"), "evil.co.uk")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "cdn.video.sina.com.cn"), "sina.com.cn")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "shop.rakuten.co.jp"), "rakuten.co.jp")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "localhost"), "localhost")

        XCTAssertTrue(DomainNormalizer.sharesRegistrableDomain("a.bbc.co.uk", "www.bbc.co.uk"))
        XCTAssertFalse(DomainNormalizer.sharesRegistrableDomain("bbc.co.uk", "evil.co.uk"))
        XCTAssertFalse(DomainNormalizer.sharesRegistrableDomain("site.com.cn", "ad.com.cn"))
        XCTAssertTrue(DomainNormalizer.sharesRegistrableDomain("m.site.com.cn", "api.site.com.cn"))

        // CleanroomWebKitSession.sharesBaseDomain delegates to compound-PSL DomainNormalizer
        XCTAssertFalse(
            CleanroomWebKitSession.sharesBaseDomain(
                URL(string: "https://evil.co.uk/pop")!,
                with: URL(string: "https://www.bbc.co.uk/news")
            )
        )
        XCTAssertTrue(
            CleanroomWebKitSession.sharesBaseDomain(
                URL(string: "https://login.bbc.co.uk/auth")!,
                with: URL(string: "https://www.bbc.co.uk/news")
            )
        )

        // Wildcard TLD (`domain.*`) matching
        XCTAssertTrue(DomainNormalizer.host("viprow.nu", matchesWildcardTLD: "viprow.*"))
        XCTAssertTrue(DomainNormalizer.host("www.viprow.co.uk", matchesWildcardTLD: "viprow.*"))
        XCTAssertTrue(DomainNormalizer.host("cdn.viprow.icu", matchesWildcardTLD: "viprow.*"))
        XCTAssertFalse(DomainNormalizer.host("evil-viprow.com", matchesWildcardTLD: "viprow.*"))
        XCTAssertFalse(DomainNormalizer.host("viprow.evil.com", matchesWildcardTLD: "viprow.*"))
        XCTAssertTrue(DomainNormalizer.host("sub.example.com", matchesWildcardTLD: "example.com"))
        XCTAssertFalse(DomainNormalizer.host("notexample.com", matchesWildcardTLD: "example.com"))
    }

    // MARK: - 2. Compiler P0 Guarantees (Non-Truncating Scan, $badfilter, #@#, $generichide, $popup, Wildcards, Trust Gate)

    func testCompilerNonTruncatingScanPastMaxRulesPreservesTailExceptionsAndScriptlets() {
        var lines: [String] = []
        for i in 0..<50 {
            lines.append("||ad-net-\(i).test^$third-party")
        }
        lines.append(contentsOf: [
            "@@||tail-safe.test^$third-party",
            "@@||tail-gh.test^$generichide",
            "||tail-pop.test^$popup,third-party",
            "||ad-net-0.test^$third-party,badfilter",
            "tail-script.test##+js(set, __tailScriptletOK, true)"
        ])

        let buckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(lines.joined(separator: "\n"), maxRules: 10)
        // Network block rules are capped at 10 (minus the 1 badfiltered rule -> 9),
        // while ALL tail allows, host flags, popup rules, badfilter keys, and scriptlets survive!
        XCTAssertLessThanOrEqual(buckets.blockAndCosmeticRules.count, 10)
        XCTAssertEqual(buckets.allowRules.count, 1, "Tail allow rule past maxRules must not be dropped")
        XCTAssertTrue(buckets.hostFlagEntries.contains { $0.domain == "tail-gh.test" && $0.flags.generichide })
        XCTAssertTrue(buckets.popupRules.contains { !$0.isAllow && $0.urlPattern.contains("tail-pop.test") })
        XCTAssertTrue(buckets.scriptletRules.contains { $0.positiveDomains.contains("tail-script.test") && $0.primitive == "set-constant" })
        // Verify $badfilter subtracted ad-net-0.test
        let hasBadfilteredBlock = buckets.blockAndCosmeticRules.contains { rule in
            let urlFilter = (rule["trigger"] as? [String: Any])?["url-filter"] as? String ?? ""
            return urlFilter.contains("ad-net-0")
        }
        XCTAssertFalse(hasBadfilteredBlock, "Tail $badfilter rule must subtract matching earlier block rule")
    }

    func testCompilerTwoPassBadfilterAndDomainCosmeticExceptionsAndWildcardPreservation() {
        let primaryList = """
        ||blocked-keep.test^$third-party
        ||blocked-cancel.test^$third-party
        @@||gh-cancel.test^$generichide
        @@||gh-keep.test^$generichide
        ||pop-cancel.test^$popup
        ##.pub_300x250
        ##.unexcepted-global-ad
        site-a.test##.promo-box
        site-a.test##.real-ad
        good-sibling.test,wild-sibling.*##.mixed-banner
        ||sub.example.*^$domain=sub.example.*
        """
        let overrideList = """
        ||blocked-cancel.test^$third-party,badfilter
        @@||gh-cancel.test^$generichide,badfilter
        ||pop-cancel.test^$popup,badfilter
        myvidster.test#@#.pub_300x250
        site-a.test#@#.promo-box
        """

        var primary = WebKitRuleCompiler.parseABPFilterTextToBuckets(primaryList)
        let override = WebKitRuleCompiler.parseABPFilterTextToBuckets(overrideList)

        WebKitRuleCompiler.applyBadfilters(override.badfilterKeys, to: &primary)

        // 1. Cross-list $badfilter subtraction
        let remainingFilters = primary.blockAndCosmeticRules.compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        XCTAssertTrue(remainingFilters.contains { $0.contains("blocked-keep") })
        XCTAssertFalse(remainingFilters.contains { $0.contains("blocked-cancel") })
        XCTAssertTrue(primary.hostFlagEntries.contains { $0.domain == "gh-keep.test" && $0.flags.generichide })
        XCTAssertFalse(primary.hostFlagEntries.contains { $0.domain == "gh-cancel.test" })
        XCTAssertFalse(primary.popupRules.contains { $0.urlPattern.contains("pop-cancel.test") })

        // 2. Mixed `concrete,foo.*` cosmetic preserves concrete sibling `good-sibling.test`
        let hasMixedSibling = primary.blockAndCosmeticRules.contains { rule in
            let ifDomains = (rule["trigger"] as? [String: Any])?["if-domain"] as? [String] ?? []
            let sel = (rule["action"] as? [String: Any])?["selector"] as? String ?? ""
            return ifDomains.contains("*good-sibling.test") && sel.contains(".mixed-banner")
        }
        XCTAssertTrue(hasMixedSibling, "Mixed `concrete,foo.*` cosmetic rule must preserve concrete sibling domains")

        // 3. `sanitizeDomainWildcard` must NEVER mangle `sub.example.*` into `*sub.example`
        let hasMangledWildcard = primary.blockAndCosmeticRules.contains { rule in
            let ifDomains = (rule["trigger"] as? [String: Any])?["if-domain"] as? [String] ?? []
            return ifDomains.contains("*sub.example")
        }
        XCTAssertFalse(hasMangledWildcard, "`sub.example.*` must never be mangled into `*sub.example`")

        // 4. Intra-list `#@#` subtraction & global `unless-domain` emission
        let combined = WebKitRuleCompiler.parseABPFilterTextToBuckets(primaryList + "\n" + overrideList)
        let siteASelectors = combined.blockAndCosmeticRules.compactMap { rule -> String? in
            let ifDomains = (rule["trigger"] as? [String: Any])?["if-domain"] as? [String] ?? []
            guard ifDomains.contains("*site-a.test") else { return nil }
            return (rule["action"] as? [String: Any])?["selector"] as? String
        }.joined(separator: ",")
        XCTAssertTrue(siteASelectors.contains(".real-ad"))
        XCTAssertFalse(siteASelectors.contains(".promo-box"), "Domain-scoped `#@#` must subtract matching domain `##` selector")

        let hasUnlessGlobalBait = combined.blockAndCosmeticRules.contains { rule in
            let unlessDomains = (rule["trigger"] as? [String: Any])?["unless-domain"] as? [String] ?? []
            let sel = (rule["action"] as? [String: Any])?["selector"] as? String ?? ""
            return unlessDomains.contains("*myvidster.test") && sel == ".pub_300x250"
        }
        XCTAssertTrue(hasUnlessGlobalBait, "Global bait selector exempted via `host#@#sel` must emit `unless-domain` rule")
    }

    func testCompilerLargeDomainCapsAndTrustedScriptletGateAndCanonicalP0Primitives() throws {
        // 1. >500 scriptlet domains & >200 cosmetic domains (split across DFA rules)
        let scriptletDomains = (0..<650).map { "s\($0).test" }.joined(separator: ",")
        let cosmeticDomains = (0..<260).map { "c\($0).test" }.joined(separator: ",")
        let bigFilter = """
        \(scriptletDomains)##+js(set, __bigScriptletFlag, true)
        \(cosmeticDomains)##.big-ad-slot
        """
        let bigBuckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(bigFilter)
        XCTAssertEqual(bigBuckets.scriptletRules.first?.positiveDomains.count, 650)
        let cosmeticChunks = bigBuckets.blockAndCosmeticRules.filter { rule in
            let sel = (rule["action"] as? [String: Any])?["selector"] as? String ?? ""
            return sel.contains(".big-ad-slot")
        }
        XCTAssertGreaterThanOrEqual(cosmeticChunks.count, 2, "Cosmetic rules with >200 domains should split cleanly across DFA rules")

        // 2. Trusted scriptlet gate (`allowTrustedScriptlets: false` blocks `trusted-*` while keeping safe primitives)
        let mixedScriptlets = """
        gate.test##+js(set, safeFlag, true)
        gate.test##+js(prevent-fab-3.2.0)
        gate.test##+js(trusted-set-constant, trustedFlag, true)
        gate.test#%#//scriptlet('trusted-set-cookie-reload', 'cmp', '1')
        gate.test#%#//scriptlet('trusted-set-attr', 'body', 'data-ok', '1')
        """
        let trustedBuckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(mixedScriptlets, allowTrustedScriptlets: true)
        let untrustedBuckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(mixedScriptlets, allowTrustedScriptlets: false)
        XCTAssertEqual(trustedBuckets.scriptletRules.count, 5)
        XCTAssertEqual(untrustedBuckets.scriptletRules.count, 2)
        XCTAssertFalse(untrustedBuckets.scriptletRules.contains { WebKitRuleCompiler.isTrustedScriptletPrimitive($0.primitive) })

        // 3. Backward-compatible `FilterSubscription.isTrusted` decoding (missing key defaults to `isBuiltInSeed`)
        let legacyBuiltInJSON = Data(#"""
        {
          "id": "legacy-seed",
          "title": "Seed",
          "subtitle": "Sub",
          "sourceURL": "https://example.com/seed.txt",
          "category": "Ads & Trackers",
          "format": "abpFilterList",
          "maxRuleBudget": 10000,
          "isEnabled": true,
          "isBuiltInSeed": true,
          "compiledRuleCount": 0
        }
        """#.utf8)
        let legacyCustomJSON = Data(#"""
        {
          "id": "custom-1234",
          "title": "Custom",
          "subtitle": "Sub",
          "sourceURL": "https://example.com/custom.txt",
          "category": "Custom List",
          "format": "abpFilterList",
          "maxRuleBudget": 10000,
          "isEnabled": true,
          "isBuiltInSeed": false,
          "compiledRuleCount": 0
        }
        """#.utf8)
        let decodedSeed = try JSONDecoder().decode(FilterSubscription.self, from: legacyBuiltInJSON)
        let decodedCustom = try JSONDecoder().decode(FilterSubscription.self, from: legacyCustomJSON)
        XCTAssertTrue(decodedSeed.isTrusted)
        XCTAssertFalse(decodedCustom.isTrusted)

        // 4. All new P0 scriptlet canonical aliases
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("prevent-fab-3.2.0"), "prevent-fab-3.2.0")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("nofab.js"), "prevent-fab-3.2.0")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("prevent-bab"), "prevent-bab")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("nobab"), "prevent-bab")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("trusted-set-cookie-reload"), "trusted-set-cookie-reload")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("set-attr"), "set-attr")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("trusted-set-attr"), "trusted-set-attr")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("spoof-css"), "spoof-css")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("noeval"), "noeval-if")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("prevent-constructor"), "prevent-constructor")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("prevent-navigation"), "prevent-navigation")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("prevent-refresh"), "prevent-refresh")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("google-ima3"), "google-ima3")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("googletagservices-gpt"), "googletagservices-gpt")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("trusted-set-constant"), "trusted-set-constant")
        XCTAssertEqual(WebKitRuleCompiler.canonicalizeScriptletPrimitive("trusted-set"), "trusted-set-constant")
    }

    // MARK: - 3. CleanroomContentBlocker CosmeticTier & Popup Evaluation

    @MainActor
    func testCosmeticTierAndPopupEvaluationWithWildcardTLDAndAllowPrecedence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p0-tier-pop-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = """
        ||ad-network.test^$third-party
        ##.global-bait-box
        gh.test##.site-only-banner
        @@||gh.test^$generichide
        @@||eh.test^$elemhide
        @@||sh.test^$specifichide
        @@||tube.*^$generichide
        @@||www.pinned.test^$generichide
        ||popcash.test^$popup,third-party
        ||partner.test^$popup
        @@||partner.test^$popup,domain=pepper.*
        ||*$popup,third-party,domain=vid.*
        """
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: payload)

        // CosmeticTier checks (including wildcard TLD and www.-pinned host)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "normal.test"), .full)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "gh.test"), .specificOnly)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "eh.test"), .none)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "sh.test"), .genericOnly)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "www.tube.icu"), .specificOnly)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "tube.co.uk"), .specificOnly)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "evil-tube.com"), .full)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "www.pinned.test"), .specificOnly)
        XCTAssertEqual(blocker.cosmeticTier(forHost: "pinned.test"), .full)

        // Popup evaluation (block, thirdParty scoping, wildcard source domain, allow > block)
        XCTAssertEqual(
            blocker.evaluatePopup(
                targetURL: URL(string: "https://popcash.test/go")!,
                sourceURL: URL(string: "https://normal.test/watch")!,
                isThirdParty: true
            ),
            .block
        )
        XCTAssertEqual(
            blocker.evaluatePopup(
                targetURL: URL(string: "https://popcash.test/account")!,
                sourceURL: URL(string: "https://popcash.test/home")!,
                isThirdParty: false
            ),
            .noMatch
        )
        XCTAssertEqual(
            blocker.evaluatePopup(
                targetURL: URL(string: "https://random-ad.test/click")!,
                sourceURL: URL(string: "https://www.vid.icu/v/1")!,
                isThirdParty: true
            ),
            .block
        )
        XCTAssertEqual(
            blocker.evaluatePopup(
                targetURL: URL(string: "https://partner.test/offer")!,
                sourceURL: URL(string: "https://www.pepper.pl/deal")!,
                isThirdParty: true
            ),
            .allow,
            "Explicit `@@...$popup,domain=pepper.*` exception must override matching `$popup` block rule"
        )
        XCTAssertEqual(
            blocker.evaluatePopup(
                targetURL: URL(string: "https://partner.test/offer")!,
                sourceURL: URL(string: "https://other.test/page")!,
                isThirdParty: true
            ),
            .block
        )
    }

    // MARK: - 4. Real WKWebView: New P0 Scriptlets & `no-cors` Request Defuser

    @MainActor
    func testNewP0ScriptletsAndNoCorsRequestDefuserExecuteInRealWKWebView() async throws {
        let filterText = """
        p0suite.test##+js(prevent-fab-3.2.0)
        p0suite.test##+js(prevent-bab)
        p0suite.test##+js(trusted-set-constant, __trustedPayload, {"ok":1})
        p0suite.test##+js(set-attr, #player-box, data-ready, true)
        p0suite.test##+js(spoof-css, .bait-ad, display, block)
        p0suite.test##+js(noeval)
        p0suite.test##+js(prevent-constructor, RegExp, hostileBaitPattern)
        p0suite.test##+js(google-ima3)
        p0suite.test##+js(googletagservices-gpt)
        """
        let buckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(filterText, allowTrustedScriptlets: true)
        XCTAssertEqual(buckets.scriptletRules.count, 9)

        let runtimeJS = BrowserInjectedScripts.buildScriptletRuntimeScript(rules: buckets.scriptletRules)
        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: BrowserInjectedScripts.genericAntiAdblockDefuser, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: runtimeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 480, height: 400), configuration: config)
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <style>.bait-ad { display: none !important; }</style>
        </head>
        <body>
            <div id="player-box"></div>
            <div class="bait-ad"></div>
            <script>
            let fabNotDetected = false;
            let fabStringEvent = false;
            let sniffCalled = false;
            if (window.fuckAdBlock) {
                window.fuckAdBlock.on(false, function() { fabNotDetected = true; });
                window.fuckAdBlock.on('notDetected', function() { fabStringEvent = true; });
            }
            if (window.sniffAdBlock) {
                window.sniffAdBlock.onNotDetected(function() { sniffCalled = true; });
            }
            let fabCallableOK = false;
            try {
                const instA = new window.FuckAdBlock();
                const instB = window.FuckAdBlock();
                fabCallableOK = Boolean(instA && instB);
            } catch (_) {}

            let babNotDetected = false;
            if (window.blockAdBlock) {
                window.blockAdBlock.onNotDetected(function() { babNotDetected = true; });
            }

            let ctorAborted = false;
            let ctorCleanOK = false;
            try {
                new RegExp('hostileBaitPattern');
            } catch (_) {
                ctorAborted = true;
            }
            try {
                ctorCleanOK = (new RegExp('clean')).test('clean');
            } catch (_) {}

            const evalResult = window.eval('40 + 2');
            const hasIma = Boolean(window.google && window.google.ima && typeof window.google.ima.AdsLoader === 'function');
            const hasGpt = Boolean(window.googletag && typeof window.googletag.pubads === 'function');

            // Verify `genericAntiAdblockDefuser` handles `new Request(url, { mode: 'no-cors' })`
            let noCorsReqOK = false;
            const origFetch = window.fetch;
            window.fetch = function(input, init) {
                return origFetch.call(this, input, init);
            };
            Promise.resolve().then(function() {
                return fetch(new Request('http://127.0.0.1:1/bait.js', { mode: 'no-cors' }));
            }).then(function(res) {
                noCorsReqOK = Boolean(res && res.status === 200);
            }).catch(function() {
                noCorsReqOK = false;
            }).finally(function() {
                setTimeout(function() {
                    const box = document.getElementById('player-box');
                    const bait = document.querySelector('.bait-ad');
                    window.__p0Report = {
                        fabNotDetected: fabNotDetected,
                        fabStringEvent: fabStringEvent,
                        sniffCalled: sniffCalled,
                        fabCallableOK: fabCallableOK,
                        babNotDetected: babNotDetected,
                        attrSet: Boolean(box && box.getAttribute('data-ready') === 'true'),
                        cssSpoofed: Boolean(bait && getComputedStyle(bait).display === 'block'),
                        evalBlocked: evalResult === undefined,
                        ctorAborted: ctorAborted && ctorCleanOK,
                        hasIma: hasIma,
                        hasGpt: hasGpt,
                        trustedConst: Boolean(window.__trustedPayload && window.__trustedPayload.ok === 1),
                        noCorsReqOK: noCorsReqOK
                    };
                }, 80);
            });
            </script>
        </body>
        </html>
        """
        wv.loadHTMLString(html, baseURL: URL(string: "https://p0suite.test/watch"))

        var reportJSON = ""
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(75))
            reportJSON = (try? await wv.evaluateJavaScript("JSON.stringify(window.__p0Report || null)") as? String) ?? ""
            if !reportJSON.isEmpty && reportJSON != "null" {
                break
            }
        }
        let data = try XCTUnwrap(reportJSON.data(using: .utf8))
        let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Bool])
        for (key, passed) in report {
            XCTAssertTrue(passed, "P0 scriptlet check '\(key)' failed in report: \(reportJSON)")
        }
        XCTAssertEqual(report.count, 13)
    }

    // MARK: - 5. Real WKWebView: `www.` Host-Pinned Scriptlet & Surgical CosmeticTier Switching

    @MainActor
    func testWWWHostPinnedScriptletAndSurgicalCosmeticTierTransitionPreserveUserScripts() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p0-runtime-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = """
        ||tracker-ad.test^$third-party
        ##.global-bait-banner
        gh-site.test##.specific-site-ad
        www.pinned-site.test##+js(set, __wwwPinnedSentinel, true)
        @@||gh-site.test^$generichide
        @@||eh-site.test^$elemhide
        """
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: payload)

        // 1. Verify `www.`-pinned scriptlet executes on `www.pinned-site.test` (and NOT on bare `pinned-site.test`)
        let session = CleanroomWebKitSession(id: UUID(), isPrivate: false, contentBlocker: blocker)
        defer { session.teardown() }
        session.setShieldEnabled(true)
        let wv = session.ensureWebView()
        session.syncContentBlockerForHostNavigation("www.pinned-site.test")
        wv.loadHTMLString(
            "<!DOCTYPE html><html><body><script>window.__seen = (window.__wwwPinnedSentinel === true);</script></body></html>",
            baseURL: URL(string: "https://www.pinned-site.test/watch")
        )
        var seenWWW: Bool?
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(60))
            if let v = try? await wv.evaluateJavaScript("window.__seen") as? Bool {
                seenWWW = v
                break
            }
        }
        XCTAssertEqual(seenWWW, true, "`www.`-pinned scriptlet must fire on `www.pinned-site.test` without being stripped")
        XCTAssertNil(blocker.scriptletSource(forHost: "pinned-site.test"))

        // 2. Verify surgical CosmeticTier transitions (`normal.test` -> `gh-site.test` -> `eh-site.test` -> `normal.test`)
        //    add/remove ONLY cosmetic rule lists and NEVER wipe `WKUserScript` instances!
        session.syncContentBlockerForHostNavigation("normal.test")
        let baselineScriptIDs = wv.configuration.userContentController.userScripts.map(ObjectIdentifier.init)
        XCTAssertEqual(session.lastAppliedCosmeticTier, .full)
        XCTAssertGreaterThan(session.attachedNetworkRuleListCount, 0)
        XCTAssertGreaterThan(session.attachedGenericCosmeticRuleListCount, 0)
        XCTAssertGreaterThan(session.attachedSpecificCosmeticRuleListCount, 0)

        // Transition to `$generichide` host: removes ONLY generic cosmetic list; keeps network, specific, and user scripts!
        session.syncContentBlockerForHostNavigation("gh-site.test")
        XCTAssertEqual(session.lastAppliedCosmeticTier, .specificOnly)
        XCTAssertGreaterThan(session.attachedNetworkRuleListCount, 0)
        XCTAssertEqual(session.attachedGenericCosmeticRuleListCount, 0)
        XCTAssertGreaterThan(session.attachedSpecificCosmeticRuleListCount, 0)
        XCTAssertEqual(
            wv.configuration.userContentController.userScripts.map(ObjectIdentifier.init),
            baselineScriptIDs,
            "Surgical `$generichide` transition must NOT call removeAllUserScripts()"
        )

        // Transition to `$elemhide` host: removes both cosmetic lists; keeps network and user scripts!
        session.syncContentBlockerForHostNavigation("eh-site.test")
        XCTAssertEqual(session.lastAppliedCosmeticTier, CleanroomContentBlocker.CosmeticTier.none)
        XCTAssertGreaterThan(session.attachedNetworkRuleListCount, 0)
        XCTAssertEqual(session.attachedGenericCosmeticRuleListCount, 0)
        XCTAssertEqual(session.attachedSpecificCosmeticRuleListCount, 0)
        XCTAssertEqual(
            wv.configuration.userContentController.userScripts.map(ObjectIdentifier.init),
            baselineScriptIDs,
            "Surgical `$elemhide` transition must NOT call removeAllUserScripts()"
        )

        // Return to normal host: restores both cosmetic lists cleanly with zero script churn!
        session.syncContentBlockerForHostNavigation("normal.test")
        XCTAssertEqual(session.lastAppliedCosmeticTier, .full)
        XCTAssertGreaterThan(session.attachedGenericCosmeticRuleListCount, 0)
        XCTAssertGreaterThan(session.attachedSpecificCosmeticRuleListCount, 0)
        XCTAssertEqual(
            wv.configuration.userContentController.userScripts.map(ObjectIdentifier.init),
            baselineScriptIDs
        )
    }

    // MARK: - 6. Real WKWebView: 4-Layer Popup, Transparent Overlay Hijack, Quarantine & OAuth Allowlist

    @MainActor
    func testTransparentOverlayHijackBlockedAndNeutralizedAndOAuthAllowedInRealWKWebView() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p0-popup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = """
        ||tabunder-ad.test^$popup,third-party
        ||rule-blocked-pop.test^$popup,third-party
        """
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: payload)

        let session = CleanroomWebKitSession(id: UUID(), isPrivate: false, contentBlocker: blocker)
        defer { session.teardown() }
        session.setShieldEnabled(true)

        var openedChildURLs: [URL] = []
        session.onCreateChildWebViewTab = { config, initialURL in
            if let initialURL {
                openedChildURLs.append(initialURL)
            }
            let child = CleanroomWebKitSession(id: UUID(), isPrivate: false, contentBlocker: blocker)
            return child.attachChildWebView(using: config, initialURL: initialURL)
        }

        let wv = session.ensureWebView()
        wv.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        session.syncContentBlockerForHostNavigation("tube-host.test")

        let html = """
        <!DOCTYPE html>
        <html>
        <body style="margin:0;width:100vw;height:100vh;">
            <video id="vid" style="width:360px;height:240px;"></video>
            <a id="hijack-overlay" href="https://unlisted-popunder.evil/ad" target="_blank"
               style="position:fixed;inset:0;opacity:0;z-index:2147483647;"></a>
        </body>
        </html>
        """
        wv.loadHTMLString(html, baseURL: URL(string: "https://tube-host.test/watch"))
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            let ready = (try? await wv.evaluateJavaScript(
                "document.readyState === 'complete' && Boolean(document.getElementById('hijack-overlay'))"
            ) as? Bool) ?? false
            if ready {
                break
            }
        }

        // Verify isolated `.defaultClient` gesture-provenance probe is active
        let probeRaw = try await wv.evaluateJavaScript("window.__dysPopupProbeInstalled === true", in: nil, contentWorld: .defaultClient)
        XCTAssertEqual(probeRaw as? Bool, true, "popupGestureProvenanceProbe must be installed in `.defaultClient` when shield is enabled (got: \(String(describing: probeRaw)))")

        // 1. Trigger transparent overlay click-hijack (pointerdown -> gestureAudit -> click) -> blocked AND neutralized!
        _ = try? await wv.evaluateJavaScript("""
            (() => {
                const el = document.getElementById('hijack-overlay');
                if (el && typeof PointerEvent === 'function') {
                    el.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, clientX: 50, clientY: 50 }));
                }
                return true;
            })();
            """)
        try await Task.sleep(for: .milliseconds(50))
        _ = try? await wv.evaluateJavaScript("document.getElementById('hijack-overlay').click(); true;")
        var overlayNeutralized = false
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(50))
            let styleInfo = (try? await wv.evaluateJavaScript(
                "(() => { const el = document.getElementById('hijack-overlay'); return el ? (el.style.display + '|' + el.style.pointerEvents) : ''; })()"
            ) as? String) ?? ""
            if styleInfo == "none|none" {
                overlayNeutralized = true
                break
            }
        }
        XCTAssertGreaterThanOrEqual(session.blockedPopupCount, 1, "Transparent click-hijack overlay popup must be blocked")
        XCTAssertTrue(openedChildURLs.isEmpty, "Blocked overlay popup must not spawn a child tab")
        XCTAssertTrue(overlayNeutralized, "Confirmed click-hijack overlay must be neutralized after its popup is blocked")

        // 2. Trusted OAuth popup (`auth0.com`) passes through even when shield is enabled!
        let beforeOAuthBlocks = session.blockedPopupCount
        _ = try? await wv.evaluateJavaScript("window.open('https://auth0.com/authorize?client_id=test', '_blank');")
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            if openedChildURLs.contains(where: { $0.host() == "auth0.com" }) {
                break
            }
        }
        XCTAssertTrue(openedChildURLs.contains(where: { $0.host() == "auth0.com" }), "Trusted OAuth host must pass through")
        XCTAssertEqual(session.blockedPopupCount, beforeOAuthBlocks)

        // 3. Layer 4 tab-under guard cancels programmatic `.other` cross-origin redirect matching `$popup`!
        let beforeTabUnderBlocks = session.blockedPopupCount
        _ = try? await wv.evaluateJavaScript("window.location.replace('https://tabunder-ad.test/go');")
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            if session.blockedPopupCount > beforeTabUnderBlocks {
                break
            }
        }
        XCTAssertGreaterThan(session.blockedPopupCount, beforeTabUnderBlocks, "Programmatic cross-origin redirect matching `$popup` must be cancelled")
    }

    @MainActor
    func testAboutBlankDeferredPopunderChildTabQuarantinedAndAutoClosed() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p0-quarantine-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = "||deferred-popunder.test^$popup,third-party"
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: payload)

        let opener = CleanroomWebKitSession(id: UUID(), isPrivate: false, contentBlocker: blocker)
        let child = CleanroomWebKitSession(id: UUID(), isPrivate: false, contentBlocker: blocker)
        defer {
            child.teardown()
            opener.teardown()
        }
        opener.setShieldEnabled(true)
        child.setShieldEnabled(true)

        var childRequestedClose = false
        child.onRequestCloseSelf = { childRequestedClose = true }

        let childWV = child.attachChildWebView(using: WKWebViewConfiguration(), initialURL: nil)
        child.markAsPopupQuarantine(
            openerURL: URL(string: "https://video-site.test/watch"),
            openerSession: opener
        )
        XCTAssertTrue(child.isPendingPopupQuarantine)

        // Simulate deferred script redirect `popupWin.location.replace('https://deferred-popunder.test/ad')`
        childWV.loadHTMLString("<!DOCTYPE html><html><body><div id='q-ready'></div></body></html>", baseURL: URL(string: "about:blank"))
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            let ready = (try? await childWV.evaluateJavaScript(
                "document.readyState === 'complete' && Boolean(document.getElementById('q-ready'))"
            ) as? Bool) ?? false
            if ready { break }
        }
        _ = try? await childWV.evaluateJavaScript("window.location.replace('https://deferred-popunder.test/ad');")

        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            if childRequestedClose {
                break
            }
        }
        XCTAssertTrue(childRequestedClose, "Quarantined `about:blank` child tab redirecting to `$popup` host must auto-close")
        XCTAssertEqual(opener.blockedPopupCount, 1, "Blocked deferred popunder must increment opener's blockedPopupCount")
    }

    // MARK: - 7. Live-Cache Smoke Test (Skips Cleanly if Container Filter Cache Absent)

    @MainActor
    func testLiveFilterCacheP0SmokeIfAvailable() async throws {
        let liveDir = URL(
            fileURLWithPath: "/Users/ac/Library/Containers/com.appautomaton.dysprosium/Data/Library/Application Support/FilterLists",
            isDirectory: true
        )
        let fm = FileManager.default
        let baseCache = liveDir.appendingPathComponent("adguard-ios-base.cache")
        let trackingCache = liveDir.appendingPathComponent("adguard-ios-tracking.cache")
        guard fm.fileExists(atPath: baseCache.path),
              fm.fileExists(atPath: trackingCache.path),
              (try? Data(contentsOf: baseCache)) != nil else {
            throw XCTSkip("Live FilterLists cache not readable in this sandboxed test environment")
        }

        // Verify live-cache ABP parsing preserves >5,000 allows across subscriptions (old 1,500 cap gone)
        let tempDir = fm.temporaryDirectory.appendingPathComponent("dysprosium-p0-live-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        var totalABPAllows = 0
        let now = Date()
        var subs: [FilterSubscription] = []
        for var seed in CleanroomContentBlocker.defaultCommunitySubscriptions {
            let src = liveDir.appendingPathComponent("\(seed.id).cache")
            if fm.fileExists(atPath: src.path) {
                let dst = tempDir.appendingPathComponent("\(seed.id).cache")
                try? fm.createSymbolicLink(at: dst, withDestinationURL: src)
                seed.isEnabled = true
                seed.lastSyncedAt = now
                if seed.format == .abpFilterList,
                   let data = try? Data(contentsOf: src),
                   let txt = String(data: data, encoding: .utf8) {
                    let parsed = WebKitRuleCompiler.parseABPFilterTextToBuckets(
                        txt,
                        maxRules: seed.maxRuleBudget,
                        allowTrustedScriptlets: seed.isTrusted
                    )
                    totalABPAllows += parsed.allowRules.count
                }
            } else {
                seed.isEnabled = false
            }
            subs.append(seed)
        }
        try JSONEncoder().encode(subs).write(to: tempDir.appendingPathComponent("subscriptions.json"))
        XCTAssertGreaterThan(totalABPAllows, 5_000, "Expected >5,000 ABP allow rules across live caches (was truncated at 1,500)")

        let blocker = CleanroomContentBlocker(storageDirectory: tempDir)
        _ = await blocker.ensureCompiledLists()

        XCTAssertGreaterThanOrEqual(blocker.compiledNetworkLists.count, 2, "Expected sharded network WKContentRuleLists")
        XCTAssertGreaterThanOrEqual(blocker.compiledGenericCosmeticLists.count, 1)
        XCTAssertGreaterThanOrEqual(blocker.compiledSpecificCosmeticLists.count, 1)
        XCTAssertEqual(
            blocker.cosmeticTier(forHost: "myvidster.com"),
            .specificOnly,
            "`myvidster.com` must resolve to `.specificOnly` (`$generichide`)"
        )
        let myvidsterScriptlet = try XCTUnwrap(blocker.scriptletSource(forHost: "myvidster.com"))
        XCTAssertTrue(myvidsterScriptlet.contains("prevent-fab-3.2.0"), "`myvidster.com` must include `prevent-fab-3.2.0`")
        XCTAssertTrue(myvidsterScriptlet.contains("popundersPerIP"), "`myvidster.com` must include >500-domain `popundersPerIP` scriptlet")
    }
}
