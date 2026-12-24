import Foundation
import WebKit
import XCTest
@testable import Dysprosium

final class ShieldP1Tests: XCTestCase {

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

    // MARK: - 1. `#$#` CSS Injection, Sanitizer, Wildcard `.*`, `adoptedStyleSheets` & `$generichide`

    @MainActor
    func testCSSInjectionCompilationSanitizerGenerichideAndAdoptedStyleSheetsInRealWKWebView() async throws {
        let filterText = """
        css-site.test#$#body { overflow: auto !important; }
        css-site.test#$#.cancelled-style { opacity: 0 !important; }
        css-site.test#@$#.cancelled-style { opacity: 0 !important; }
        #$#.generic-blur { filter: none !important; }
        wild-css.*##.wild-ad-banner
        css-site.test#$#.bad-import { @import url('https://evil.test/a.css'); }
        css-site.test#$#.bad-url { background: url(https://evil.test/beacon.gif); }
        css-site.test#$#.bad-proto-rel { background: url(//evil.test/beacon.gif); }
        css-site.test#$#.bad-expr { width: expression(alert(1)); }
        css-site.test#$#.bad-js { background: url(javascript:alert(1)); }
        css-site.test#$#.bad-behavior { behavior: url(xss.htc); }
        css-site.test#$#.bad-moz { -moz-binding: url(xss.xml); }
        @@||gh-css.test^$generichide
        gh-css.test#$#body { overflow: visible !important; }
        @@||eh-css.test^$elemhide
        eh-css.test#$#body { overflow: visible !important; }
        """
        let buckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(filterText)
        let selectors = Set(buckets.cssInjectionRules.map(\.selector))

        // Valid `#$#` + wildcard-only `.*` cosmetic compiled cleanly
        XCTAssertTrue(selectors.contains("body"))
        XCTAssertTrue(selectors.contains(".generic-blur"))
        XCTAssertTrue(selectors.contains(".wild-ad-banner"))
        XCTAssertFalse(selectors.contains(".cancelled-style"), "`#@$#` exception must suppress matching `#$#` rule")

        // Strict CSS sanitizer rejects every dangerous directive
        for bad in [".bad-import", ".bad-url", ".bad-proto-rel", ".bad-expr", ".bad-js", ".bad-behavior", ".bad-moz"] {
            XCTAssertFalse(selectors.contains(bad), "CSS sanitizer must reject \(bad)")
        }

        // Verify tier filtering via CleanroomContentBlocker (`$generichide` skips generic `#$#`, `$elemhide` skips all)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p1-css-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: filterText)
        XCTAssertGreaterThan(blocker.compiledCSSInjectionCount, 0)

        let ghCSS = try XCTUnwrap(blocker.cssInjectionScriptSource(forHost: "gh-css.test", tier: .specificOnly))
        XCTAssertTrue(ghCSS.contains("overflow"))
        XCTAssertFalse(ghCSS.contains(".generic-blur"), "`$generichide` (.specificOnly) must omit generic `#$#` rules")
        XCTAssertNil(blocker.cssInjectionScriptSource(forHost: "eh-css.test", tier: .none), "`$elemhide` (.none) must skip all `#$#` CSS")

        let wildCSS = try XCTUnwrap(blocker.cssInjectionScriptSource(forHost: "www.wild-css.icu", tier: .full))
        XCTAssertTrue(wildCSS.contains(".wild-ad-banner"), "Wildcard `.*` cosmetic must route into per-host CSS runtime")

        // Real WKWebView test: `adoptedStyleSheets` in `.defaultClient` applies style with ZERO `<style>` DOM nodes added
        // Isolate from host Dark Mode appearance (`darkMode: -1`) so Dark Reader `<style>` tags do not pollute DOM count.
        let lightOnlyRule = SiteRuleRecord(host: "css-site.test", darkMode: -1)
        let session = CleanroomWebKitSession(
            id: UUID(),
            isPrivate: false,
            contentBlocker: blocker,
            siteRuleProvider: { _ in lightOnlyRule }
        )
        defer { session.teardown() }
        session.setShieldEnabled(true)
        let wv = session.ensureWebView()
        session.syncContentBlockerForHostNavigation("css-site.test")

        let html = """
        <!DOCTYPE html>
        <html>
        <head><style id="page-style">body { overflow: hidden; }</style></head>
        <body><div class="generic-blur" style="filter: blur(8px);">Content</div></body>
        </html>
        """
        wv.loadHTMLString(html, baseURL: URL(string: "https://css-site.test/watch"))

        var report: [String: Any]?
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(60))
            if let dict = try? await wv.evaluateJavaScript("""
                (() => ({
                    overflow: getComputedStyle(document.body).overflow,
                    blurFilter: getComputedStyle(document.querySelector('.generic-blur')).filter,
                    styleTagCount: document.querySelectorAll('style').length,
                    adoptedCount: document.adoptedStyleSheets ? document.adoptedStyleSheets.length : 0
                }))()
                """) as? [String: Any],
               (dict["overflow"] as? String) == "auto" {
                report = dict
                break
            }
        }
        let verified = try XCTUnwrap(report, "`#$#` CSS injection did not apply `overflow: auto` via adoptedStyleSheets")
        XCTAssertEqual(verified["overflow"] as? String, "auto")
        XCTAssertEqual(verified["blurFilter"] as? String, "none")
        XCTAssertEqual((verified["styleTagCount"] as? NSNumber)?.intValue, 1, "`adoptedStyleSheets` must not add extra `<style>` DOM nodes")
        XCTAssertGreaterThanOrEqual((verified["adoptedCount"] as? NSNumber)?.intValue ?? 0, 1)
    }

    // MARK: - 2. `#?#` Procedural Cosmetics AST + Real-WKWebView 3-Phase Execution & `shieldStatsDelta` Telemetry

    @MainActor
    func testProceduralCosmeticsASTExecutionAndTelemetryInRealWKWebView() async throws {
        let filterText = """
        proc-site.test#?#div.card:has-text(Sponsored)
        proc-site.test#?#p:contains(Promoted):upward(1)
        proc-site.test#?#div.sticky-ad:matches-css(position: fixed):remove()
        proc-site.test#?##locked-node:remove-attr(data-locked)
        proc-site.test#$?##styled-node:has-text(Unlock) { opacity: 1 !important; }
        proc-site.test#?#div.excepted-card:has-text(KeepMe)
        proc-site.test#@?#div.excepted-card:has-text(KeepMe)
        """
        let buckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(filterText)
        XCTAssertGreaterThanOrEqual(buckets.proceduralRules.count, 5)
        XCTAssertTrue(buckets.proceduralRules.contains { $0.steps.contains { $0.op == "hasText" } })
        XCTAssertTrue(buckets.proceduralRules.contains { $0.steps.contains { $0.op == "upward" } })
        XCTAssertTrue(buckets.proceduralRules.contains { $0.steps.contains { $0.op == "matchesCSS" } && $0.action.kind == "remove" })
        XCTAssertTrue(buckets.proceduralRules.contains { $0.action.kind == "removeAttr" })
        XCTAssertTrue(buckets.proceduralRules.contains { $0.action.kind == "style" })
        XCTAssertFalse(
            buckets.proceduralRules.contains { $0.baseSelector.contains("excepted-card") },
            "`#@?#` exception must suppress matching procedural rule"
        )

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p1-proc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: filterText)
        XCTAssertGreaterThanOrEqual(blocker.compiledProceduralRuleCount, 5)
        XCTAssertNotNil(blocker.proceduralRuntimeScriptSource(forHost: "proc-site.test", tier: .full))
        XCTAssertNil(blocker.proceduralRuntimeScriptSource(forHost: "proc-site.test", tier: .none))
        XCTAssertNil(blocker.proceduralRuntimeScriptSource(forHost: "unmatched-site.test", tier: .full))

        let session = CleanroomWebKitSession(id: UUID(), isPrivate: false, contentBlocker: blocker)
        defer { session.teardown() }
        session.setShieldEnabled(true)
        let wv = session.ensureWebView()
        session.syncContentBlockerForHostNavigation("proc-site.test")

        let html = """
        <!DOCTYPE html>
        <html>
        <body>
            <div id="sponsored-card" class="card"><span>Sponsored Deal</span></div>
            <section id="promoted-wrap"><p>Promoted Video</p></section>
            <div id="sticky-ad" class="sticky-ad" style="position:fixed;top:0;left:0;">Sticky</div>
            <div id="locked-node" data-locked="1">Player</div>
            <div id="styled-node" style="opacity:0.2;">Unlock Content</div>
            <div id="clean-card" class="card"><span>Real Article</span></div>
            <div id="excepted-card" class="excepted-card">KeepMe Visible</div>
        </body>
        </html>
        """
        wv.loadHTMLString(html, baseURL: URL(string: "https://proc-site.test/feed"))

        var report: [String: Bool]?
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(80))
            if let dict = try? await wv.evaluateJavaScript("""
                (() => {
                    const sponsored = document.getElementById('sponsored-card');
                    const promoted = document.getElementById('promoted-wrap');
                    const sticky = document.getElementById('sticky-ad');
                    const locked = document.getElementById('locked-node');
                    const styled = document.getElementById('styled-node');
                    const clean = document.getElementById('clean-card');
                    const excepted = document.getElementById('excepted-card');
                    return {
                        sponsoredHidden: Boolean(sponsored && getComputedStyle(sponsored).display === 'none'),
                        promotedHidden: Boolean(promoted && getComputedStyle(promoted).display === 'none'),
                        stickyRemoved: sticky === null,
                        attrRemoved: Boolean(locked && !locked.hasAttribute('data-locked')),
                        styledApplied: Boolean(styled && parseFloat(getComputedStyle(styled).opacity) >= 0.99),
                        cleanVisible: Boolean(clean && getComputedStyle(clean).display !== 'none'),
                        exceptedVisible: Boolean(excepted && getComputedStyle(excepted).display !== 'none')
                    };
                })()
                """) as? [String: Bool],
               dict["sponsoredHidden"] == true,
               dict["promotedHidden"] == true,
               dict["stickyRemoved"] == true,
               dict["attrRemoved"] == true {
                report = dict
                break
            }
        }
        let verified = try XCTUnwrap(report, "Procedural cosmetic rules did not finish applying in real WKWebView")
        for (k, v) in verified {
            XCTAssertTrue(v, "Procedural check '\(k)' failed: \(verified)")
        }

        // Wait for >= 500 ms batched `shieldStatsDelta` cosmetic telemetry flush
        for _ in 0..<25 {
            if session.pageShieldStats.hiddenCosmeticCount > 0 { break }
            try await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertGreaterThan(session.pageShieldStats.hiddenCosmeticCount, 0, "Procedural hides/removals must report batched shieldStatsDelta")
    }

    // MARK: - 3. P1 Scriptlets (Trust Gate, Shadow DOM, Click, Replace, M3U/XML Prune) & DNR 181 Omitted-URL Rules

    @MainActor
    func testP1ScriptletsTrustGateDNROmittedURLAndRealWKWebViewExecution() async throws {
        let p1Filter = """
        p1suite.test#%#//scriptlet('trusted-click-element', '#accept-btn')
        p1suite.test#%#//scriptlet('trusted-replace-node-text', 'script', 'BAD_BAIT_TOKEN', 'CLEAN_TOKEN')
        p1suite.test#%#//scriptlet('hide-in-shadow-dom', '.shadow-ad')
        p1suite.test#%#//scriptlet('inject-css-in-shadow-dom', '.shadow-styled { opacity: 0.5 !important; }')
        p1suite.test#%#//scriptlet('trusted-replace-fetch-response', 'AD_MARKER', 'CLEAN_DATA', '/api/feed')
        p1suite.test#%#//scriptlet('m3u-prune', '/ad-segment\\.ts/', '/live.m3u8')
        p1suite.test#%#//scriptlet('xml-prune', 'Ad', '', '/vast.xml')
        p1suite.test#%#//scriptlet('trusted-replace-argument', 'window.__argTarget', '0', 'safeArg')
        p1suite.test#%#//scriptlet('trusted-suppress-native-method', 'Navigator.prototype.sendBeacon', 'telemetry.evil')
        p1suite.test#%#//scriptlet('trusted-prevent-dom-bypass', 'Element.prototype.appendChild')
        p1suite.test#%#//scriptlet('remove-in-shadow-dom', '.shadow-remove')
        p1suite.test#%#//scriptlet('trusted-replace-xhr-response', 'XHR_AD', 'XHR_OK', '/api/xhr')
        """

        // Trust gate: trusted parses all 12; untrusted drops all `trusted-*` (7) leaving 5 non-trusted P1 primitives
        let trustedBuckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(p1Filter, allowTrustedScriptlets: true)
        let untrustedBuckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(p1Filter, allowTrustedScriptlets: false)
        XCTAssertEqual(trustedBuckets.scriptletRules.count, 12)
        XCTAssertEqual(untrustedBuckets.scriptletRules.count, 5)
        XCTAssertFalse(untrustedBuckets.scriptletRules.contains { WebKitRuleCompiler.isTrustedScriptletPrimitive($0.primitive) })

        // DNR omitted-URL rule (`initiatorDomains` + `thirdParty` + `excludedRequestDomains`, no `urlFilter`/`requestDomains`)
        let dnrJSON = Data(#"""
        [
          {
            "id": 1,
            "action": { "type": "block" },
            "condition": {
              "initiatorDomains": ["vev.red", "vidop.icu"],
              "domainType": "thirdParty",
              "excludedRequestDomains": ["cdn.vev.red"],
              "resourceTypes": ["script", "sub_frame"]
            }
          }
        ]
        """#.utf8)
        let dnrBuckets = WebKitRuleCompiler.parseDNRJSONToBuckets(dnrJSON)
        XCTAssertGreaterThanOrEqual(dnrBuckets.scopedOrderedDNRRules.count, 2, "Omitted-URL DNR rule must emit scoped block + excludedRequestDomains allow pair")
        let hasScopedBlock = dnrBuckets.scopedOrderedDNRRules.contains { rule in
            let act = (rule["action"] as? [String: Any])?["type"] as? String
            let trig = rule["trigger"] as? [String: Any]
            let ifDom = trig?["if-domain"] as? [String] ?? []
            return act == "block" && (trig?["url-filter"] as? String) == "^https?://" && ifDom.contains("*vev.red")
        }
        let hasScopedExclAllow = dnrBuckets.scopedOrderedDNRRules.contains { rule in
            let act = (rule["action"] as? [String: Any])?["type"] as? String
            let trig = rule["trigger"] as? [String: Any]
            let urlFilter = trig?["url-filter"] as? String ?? ""
            return act == "ignore-previous-rules" && urlFilter.contains("cdn\\.vev\\.red")
        }
        XCTAssertTrue(hasScopedBlock)
        XCTAssertTrue(hasScopedExclAllow)

        // Real WKWebView execution of P1 scriptlets (offline mock `fetch` installed before scriptlets so network stays air-gapped)
        let execFilter = """
        p1suite.test#%#//scriptlet('trusted-click-element', '#accept-btn')
        p1suite.test#%#//scriptlet('hide-in-shadow-dom', '.shadow-ad')
        p1suite.test#%#//scriptlet('inject-css-in-shadow-dom', '.shadow-styled { opacity: 0.5 !important; }')
        p1suite.test#%#//scriptlet('trusted-replace-fetch-response', 'AD_MARKER', 'CLEAN_DATA', '/api/feed')
        p1suite.test#%#//scriptlet('m3u-prune', 'ad-segment.ts', '/live.m3u8')
        p1suite.test#%#//scriptlet('xml-prune', 'Ad', '', '/vast.xml')
        """
        let execBuckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(execFilter, allowTrustedScriptlets: true)
        let runtimeJS = BrowserInjectedScripts.buildScriptletRuntimeScript(rules: execBuckets.scriptletRules)

        let mockFetchJS = #"""
        (function() {
            window.fetch = function(input) {
                const url = typeof input === 'string' ? input : (input && input.url) || '';
                if (url.indexOf('/api/feed') !== -1) {
                    return Promise.resolve(new Response('{"status":"AD_MARKER"}', { status: 200, headers: { 'Content-Type': 'application/json' } }));
                }
                if (url.indexOf('/live.m3u8') !== -1) {
                    const m3u = '#EXTM3U\n#EXTINF:4.0,\ncontent-1.ts\n#EXTINF:4.0,\nad-segment.ts\n#EXTINF:4.0,\ncontent-2.ts\n';
                    return Promise.resolve(new Response(m3u, { status: 200, headers: { 'Content-Type': 'application/vnd.apple.mpegurl' } }));
                }
                if (url.indexOf('/vast.xml') !== -1) {
                    const xml = '<VAST><Ad id="1"><InLine/></Ad><Content id="ok"/></VAST>';
                    return Promise.resolve(new Response(xml, { status: 200, headers: { 'Content-Type': 'application/xml' } }));
                }
                return Promise.resolve(new Response('', { status: 200 }));
            };
        })();
        """#

        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: mockFetchJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: runtimeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 480, height: 400), configuration: config)
        let html = """
        <!DOCTYPE html>
        <html>
        <body>
            <button id="accept-btn" onclick="window.__btnClicked = true;">Accept</button>
            <div id="shadow-host"></div>
            <script>
            const host = document.getElementById('shadow-host');
            const sr = host.attachShadow({ mode: 'open' });
            sr.innerHTML = '<div class="shadow-ad">Ad</div><div class="shadow-styled">Styled</div>';

            Promise.all([
                fetch('https://p1suite.test/api/feed').then(r => r.text()),
                fetch('https://p1suite.test/live.m3u8').then(r => r.text()),
                fetch('https://p1suite.test/vast.xml').then(r => r.text())
            ]).then(function(results) {
                setTimeout(function() {
                    const adEl = sr.querySelector('.shadow-ad');
                    const styledEl = sr.querySelector('.shadow-styled');
                    window.__p1ScriptletReport = {
                        clicked: window.__btnClicked === true,
                        shadowHidden: Boolean(adEl && getComputedStyle(adEl).display === 'none'),
                        shadowStyled: Boolean(styledEl && Math.abs(parseFloat(getComputedStyle(styledEl).opacity) - 0.5) < 0.05),
                        fetchReplaced: results[0].indexOf('CLEAN_DATA') !== -1 && results[0].indexOf('AD_MARKER') === -1,
                        m3uPruned: results[1].indexOf('content-1.ts') !== -1 && results[1].indexOf('ad-segment.ts') === -1,
                        xmlPruned: results[2].indexOf('<Ad') === -1 && results[2].indexOf('<Content') !== -1
                    };
                }, 120);
            });
            </script>
        </body>
        </html>
        """
        wv.loadHTMLString(html, baseURL: URL(string: "https://p1suite.test/watch"))

        var reportJSON = ""
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(75))
            reportJSON = (try? await wv.evaluateJavaScript("JSON.stringify(window.__p1ScriptletReport || null)") as? String) ?? ""
            if !reportJSON.isEmpty && reportJSON != "null" { break }
        }
        let data = try XCTUnwrap(reportJSON.data(using: .utf8))
        let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Bool])
        for (k, v) in report {
            XCTAssertTrue(v, "P1 scriptlet check '\(k)' failed: \(reportJSON)")
        }
        XCTAssertEqual(report.count, 6)
    }

    // MARK: - 4. `user_rules.txt` Validation, Standalone `< 5 ms` `compiledUserRuleList`, Subscription Trust & Aggressive `SiteShieldTier`

    @MainActor
    func testUserRulesValidationStandaloneCompileAndAggressiveSiteShieldTier() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p1-user-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let communityPayload = """
        ||community-tracker.test^$third-party
        ##.community-global-ad
        """
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: communityPayload)
        let communityNetIDs = blocker.compiledNetworkLists.map(ObjectIdentifier.init)
        XCTAssertFalse(communityNetIDs.isEmpty)

        // 1. Validate user rules syntax summary
        let draftRules = """
        ! Comment line ignored
        ||custom-ad.test^$third-party
        user-site.test##.custom-banner
        user-site.test#$#body { overflow: auto !important; }
        @@||user-gh.test^$generichide
        invalid$$$not_a_real_option_rule
        """
        let summary = blocker.validateUserRules(draftRules)
        XCTAssertEqual(summary.totalNonCommentLines, 5)
        XCTAssertGreaterThanOrEqual(summary.compiledCount, 4)

        // 2. Save user rules -> compiles standalone `compiledUserRuleList` WITHOUT wiping community lists!
        let savedSummary = await blocker.saveUserRules(draftRules)
        XCTAssertEqual(savedSummary.compiledCount, summary.compiledCount)
        XCTAssertNotNil(blocker.compiledUserRuleList, "Standalone user rule list must compile")
        XCTAssertEqual(
            blocker.compiledNetworkLists.map(ObjectIdentifier.init),
            communityNetIDs,
            "Saving user rules must NOT recompile or wipe community network rule lists"
        )
        XCTAssertEqual(blocker.cosmeticTier(forHost: "user-gh.test"), .specificOnly)
        XCTAssertGreaterThanOrEqual(blocker.userRulesActiveCount, 4)

        // 3. Append single user rule (Element Picker path)
        _ = await blocker.appendUserRule("picker-host.test###picked-ad")
        XCTAssertTrue(blocker.userRulesText.contains("picker-host.test###picked-ad"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("user_rules.txt").path))

        // 4. `SiteShieldTier` aggressive mode blocks `about:blank` popups immediately & `allowLastBlockedPopup()` recovers
        let aggressiveRule = SiteRuleRecord(host: "hostile.test", shieldMode: SiteShieldTier.aggressive.rawValue)
        let session = CleanroomWebKitSession(
            id: UUID(),
            isPrivate: false,
            contentBlocker: blocker,
            siteRuleProvider: { host in host == "hostile.test" ? aggressiveRule : nil }
        )
        defer { session.teardown() }
        session.setShieldEnabled(true)
        XCTAssertEqual(session.resolvedEffectiveShieldTier(forHost: "hostile.test"), .aggressive)
        XCTAssertEqual(session.resolvedEffectiveShieldTier(forHost: "normal.test"), .standard)

        var spawnedBlankChild = false
        var reopenedURL: URL?
        session.onCreateChildWebViewTab = { config, initialURL in
            if initialURL == nil { spawnedBlankChild = true }
            let child = CleanroomWebKitSession(id: UUID(), isPrivate: false, contentBlocker: blocker)
            return child.attachChildWebView(using: config, initialURL: initialURL)
        }
        session.onOpenLinkInTab = { url, _, _ in
            reopenedURL = url
        }

        let wv = session.ensureWebView()
        wv.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        session.syncContentBlockerForHostNavigation("hostile.test")
        wv.loadHTMLString(
            "<!DOCTYPE html><html><body><a id='blank-link' href='about:blank' target='_blank'>Open</a></body></html>",
            baseURL: URL(string: "https://hostile.test/watch")
        )
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(50))
            if (try? await wv.evaluateJavaScript("document.readyState") as? String) == "complete" { break }
        }

        _ = try? await wv.evaluateJavaScript("window.open('about:blank', '_blank');")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertFalse(spawnedBlankChild, "Aggressive mode must block `about:blank` popups immediately instead of spawning a child tab")
        XCTAssertGreaterThanOrEqual(session.blockedPopupCount, 1)

        // Programmatic cross-origin popup sets `lastBlockedPopupURL` and `allowLastBlockedPopup()` recovers it
        _ = try? await wv.evaluateJavaScript("window.open('https://unknown-sso.test/login', '_blank');")
        for _ in 0..<20 {
            if session.lastBlockedPopupURL != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.lastBlockedPopupURL?.host(), "unknown-sso.test")
        session.allowLastBlockedPopup()
        XCTAssertNil(session.lastBlockedPopupURL)
        XCTAssertEqual(reopenedURL?.host(), "unknown-sso.test")
    }

    // MARK: - 5. Element Zapper (Hide + Undo), Element Picker (Step Parent + Commit -> `user_rules.txt`) & Resource Telemetry

    @MainActor
    func testElementZapperPickerAndResourceTelemetryInRealWKWebView() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p1-picker-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: "||telemetry-block.test^$third-party")
        let session = CleanroomWebKitSession(id: UUID(), isPrivate: false, contentBlocker: blocker)
        defer { session.teardown() }
        session.setShieldEnabled(true)

        let wv = session.ensureWebView()
        session.syncContentBlockerForHostNavigation("picker-site.test")
        let html = """
        <!DOCTYPE html>
        <html>
        <body>
            <div id="ad-card" class="promo-card" style="width:200px;height:120px;">
                <span id="ad-label" style="display:inline-block;width:100px;height:40px;">Ad</span>
            </div>
            <div id="zap-target" style="width:150px;height:60px;">Banner</div>
        </body>
        </html>
        """
        wv.loadHTMLString(html, baseURL: URL(string: "https://picker-site.test/article"))
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            let ready = (try? await wv.evaluateJavaScript(
                "document.readyState === 'complete' && Boolean(document.getElementById('zap-target'))"
            ) as? Bool) ?? false
            if ready { break }
        }
        try await Task.sleep(for: .milliseconds(80))

        // 1. Zapper mode: activate -> closed shadow host -> tap to hide -> undo restores -> confirm tears down
        session.startElementPicker(mode: .zapper)
        for _ in 0..<20 {
            if session.activeElementPickerMode == .zapper { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        // Closed shadow root is invisible to page world (`shadowRoot === null`)
        let closedShadowCheck = try? await wv.evaluateJavaScript("""
            (() => {
                const h = document.querySelector('[data-dys-picker-host="1"]');
                return Boolean(h && h.shadowRoot === null);
            })()
            """) as? Bool
        XCTAssertEqual(closedShadowCheck, true, "Picker overlay must use a closed ShadowRoot invisible to page scripts")

        _ = try? await wv.evaluateJavaScript("document.getElementById('zap-target').click();")
        for _ in 0..<20 {
            if session.elementPickerState?.zappedCount == 1 { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(session.elementPickerState?.zappedCount, 1)
        let zappedDisplay = try? await wv.evaluateJavaScript("getComputedStyle(document.getElementById('zap-target')).display") as? String
        XCTAssertEqual(zappedDisplay, "none")

        session.undoLastZappedElement()
        for _ in 0..<20 {
            if session.elementPickerState?.zappedCount == 0 { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(session.elementPickerState?.zappedCount, 0)
        let restoredDisplay = try? await wv.evaluateJavaScript("getComputedStyle(document.getElementById('zap-target')).display") as? String
        XCTAssertNotEqual(restoredDisplay, "none")

        session.confirmElementPicker()
        XCTAssertNil(session.activeElementPickerMode)

        // 2. Picker mode: click inner `#ad-label` -> step parent to `#ad-card` -> confirm appends `picker-site.test###ad-card` to `user_rules.txt`
        session.startElementPicker(mode: .picker)
        try await Task.sleep(for: .milliseconds(60))
        _ = try? await wv.evaluateJavaScript("document.getElementById('ad-label').click();")
        for _ in 0..<20 {
            if session.elementPickerState?.selector == "#ad-label" { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(session.elementPickerState?.selector, "#ad-label")
        XCTAssertEqual(session.elementPickerState?.canStepParent, true)

        session.stepElementPicker(direction: 1)
        for _ in 0..<20 {
            if session.elementPickerState?.selector == "#ad-card" { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(session.elementPickerState?.selector, "#ad-card")
        XCTAssertEqual(session.elementPickerState?.canStepChild, true)

        session.confirmElementPicker()
        for _ in 0..<30 {
            if blocker.userRulesText.contains("picker-site.test###ad-card") { break }
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertNil(session.activeElementPickerMode)
        XCTAssertTrue(blocker.userRulesText.contains("picker-site.test###ad-card"), "Confirmed Element Picker rule must append to user_rules.txt")

        // 3. Passive resource telemetry probe (`resourceTelemetryProbe`) batches subresource error -> `pageShieldStats`
        let telemetryInstalled = try await wv.evaluateJavaScript("window.__dysTelemetryProbeInstalled === true", in: nil, contentWorld: .defaultClient) as? Bool
        XCTAssertEqual(telemetryInstalled, true, "resourceTelemetryProbe must be installed in `.defaultClient` when shield is enabled")

        _ = try? await wv.evaluateJavaScript("""
            (() => {
                const img = document.createElement('img');
                img.src = 'https://tracker.evil/pixel.gif';
                document.body.appendChild(img);
                img.dispatchEvent(new Event('error'));
            })();
            """)
        for _ in 0..<30 {
            if (session.pageShieldStats.blockedResourceHosts["tracker.evil"] ?? 0) > 0 { break }
            try await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertGreaterThanOrEqual(session.pageShieldStats.blockedResourceCount, 1)
        XCTAssertEqual(session.pageShieldStats.blockedResourceHosts["tracker.evil"], 1)
    }
}
