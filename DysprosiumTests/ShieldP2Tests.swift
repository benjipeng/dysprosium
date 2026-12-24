import Foundation
import Network
import WebKit
import XCTest
@testable import Dysprosium

final class ShieldP2Tests: XCTestCase {

    // MARK: - Helpers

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

    @MainActor
    private final class NavigationDecisionSpy: NSObject, WKNavigationDelegate {
        unowned let session: CleanroomWebKitSession
        var decisions: [(url: String, policy: WKNavigationActionPolicy, navigationType: WKNavigationType)] = []

        init(session: CleanroomWebKitSession) {
            self.session = session
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            let urlString = navigationAction.request.url?.absoluteString ?? ""
            let navType = navigationAction.navigationType
            session.webView(webView, decidePolicyFor: navigationAction, preferences: preferences) { [weak self] policy, updatedPrefs in
                self?.decisions.append((url: urlString, policy: policy, navigationType: navType))
                decisionHandler(policy, updatedPrefs)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            session.webView(webView, didStartProvisionalNavigation: navigation)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            session.webView(webView, didCommit: navigation)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            session.webView(webView, didFinish: navigation)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            session.webView(webView, didFail: navigation, withError: error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            session.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
        }
    }

    private final class ResumeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false

        func tryClaim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if resumed { return false }
            resumed = true
            return true
        }
    }

    /// Minimal air-gapped loopback HTTP/1.1 server for real `WKWebView` navigation hygiene tests.
    private final class LoopbackHygieneServer: @unchecked Sendable {
        struct RecordedRequest: Equatable, Sendable {
            let method: String
            let target: String
        }

        private let queue = DispatchQueue(label: "com.dysprosium.test.p2-hygiene-loopback")
        private let lock = NSLock()
        private var listener: NWListener?
        private var requests: [RecordedRequest] = []
        private(set) var port: UInt16 = 0

        func start() async throws -> UInt16 {
            let listener = try NWListener(using: .tcp, on: .any)
            self.listener = listener
            let gate = ResumeGate()

            return try await withCheckedThrowingContinuation { continuation in
                listener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        let boundPort = listener.port?.rawValue ?? 0
                        self?.port = boundPort
                        if gate.tryClaim() {
                            continuation.resume(returning: boundPort)
                        }
                    case .failed(let error):
                        if gate.tryClaim() {
                            continuation.resume(throwing: error)
                        }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.handle(connection: connection)
                }
                listener.start(queue: queue)
            }
        }

        func stop() {
            listener?.cancel()
            listener = nil
        }

        func recordedRequests() -> [RecordedRequest] {
            lock.lock()
            defer { lock.unlock() }
            return requests
        }

        private func handle(connection: NWConnection) {
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
                guard let self else {
                    connection.cancel()
                    return
                }
                let reqText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = reqText.split(separator: "\r\n").first.map(String.init) ?? ""
                let parts = firstLine.split(separator: " ")
                let method = parts.count >= 1 ? String(parts[0]) : "GET"
                let target = parts.count >= 2 ? String(parts[1]) : "/"

                self.lock.lock()
                self.requests.append(RecordedRequest(method: method, target: target))
                self.lock.unlock()

                let responseData: Data
                if target == "/bounce" {
                    let location = "http://127.0.0.1:\(self.port)/bounce?utm_source=loop"
                    let header = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nCache-Control: no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    responseData = Data(header.utf8)
                } else {
                    let body = "<!DOCTYPE html><html><body><div id='req'>\(method) \(target)</div></body></html>"
                    let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    responseData = Data(header.utf8)
                }

                connection.send(content: responseData, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }

    // MARK: - 1. `$removeparam` Compilation & Execution

    @MainActor
    func testRemoveParamExactRegexNegatedEmptyExceptionBadfilterAndFastPath() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p2-removeparam-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let filterText = """
        *$removeparam=utm_source
        *$removeparam=fbclid
        ||regex-utm.test^$removeparam=/^utm_/i
        ||reddit.test^$doc,removeparam=/web_only=/
        ||strict-keep.test^$removeparam=~keep
        ||strip-all.test^$removeparam
        @@||safe.test^$removeparam=utm_source
        ||badfilter-site.test^$removeparam=dropme
        ||badfilter-site.test^$removeparam=dropme,badfilter
        """
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: filterText)
        XCTAssertGreaterThanOrEqual(blocker.compiledURLHygieneRuleCount, 6)

        // 1. Exact param removal preserving surviving params & original order
        let tracked = try XCTUnwrap(URL(string: "https://news.test/article?first=1&utm_source=newsletter&middle=2&fbclid=xyz987&last=3"))
        let exactResult = try XCTUnwrap(blocker.sanitizeNavigationURL(tracked, sourceURL: nil))
        XCTAssertEqual(exactResult.sanitizedURL.absoluteString, "https://news.test/article?first=1&middle=2&last=3")
        XCTAssertEqual(exactResult.strippedParamCount, 2)
        XCTAssertFalse(exactResult.didSkipRedirect)

