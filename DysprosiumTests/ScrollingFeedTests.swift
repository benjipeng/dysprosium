import UIKit
import WebKit
import XCTest
@testable import Dysprosium

/// Exercise the actual injected scripts on a changing feed. Count work instead of
/// asserting runner-dependent frame rates or comparing network response times.
final class ScrollingFeedTests: XCTestCase {
    @MainActor
    func testScrollingFeedFiltersNewAndReusedCardsWithoutRescanningUnrelatedComponents() async throws {
        let filters = """
        feed.test##+js(rc, locked, .card)
        feed.test##+js(ra, inert, .card)
        feed.test#%#//scriptlet('remove-in-shadow-dom', '.shadow-ad')
        feed.test#?#article.card:has-text(Sponsored)
        feed.test#?#aside.tail:has-text(Promoted):remove()
        """
        let rules = WebKitRuleCompiler.parseABPFilterTextToBuckets(filters, allowTrustedScriptlets: true)
        XCTAssertEqual(rules.scriptletRules.count, 3)
        XCTAssertEqual(rules.proceduralRules.count, 2)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = config.userContentController

        // The two content worlds have distinct JS prototypes but share DOM attributes.
        let counter = """
        (() => {
            const query = Document.prototype.querySelectorAll;
            Document.prototype.querySelectorAll = function(selector) {
                const root = this.documentElement;
                if (root && root.hasAttribute('data-count') && ['.card', 'article.card'].includes(selector)) {
                    root.dataset.globalQueries = String(1 + Number(root.dataset.globalQueries || 0));
                }
                return query.call(this, selector);
            };
            const shadowQuery = ShadowRoot.prototype.querySelectorAll;
            ShadowRoot.prototype.querySelectorAll = function(selector) {
                const root = document.documentElement;
                if (root && root.hasAttribute('data-count') && selector === '.shadow-ad' && this.host.id !== 'changed') {
                    root.dataset.unrelated = 'yes';
                }
                return shadowQuery.call(this, selector);
            };
        })();
        """
        for world in [WKContentWorld.page, .defaultClient] {
            controller.addUserScript(WKUserScript(
                source: counter, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world
            ))
        }
        controller.addUserScript(WKUserScript(
            source: BrowserInjectedScripts.buildScriptletRuntimeScript(rules: rules.scriptletRules),
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page
        ))
        controller.addUserScript(WKUserScript(
            source: BrowserInjectedScripts.buildProceduralRuntimeScript(proceduralRules: rules.proceduralRules),
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient
        ))

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        let web = WKWebView(frame: host.view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(web)
        window.isHidden = false
        defer {
            web.stopLoading()
            window.isHidden = true
            window.rootViewController = nil
        }

        web.loadHTMLString("""
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>header{position:sticky;top:0}article{display:grid;min-height:90px}main{overflow:auto;height:340px}</style>
        <main id="feed"><header>Reading list</header>
          <article class="card locked" id="reused" inert>Story</article>
          <article class="card" id="first">Sponsored</article>
        </main>
        <script>
          const feed = document.getElementById('feed');
          for (let i = 0; i < 12; i++) {
              const el = document.createElement('article');
              el.id = i === 0 ? 'changed' : 'stable-' + i;
              feed.append(el);
              el.attachShadow({mode: 'open'}).innerHTML = '<span>Article</span><span class="shadow-ad"></span>';
          }
        </script>
        """, baseURL: URL(string: "https://feed.test/reader"))
        try await waitFor("""
            document.readyState === 'complete' && document.getElementById('first')?.style.display === 'none' &&
            !document.getElementById('reused').hasAttribute('inert') &&
            document.getElementById('stable-11').shadowRoot.childElementCount === 1
            """, in: web)

        _ = try await web.evaluateJavaScript("""
        (() => {
            const feed = document.getElementById('feed');
            const reused = document.getElementById('reused');
            const changed = document.getElementById('changed').shadowRoot;
            let batch = 0;
            function appendBatch() {
                const fragment = document.createDocumentFragment();
                for (let i = 0; i < 12; i++) {
                    const card = document.createElement('article');
                    card.className = 'card locked';
                    card.setAttribute('inert', '');
                    card.innerHTML = '<section><b>' + (i % 3 === 0 ? 'Sponsored' : 'News') +
                        '</b><button>Save</button><div><span>Details</span></div></section>';
                    fragment.append(card);
                }
                feed.append(fragment);
                feed.scrollTop += 72;
                feed.dispatchEvent(new Event('scroll'));
                if (++batch < 8) { requestAnimationFrame(appendBatch); return; }
                reused.classList.add('locked');
                reused.setAttribute('inert', '');
                reused.textContent = 'Sponsored update';
                changed.append(Object.assign(document.createElement('i'), {className: 'shadow-ad'}));
                feed.insertAdjacentHTML('beforeend', '<aside class="tail">Promoted</aside>');
                window.feedComplete = true;
            }
            requestAnimationFrame(() => requestAnimationFrame(() => {
                document.documentElement.dataset.count = '1';
                appendBatch();
            }));
        })()
        """)
        try await waitFor("""
            window.feedComplete && document.getElementById('changed').shadowRoot.childElementCount === 1 &&
            !document.querySelector('.locked, [inert], .tail') &&
            document.getElementById('reused').style.display === 'none' &&
            Array.from(document.getElementsByClassName('card')).filter(n => n.style.display === 'none').length === 34
            """, in: web)
        let stats = try await web.evaluateJavaScript("""
            (() => {
                const data = document.documentElement.dataset;
                return { queries: Number(data.globalQueries || 0), unrelated: data.unrelated === 'yes' ? 1 : 0,
                         visible: Array.from(document.getElementsByClassName('card')).filter(n => n.style.display !== 'none').length };
            })()
            """) as? [String: NSNumber]
        let counts = try XCTUnwrap(stats)
        print("Scrolling feed (96 additions, 1 reused card, 12 shadow roots): \(counts)")
        XCTAssertEqual(counts["visible"]?.intValue, 64)
        XCTAssertEqual(counts["queries"]?.intValue, 0, "A batch of new cards must not trigger a document query")
        XCTAssertEqual(counts["unrelated"]?.intValue, 0, "Only the mutated shadow root should be queried")
    }

    @MainActor
    private func waitFor(_ condition: String, in web: WKWebView) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while ContinuousClock.now < deadline {
            if let ready = try? await web.evaluateJavaScript(condition) as? Bool, ready { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Feed did not reach the expected state: \(condition)")
    }
}