        // 2. Dropping dangling `?` when every query parameter is removed
        let allTracked = try XCTUnwrap(URL(string: "https://news.test/post?utm_source=x&fbclid=y"))
        let danglingResult = try XCTUnwrap(blocker.sanitizeNavigationURL(allTracked, sourceURL: nil))
        XCTAssertEqual(danglingResult.sanitizedURL.absoluteString, "https://news.test/post")
        XCTAssertFalse(danglingResult.sanitizedURL.absoluteString.contains("?"), "Dangling '?' must be removed when no query params remain")
        XCTAssertEqual(danglingResult.strippedParamCount, 2)

        // 3. Regex param removal (`/^utm_/i` case-insensitive + `/web_only=/` key=value regex)
        let regexUTMURL = try XCTUnwrap(URL(string: "https://regex-utm.test/page?keep=1&UTM_CAMPAIGN=spring&utm_medium=email"))
        let regexUTMResult = try XCTUnwrap(blocker.sanitizeNavigationURL(regexUTMURL, sourceURL: nil))
        XCTAssertEqual(regexUTMResult.sanitizedURL.absoluteString, "https://regex-utm.test/page?keep=1")
        XCTAssertEqual(regexUTMResult.strippedParamCount, 2)

        let redditURL = try XCTUnwrap(URL(string: "https://reddit.test/r/swift?web_only=true&sort=top"))
        let redditResult = try XCTUnwrap(blocker.sanitizeNavigationURL(redditURL, sourceURL: nil))
        XCTAssertEqual(redditResult.sanitizedURL.absoluteString, "https://reddit.test/r/swift?sort=top")
        XCTAssertEqual(redditResult.strippedParamCount, 1)

        // 4. Negated param preservation (`~keep` keeps only `keep`, strips everything else)
        let negatedURL = try XCTUnwrap(URL(string: "https://strict-keep.test/item?keep=yes&junk1=a&junk2=b"))
        let negatedResult = try XCTUnwrap(blocker.sanitizeNavigationURL(negatedURL, sourceURL: nil))
        XCTAssertEqual(negatedResult.sanitizedURL.absoluteString, "https://strict-keep.test/item?keep=yes")
        XCTAssertEqual(negatedResult.strippedParamCount, 2)

        // 5. Empty `$removeparam` strips all params and drops `?`
        let stripAllURL = try XCTUnwrap(URL(string: "https://strip-all.test/watch?a=1&b=2&c=3"))
        let stripAllResult = try XCTUnwrap(blocker.sanitizeNavigationURL(stripAllURL, sourceURL: nil))
        XCTAssertEqual(stripAllResult.sanitizedURL.absoluteString, "https://strip-all.test/watch")
        XCTAssertEqual(stripAllResult.strippedParamCount, 3)

        // 6. Exception rule (`@@||safe.test^$removeparam=utm_source`) overrides matching block while other rules still strip
        let safeExactURL = try XCTUnwrap(URL(string: "https://safe.test/page?utm_source=partner&id=7"))
        XCTAssertNil(
            blocker.sanitizeNavigationURL(safeExactURL, sourceURL: nil),
            "`@@||safe.test^$removeparam=utm_source` must exempt `utm_source` on `safe.test`"
        )
        let safeMixedURL = try XCTUnwrap(URL(string: "https://safe.test/page?utm_source=partner&fbclid=drop&id=7"))
        let safeMixedResult = try XCTUnwrap(blocker.sanitizeNavigationURL(safeMixedURL, sourceURL: nil))
        XCTAssertEqual(safeMixedResult.sanitizedURL.absoluteString, "https://safe.test/page?utm_source=partner&id=7")
        XCTAssertEqual(safeMixedResult.strippedParamCount, 1)

        // 7. `$badfilter` subtraction disables matching `$removeparam` rule
        let badfilteredURL = try XCTUnwrap(URL(string: "https://badfilter-site.test/doc?dropme=1&ok=2"))
        XCTAssertNil(
            blocker.sanitizeNavigationURL(badfilteredURL, sourceURL: nil),
            "`$badfilter` must subtract the matching `$removeparam=dropme` rule"
        )

        // 8. O(1) `nil` fast-path on URLs without query strings
        let cleanNoQuery1 = try XCTUnwrap(URL(string: "https://news.test/clean/path"))
        let cleanNoQuery2 = try XCTUnwrap(URL(string: "https://strip-all.test/no-query"))
        XCTAssertNil(blocker.sanitizeNavigationURL(cleanNoQuery1, sourceURL: nil))
        XCTAssertNil(blocker.sanitizeNavigationURL(cleanNoQuery2, sourceURL: nil))
    }

    // MARK: - 2. `$urlskip` Extraction, Security Rejection & Combined `$urlskip` -> `$removeparam` Pipeline

    @MainActor
    func testURLSkipExtractionSecurityRejectionExceptionAndCombinedRemoveParamPipeline() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p2-urlskip-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let filterText = """
        ||out.redir.test/go$urlskip=?url
        ||short.redir.test/r$urlskip=?u
        ||click.redditmail.com/CL0/$urlskip=/\\/CL0\\/(http.*?)\\/\\d\\/[a-f0-9-]+\\// -uricomponent
        ||b64.redir.test/out$urlskip=?url -base64
        ||skip-exc.test/go$urlskip=?url
        @@||skip-exc.test/go$urlskip=?url
        *$removeparam=utm_source
        *$removeparam=fbclid
        """
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: filterText)
        XCTAssertGreaterThanOrEqual(blocker.compiledURLHygieneRuleCount, 7)

        // 1. Query param `?u` extraction (no tracking params on target)
        let shortRedir = try XCTUnwrap(URL(string: "https://short.redir.test/r?u=https%3A%2F%2Fplain.target.test%2Fwatch%3Fv%3D42"))
        let shortResult = try XCTUnwrap(blocker.sanitizeNavigationURL(shortRedir, sourceURL: nil))
        XCTAssertEqual(shortResult.sanitizedURL.absoluteString, "https://plain.target.test/watch?v=42")
        XCTAssertTrue(shortResult.didSkipRedirect)
        XCTAssertEqual(shortResult.strippedParamCount, 0)

        // 2. Combined `$urlskip` (`?url`) -> `$removeparam` in a single pass
        let combinedQueryRedir = try XCTUnwrap(
            URL(string: "https://out.redir.test/go?url=https%3A%2F%2Fdest.test%2Fstory%3Fid%3D99%26utm_source%3Demail%26fbclid%3Dabc")
        )
        let combinedQueryResult = try XCTUnwrap(blocker.sanitizeNavigationURL(combinedQueryRedir, sourceURL: nil))
        XCTAssertEqual(combinedQueryResult.sanitizedURL.absoluteString, "https://dest.test/story?id=99")
        XCTAssertTrue(combinedQueryResult.didSkipRedirect)
        XCTAssertEqual(combinedQueryResult.strippedParamCount, 2)

        // 3. Regex capture group 1 + `-uricomponent` (Reddit/SendGrid `CL0` redirector) + single-pass `$removeparam`
        let cl0URL = try XCTUnwrap(
            URL(string: "https://click.redditmail.com/CL0/https:%2F%2Fnews.target.test%2Fstory%3Fid%3D9%26utm_source%3Dreddit/1/0100018a-abcd/")
        )
        let cl0Result = try XCTUnwrap(blocker.sanitizeNavigationURL(cl0URL, sourceURL: nil))
        XCTAssertEqual(cl0Result.sanitizedURL.absoluteString, "https://news.target.test/story?id=9")
        XCTAssertTrue(cl0Result.didSkipRedirect)
        XCTAssertEqual(cl0Result.strippedParamCount, 1)

        // 4. `-base64` decoding (`aHR0cHM6Ly9kZXN0LnRlc3QvcGFnZT9pZD03` == `https://dest.test/page?id=7`)
        let b64Target = Data("https://dest.test/page?id=7".utf8).base64EncodedString()
        let b64URL = try XCTUnwrap(URL(string: "https://b64.redir.test/out?url=\(b64Target)"))
        let b64Result = try XCTUnwrap(blocker.sanitizeNavigationURL(b64URL, sourceURL: nil))
        XCTAssertEqual(b64Result.sanitizedURL.absoluteString, "https://dest.test/page?id=7")
        XCTAssertTrue(b64Result.didSkipRedirect)

        // 5. Exception override disables `$urlskip` for exempted redirector
        let excURL = try XCTUnwrap(URL(string: "https://skip-exc.test/go?url=https%3A%2F%2Fdest.test%2Fok"))
        XCTAssertNil(
            blocker.sanitizeNavigationURL(excURL, sourceURL: nil),
            "`@@` `$urlskip` exception must prevent skipping `skip-exc.test/go`"
        )

        // 6. Security rejection of non-HTTP(S) extracted targets (`javascript:`, `data:`, `file:`, and base64-encoded `javascript:`)
        let badJS = try XCTUnwrap(URL(string: "https://out.redir.test/go?url=javascript%3Aalert(1)"))
        let badData = try XCTUnwrap(URL(string: "https://out.redir.test/go?url=data%3Atext%2Fhtml%2C%3Cscript%3Ealert(1)%3C%2Fscript%3E"))
        let badFile = try XCTUnwrap(URL(string: "https://out.redir.test/go?url=file%3A%2F%2F%2Fetc%2Fpasswd"))
        let badB64JS = try XCTUnwrap(
            URL(string: "https://b64.redir.test/out?url=\(Data("javascript:alert(1)".utf8).base64EncodedString())")
        )
        XCTAssertNil(blocker.sanitizeNavigationURL(badJS, sourceURL: nil), "Must reject extracted `javascript:` URL")
        XCTAssertNil(blocker.sanitizeNavigationURL(badData, sourceURL: nil), "Must reject extracted `data:` URL")
        XCTAssertNil(blocker.sanitizeNavigationURL(badFile, sourceURL: nil), "Must reject extracted `file:` URL")
        XCTAssertNil(blocker.sanitizeNavigationURL(badB64JS, sourceURL: nil), "Must reject base64-decoded `javascript:` URL")
    }

    // MARK: - 3. Domain-Scoped `$redirect` Folding & Lightweight Stubs (`gtm`, `ga`, `fingerprint2`)

    @MainActor
    func testDomainScopedRedirectFoldingZeroBytesUnmatchedAndRealWKWebViewStubCallbacks() async throws {
        let filterText = """
        ||imasdk.googleapis.com/js/sdkloader/ima3.js$script,redirect=google-ima.js,domain=ima-host.test
        ||googletagmanager.com/gtm.js$script,redirect=googletagmanager_gtm.js:5,domain=gtm-host.test|stubs-host.test
        ||google-analytics.com/analytics.js$script,redirect=google-analytics.com/analytics.js,domain=ga-host.test|stubs-host.test
        ||cdn.jsdelivr.net/npm/fingerprintjs2$script,redirect=fingerprint2.js,domain=fp2-host.test|stubs-host.test
        ||global-noop.test/ad.js$script,redirect=noopjs
        """

        // 1. Compiler folding: domain-scoped `$redirect` maps to canonical per-host scriptlets; domainless `$redirect=noopjs` never injects global JS
        let buckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(filterText)
        XCTAssertTrue(
            buckets.scriptletRules.contains { $0.primitive == "google-ima3" && $0.positiveDomains.contains("ima-host.test") },
            "Expected domain-scoped `$redirect=google-ima.js` to fold into `google-ima3` scriptlet"
        )
        XCTAssertTrue(
            buckets.scriptletRules.contains { $0.primitive == "googletagmanager-gtm" && $0.positiveDomains.contains("gtm-host.test") },
            "Expected domain-scoped `$redirect=googletagmanager_gtm.js:5` to fold into `googletagmanager-gtm` scriptlet"
        )
        XCTAssertTrue(
            buckets.scriptletRules.contains { $0.primitive == "google-analytics-ga" && $0.positiveDomains.contains("ga-host.test") },
            "Expected domain-scoped `$redirect=google-analytics.com/analytics.js` to fold into `google-analytics-ga` scriptlet"
        )
        XCTAssertTrue(
            buckets.scriptletRules.contains { $0.primitive == "fingerprint2-stub" && $0.positiveDomains.contains("fp2-host.test") },
            "Expected domain-scoped `$redirect=fingerprint2.js` to fold into `fingerprint2-stub` scriptlet"
        )
        XCTAssertFalse(
            buckets.scriptletRules.contains { $0.positiveDomains.isEmpty },
            "Domainless `$redirect=noopjs` must NOT inject global JS"
        )

        // 2. Per-host lookup via CleanroomContentBlocker yields 0 bytes on unmatched hosts
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p2-redirect-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: filterText)

        XCTAssertNotNil(blocker.scriptletSource(forHost: "ima-host.test"))
        XCTAssertNotNil(blocker.scriptletSource(forHost: "gtm-host.test"))
        XCTAssertNotNil(blocker.scriptletSource(forHost: "ga-host.test"))
        XCTAssertNotNil(blocker.scriptletSource(forHost: "fp2-host.test"))
        XCTAssertNil(
            blocker.scriptletSource(forHost: "unmatched-clean.test"),
            "Unmatched host must receive 0 bytes of redirected stub JS"
        )

        // 3. Real WKWebView execution: `dataLayer.push({ event, eventCallback })`, `ga('send', 'pageview', { hitCallback })`,
        //    and `Fingerprint2.get(cb)` invoke callbacks cleanly without hanging or leaking timers!
        let stubRuntimeJS = try XCTUnwrap(blocker.scriptletSource(forHost: "stubs-host.test"))
        let timerAuditJS = #"""
        (function() {
            const origSetInterval = window.setInterval;
            const origSetTimeout = window.setTimeout;
            const origClearTimeout = window.clearTimeout;
            const pending = new Set();
            window.__p2TimerAudit = {
                intervalCalls: 0,
                activeTimeouts: 0
            };
            window.setInterval = function() {
                window.__p2TimerAudit.intervalCalls += 1;
                return origSetInterval.apply(this, arguments);
            };
            window.setTimeout = function(fn, delay) {
                const extraArgs = Array.prototype.slice.call(arguments, 2);
                window.__p2TimerAudit.activeTimeouts += 1;
                let id;
                id = origSetTimeout.call(window, function() {
                    if (pending.delete(id)) {
                        window.__p2TimerAudit.activeTimeouts -= 1;
                    }
                    if (typeof fn === 'function') fn.apply(this, extraArgs);
                }, delay);
                pending.add(id);
                return id;
            };
            window.clearTimeout = function(id) {
                if (pending.delete(id)) {
                    window.__p2TimerAudit.activeTimeouts -= 1;
                }
                return origClearTimeout.call(this, id);
            };
        })();
        """#

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: timerAuditJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: stubRuntimeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        let html = """
        <!DOCTYPE html>
        <html>
        <body>
            <script>
            (function() {
                const res = {
                    gtmFired: false,
                    gaFired: false,
                    fp2Fired: false,
                    threw: false
                };
                try {
                    if (window.dataLayer && typeof window.dataLayer.push === 'function') {
                        window.dataLayer.push({
                            event: 'x',
                            eventCallback: function() { res.gtmFired = true; }
                        });
                    }
                    if (typeof window.ga === 'function') {
                        window.ga('send', 'pageview', {
                            hitCallback: function() { res.gaFired = true; }
                        });
                    }
                    if (window.Fingerprint2 && typeof window.Fingerprint2.get === 'function') {
                        window.Fingerprint2.get(function() {
                            res.fp2Fired = true;
                        });
                    }
                } catch (_) {
                    res.threw = true;
                }
                window.__p2StubReport = res;
            })();
            </script>
        </body>
        </html>
        """
        wv.loadHTMLString(html, baseURL: URL(string: "https://stubs-host.test/app"))

        var verifiedReport: [String: Any]?
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            if let dict = try? await wv.evaluateJavaScript("""
                (() => ({
                    gtmFired: Boolean(window.__p2StubReport && window.__p2StubReport.gtmFired),
                    gaFired: Boolean(window.__p2StubReport && window.__p2StubReport.gaFired),
                    fp2Fired: Boolean(window.__p2StubReport && window.__p2StubReport.fp2Fired),
                    threw: Boolean(window.__p2StubReport && window.__p2StubReport.threw),
                    intervalCalls: window.__p2TimerAudit ? window.__p2TimerAudit.intervalCalls : -1,
                    activeTimeouts: window.__p2TimerAudit ? window.__p2TimerAudit.activeTimeouts : -1
                }))()
                """) as? [String: Any],
               (dict["gtmFired"] as? Bool) == true,
               (dict["gaFired"] as? Bool) == true,
               (dict["fp2Fired"] as? Bool) == true,
               (dict["activeTimeouts"] as? NSNumber)?.intValue == 0 {
                verifiedReport = dict
                break
            }
        }

        let report = try XCTUnwrap(verifiedReport, "GTM / GA / Fingerprint2 stub callbacks did not complete cleanly in WKWebView")
        XCTAssertEqual(report["gtmFired"] as? Bool, true)
        XCTAssertEqual(report["gaFired"] as? Bool, true)
        XCTAssertEqual(report["fp2Fired"] as? Bool, true)
        XCTAssertEqual(report["threw"] as? Bool, false)
        XCTAssertEqual((report["intervalCalls"] as? NSNumber)?.intValue, 0, "Lightweight stubs must never leak recurring setInterval timers")
        XCTAssertEqual((report["activeTimeouts"] as? NSNumber)?.intValue, 0, "Lightweight stubs must settle with zero open setTimeout handles")
    }

    // MARK: - 4. `$strict3p` & `$denyallow` Compilation

    @MainActor
    func testStrict3PAndDenyAllowAtomicBlockIgnorePairCompilation() async throws {
        let filterText = """
        ||tracker-strict3p.test^$script,strict3p
        *$script,third-party,denyallow=googleapis.com|cloudflare.com,domain=site.test
        """
        let buckets = WebKitRuleCompiler.parseABPFilterTextToBuckets(filterText)

        // 1. `$strict3p` compiles to `load-type: ["third-party"]`
        let strict3PRule = buckets.blockAndCosmeticRules.first { rule in
            let act = (rule["action"] as? [String: Any])?["type"] as? String
            let trig = rule["trigger"] as? [String: Any]
            let urlFilter = trig?["url-filter"] as? String ?? ""
            return act == "block" && urlFilter.contains("tracker-strict3p")
        }
        let strictTrigger = try XCTUnwrap(strict3PRule?["trigger"] as? [String: Any], "`$strict3p` rule failed to compile")
        XCTAssertEqual(strictTrigger["load-type"] as? [String], ["third-party"])
        XCTAssertEqual(strictTrigger["resource-type"] as? [String], ["script"])

        // 2. `$denyallow=googleapis.com|cloudflare.com,domain=site.test` emits an atomic block + `ignore-previous-rules`
        //    group with matching `if-domain`, `resource-type`, and `load-type`
        let atomicGroup = try XCTUnwrap(
            buckets.scopedOrderedDNRGroups.first { group in
                guard let firstTrigger = group.first?["trigger"] as? [String: Any],
                      let ifDomains = firstTrigger["if-domain"] as? [String] else {
                    return false
                }
                return ifDomains.contains("*site.test")
            },
            "`$denyallow` must emit an atomic ordered group in `scopedOrderedDNRGroups`"
        )
        XCTAssertEqual(atomicGroup.count, 3, "Expected 1 block + 2 `ignore-previous-rules` entries for 2 denyallow domains")

        let blockEntry = atomicGroup[0]
        XCTAssertEqual((blockEntry["action"] as? [String: Any])?["type"] as? String, "block")
        let blockTrigger = try XCTUnwrap(blockEntry["trigger"] as? [String: Any])
        XCTAssertEqual(blockTrigger["if-domain"] as? [String], ["*site.test"])
        XCTAssertEqual(blockTrigger["resource-type"] as? [String], ["script"])
        XCTAssertEqual(blockTrigger["load-type"] as? [String], ["third-party"])

        let allowEntries = Array(atomicGroup.dropFirst())
        var matchedGoogleAPIs = false
        var matchedCloudflare = false
        for entry in allowEntries {
            XCTAssertEqual((entry["action"] as? [String: Any])?["type"] as? String, "ignore-previous-rules")
            let trig = try XCTUnwrap(entry["trigger"] as? [String: Any])
            XCTAssertEqual(trig["if-domain"] as? [String], ["*site.test"])
            XCTAssertEqual(trig["resource-type"] as? [String], ["script"])
            XCTAssertEqual(trig["load-type"] as? [String], ["third-party"])
            let uf = trig["url-filter"] as? String ?? ""
            if uf.contains("googleapis\\.com") { matchedGoogleAPIs = true }
            if uf.contains("cloudflare\\.com") { matchedCloudflare = true }
        }
        XCTAssertTrue(matchedGoogleAPIs, "Missing `ignore-previous-rules` allow entry for `googleapis.com`")
        XCTAssertTrue(matchedCloudflare, "Missing `ignore-previous-rules` allow entry for `cloudflare.com`")

        // 3. Verify emitted JSON compiles cleanly in real WebKit `WKContentRuleListStore`
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p2-denyallow-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: filterText)
        XCTAssertFalse(blocker.compiledNetworkLists.isEmpty, "Compiled `$strict3p` + `$denyallow` rules must produce a valid WebKit WKContentRuleList")
    }

    // MARK: - 5. Real-`WKWebView` Main-Frame Navigation Hygiene, Ordering & Loop Guard

    @MainActor
    func testRealWKWebViewNavigationHygieneRedirectLoopGuardAndBypassConditions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p2-nav-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let filterText = """
        *$removeparam=utm_source
        *$removeparam=fbclid
        ||tabunder-ad.test^$popup,third-party
        """
        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: filterText)

        // 5A. Direct real-WKWebView `decidePolicyFor` verification on `https://clean-target.test/article?id=42&utm_source=fb&fbclid=abc`
        do {
            let session = CleanroomWebKitSession(id: UUID(), isPrivate: true, contentBlocker: blocker)
            defer { session.teardown() }
            session.setShieldEnabled(true)
            let wv = session.ensureWebView()
            let spy = NavigationDecisionSpy(session: session)
            wv.navigationDelegate = spy

            let dirtyURL = try XCTUnwrap(URL(string: "https://clean-target.test/article?id=42&utm_source=fb&fbclid=abc"))
            wv.load(URLRequest(url: dirtyURL))

            for _ in 0..<120 {
                if spy.decisions.count >= 2 { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            wv.stopLoading()
            try await Task.sleep(for: .milliseconds(80))

            XCTAssertEqual(spy.decisions.count, 2, "Sanitized navigation must cancel dirty URL once and allow clean URL once with zero loop")
            XCTAssertEqual(spy.decisions.first?.url, dirtyURL.absoluteString)
            XCTAssertEqual(spy.decisions.first?.policy, .cancel)
            XCTAssertEqual(spy.decisions.last?.url, "https://clean-target.test/article?id=42")
            XCTAssertEqual(spy.decisions.last?.policy, .allow)

            // Verify Layer 4 `$popup` tab-under guard runs BEFORE URL hygiene (cancelled outright, never sanitized & loaded!)
            wv.loadHTMLString("<!DOCTYPE html><html><body><div id='src'></div></body></html>", baseURL: URL(string: "https://source-site.test/watch"))
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(40))
                if (try? await wv.evaluateJavaScript("document.readyState") as? String) == "complete" { break }
            }
            let beforePopBlocks = session.blockedPopupCount
            spy.decisions.removeAll()
            _ = try? await wv.evaluateJavaScript("window.location.replace('https://tabunder-ad.test/go?utm_source=fb');")
            for _ in 0..<25 {
                if session.blockedPopupCount > beforePopBlocks { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertGreaterThan(session.blockedPopupCount, beforePopBlocks, "Layer 4 `$popup` redirect must be cancelled before URL hygiene")
            XCTAssertFalse(
                spy.decisions.contains { $0.url == "https://tabunder-ad.test/go" && $0.policy == .allow },
                "Blocked `$popup` target must never be sanitized and allowed"
            )
        }

        // 5B. Full air-gapped loopback HTTP server testing real commit, 302 bounce loop guard, POST, `.backForward`, and shield-disabled host
        let server = LoopbackHygieneServer()
        let port = try await server.start()
        defer { server.stop() }
        XCTAssertGreaterThan(port, 0)

        // 5B-1. Real GET commit + server 302 bounce loop guard
        do {
            let session = CleanroomWebKitSession(id: UUID(), isPrivate: true, contentBlocker: blocker)
            defer { session.teardown() }
            session.setShieldEnabled(true)
            let wv = session.ensureWebView()

            session.load(urlString: "http://127.0.0.1:\(port)/article?id=42&utm_source=fb&fbclid=abc")
            for _ in 0..<120 {
                if wv.url?.absoluteString == "http://127.0.0.1:\(port)/article?id=42" && !session.isLoading {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(wv.url?.absoluteString, "http://127.0.0.1:\(port)/article?id=42")
            let articleReqs = server.recordedRequests().filter { $0.target.hasPrefix("/article") }
            XCTAssertEqual(articleReqs, [.init(method: "GET", target: "/article?id=42")], "Dirty tracking params must never reach the wire")

            // Server 302 loop guard: `/bounce?utm_source=loop` -> hygiene rewrites to `/bounce` -> server 302s back
            // to `/bounce?utm_source=loop` -> loop guard breaks loop cleanly after 1 bounce!
            session.load(urlString: "http://127.0.0.1:\(port)/bounce?utm_source=loop")
            for _ in 0..<120 {
                if wv.url?.absoluteString == "http://127.0.0.1:\(port)/bounce?utm_source=loop" && !session.isLoading {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(wv.url?.absoluteString, "http://127.0.0.1:\(port)/bounce?utm_source=loop")
            let bounceReqs = server.recordedRequests().filter { $0.target.hasPrefix("/bounce") }
            XCTAssertEqual(bounceReqs.count, 2, "302 bounce loop guard must terminate cleanly without infinite redirect loop")
        }

        // 5B-2. Real `POST` request passes through untouched
        do {
            let session = CleanroomWebKitSession(id: UUID(), isPrivate: true, contentBlocker: blocker)
            defer { session.teardown() }
            session.setShieldEnabled(true)
            let wv = session.ensureWebView()

            var postReq = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/submit?id=42&utm_source=fb&fbclid=abc")))
            postReq.httpMethod = "POST"
            postReq.httpBody = Data("field=value".utf8)
            postReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            wv.load(postReq)

            for _ in 0..<120 {
                if server.recordedRequests().contains(where: { $0.method == "POST" && $0.target.hasPrefix("/submit") }) {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            let postReqs = server.recordedRequests().filter { $0.target.hasPrefix("/submit") }
            XCTAssertEqual(
                postReqs,
                [.init(method: "POST", target: "/submit?id=42&utm_source=fb&fbclid=abc")],
                "POST navigations must pass through untouched without stripping query params"
            )
        }

        // 5B-3. Real `.backForward` history restore passes through untouched even with shield enabled
        do {
            let session = CleanroomWebKitSession(id: UUID(), isPrivate: true, contentBlocker: blocker)
            defer { session.teardown() }
            session.setShieldEnabled(false)
            let wv = session.ensureWebView()
            let spy = NavigationDecisionSpy(session: session)
            wv.navigationDelegate = spy

            session.load(urlString: "http://127.0.0.1:\(port)/hist1?id=1&utm_source=keep_hist")
            for _ in 0..<120 {
                if wv.url?.absoluteString == "http://127.0.0.1:\(port)/hist1?id=1&utm_source=keep_hist" && !session.isLoading {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(wv.url?.absoluteString, "http://127.0.0.1:\(port)/hist1?id=1&utm_source=keep_hist")

            session.load(urlString: "http://127.0.0.1:\(port)/hist2")
            for _ in 0..<120 {
                if wv.url?.absoluteString == "http://127.0.0.1:\(port)/hist2" && wv.canGoBack && !session.isLoading {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertTrue(wv.canGoBack)

            // Re-enable Shield before going back — `.backForward` restore must NOT strip params!
            session.setShieldEnabled(true)
            spy.decisions.removeAll()
            wv.goBack()

            for _ in 0..<120 {
                if wv.url?.path == "/hist1" && !session.isLoading {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(
                wv.url?.absoluteString,
                "http://127.0.0.1:\(port)/hist1?id=1&utm_source=keep_hist",
                "`.backForward` history restore must leave URL untouched"
            )
            XCTAssertFalse(
                spy.decisions.contains { $0.navigationType == .backForward && $0.policy == .cancel },
                "`.backForward` navigation must never be cancelled by URL hygiene"
            )
        }

        // 5B-4. Per-host shield-disabled site passes through untouched even when global Shield is enabled
        do {
            let disabledHostRule = SiteRuleRecord(host: "127.0.0.1", shieldMode: SiteShieldTier.off.rawValue)
            let session = CleanroomWebKitSession(
                id: UUID(),
                isPrivate: true,
                contentBlocker: blocker,
                siteRuleProvider: { host in host == "127.0.0.1" ? disabledHostRule : nil }
            )
            defer { session.teardown() }
            session.setShieldEnabled(true)
            let wv = session.ensureWebView()

            session.load(urlString: "http://127.0.0.1:\(port)/unshielded?id=42&utm_source=fb&fbclid=abc")
            for _ in 0..<120 {
                if wv.url?.absoluteString == "http://127.0.0.1:\(port)/unshielded?id=42&utm_source=fb&fbclid=abc" && !session.isLoading {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(wv.url?.absoluteString, "http://127.0.0.1:\(port)/unshielded?id=42&utm_source=fb&fbclid=abc")
            let unshieldedReqs = server.recordedRequests().filter { $0.target.hasPrefix("/unshielded") }
            XCTAssertEqual(
                unshieldedReqs,
                [.init(method: "GET", target: "/unshielded?id=42&utm_source=fb&fbclid=abc")],
                "Shield-disabled hosts must pass through untouched"
            )
        }
    }

    // MARK: - 6. Efficiency Micro-Benchmark (500 Hygiene Rules, 1,000 Clean URLs < 50 ms)

    @MainActor
    func testURLHygieneFastPathEfficiency500Rules1000CleanURLsUnder50ms() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-p2-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var rules: [String] = []
        rules.reserveCapacity(500)
        for i in 0..<350 {
            rules.append("||trk-host-\(i).test^$removeparam=p_\(i)")
        }
        for i in 0..<50 {
            rules.append("*$removeparam=global_trk_\(i)")
        }
        for i in 0..<100 {
            rules.append("||redir-host-\(i).test/go$urlskip=?url")
        }

        let blocker = try await makeOfflineBlocker(in: tempDir, filterPayload: rules.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(blocker.compiledURLHygieneRuleCount, 500)

        let cleanURLs: [URL] = (0..<10).compactMap { idx in
            URL(string: "https://clean-bench-\(idx).test/articles/2026/performance-check")
        }
        XCTAssertEqual(cleanURLs.count, 10)
        let sourceURL = URL(string: "https://portal.bench.test/home")

        // Warm up
        for url in cleanURLs {
            XCTAssertNil(blocker.sanitizeNavigationURL(url, sourceURL: sourceURL))
        }

        let clock = ContinuousClock()
        var modifiedCount = 0
        let elapsed = clock.measure {
            for i in 0..<1_000 {
                if blocker.sanitizeNavigationURL(cleanURLs[i % cleanURLs.count], sourceURL: sourceURL) != nil {
                    modifiedCount += 1
                }
            }
        }

        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        XCTAssertEqual(modifiedCount, 0)
        XCTAssertLessThan(
            elapsedMs,
            50.0,
            "1,000 clean-URL sanitizeNavigationURL calls with 500 rules took \(String(format: "%.2f", elapsedMs)) ms (budget: < 50 ms)"
        )
    }
}
