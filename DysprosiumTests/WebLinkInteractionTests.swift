import UIKit
import WebKit
import XCTest
@testable import Dysprosium

final class WebLinkInteractionTests: XCTestCase {
    @MainActor
    func testCommandClickOpensExactlyOneBackgroundTabInTheSameScope() async throws {
        typealias Destination = CleanroomWebKitSession.ModifiedLinkDestination
        let command = try XCTUnwrap(Destination(type: .linkActivated, modifiers: .command, buttons: .primary))
        XCTAssertEqual(command, .background)
        XCTAssertEqual(Destination(type: .linkActivated, modifiers: [.command, .shift], buttons: .primary), .foreground)
        XCTAssertEqual(Destination(type: .linkActivated, modifiers: [], buttons: .button(3)), .background)
        XCTAssertNil(Destination(type: .linkActivated, modifiers: [], buttons: .primary))
        XCTAssertNil(Destination(type: .formSubmitted, modifiers: .command, buttons: .primary))
        XCTAssertNil(Destination(type: .other, modifiers: .command, buttons: .primary))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        store.tabBudgetOverride = .resolve(mode: .saver, isMacCatalyst: true, physicalMemoryBytes: 8 << 30)
        let url = try XCTUnwrap(URL(string: "https://links.test/reader"))
        for isPrivate in [false, true] {
            let source = isPrivate ? store.openNewTab(isPrivate: true, activate: true) : store.activeSession
            let originalCount = store.tabs.count
            source.onOpenLinkInTab?(url, source.isPrivate, command == .foreground)
            XCTAssertEqual(store.tabs.count, originalCount + 1)
            XCTAssertEqual(store.activeTabID, source.id)
            let opened = try XCTUnwrap(store.tabs.last)
            XCTAssertEqual(opened.profileID, source.profileID)
            XCTAssertEqual(opened.isPrivate, source.isPrivate)
            XCTAssertEqual(opened.currentURLString, url.absoluteString)
            XCTAssertTrue(opened.hasDeferredRestoreURL)
        }
    }

    @MainActor
    func testLinkTargetsInWebKitAcrossComponentBoundaries() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(
            source: BrowserInjectedScripts.contextMenuTargetProbe,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient
        ))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 720), configuration: config)
        defer { web.stopLoading() }
        web.loadHTMLString("""
            <!doctype html><meta http-equiv="Content-Security-Policy" content="img-src 'none'">
            <base href="https://links.test/docs/">
            <a id="one" href="reader"><img id="photo" src="cover.jpg"></a>
            <a id="two" href="reader" style="display:block;margin-top:180px"><b id="title">Read</b></a>
            <div id="host"></div>
            <svg><a href="/diagram"><text id="svgText">svg</text></a></svg>
            <map name="map"><area id="area" href="/map"></map>
            <span role="link" data-href="part"><i id="custom">Part</i></span>
            <button id="button" onclick="location.href='/not-a-link'">Action</button>
            <a id="script" href="javascript:void(0)">Script</a>
            <a id="empty" href="">Empty</a><a id="local" href="#">UI toggle</a>
            <a id="mail" href="mailto:test@links.test">Mail</a>
            <script>
            document.getElementById('host').attachShadow({mode:'open'}).innerHTML =
              '<a href="../component"><span id="inner">Inner</span></a>';
            </script>
            """, baseURL: URL(string: "https://links.test/"))
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let ready = try? await web.evaluateJavaScript("!!document.getElementById('host')?.shadowRoot") as? Bool, ready { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        let result = try await web.evaluateJavaScript("""
            (() => {
                \(BrowserInjectedScripts.contextMenuTargetResolver)
                const answers = {};
                document.addEventListener('pointerdown', event => {
                    const path = event.composedPath();
                    const hit = contextTarget(path);
                    answers[path[0].id] = hit?.href || '';
                    if (hit?.imgSrc) answers.image = hit.imgSrc;
                    if (hit?.element) answers[path[0].id + 'Element'] = hit.element.id;
                }, true);
                for (const id of ['photo','title','svgText','area','custom','button','script','empty','local','mail','inner']) {
                    const item = document.getElementById(id) || document.getElementById('host').shadowRoot.getElementById(id);
                    item.dispatchEvent(new PointerEvent('pointerdown', { composed:true, bubbles:true, pointerType:'touch' }));
                }
                answers.synthetic = window.__dysprosiumTakePressedLink();
                return answers;
            })()
            """, contentWorld: .defaultClient)
        let values = try XCTUnwrap(result as? [String: String])
        XCTAssertEqual(values["photo"], "https://links.test/docs/reader")
        XCTAssertEqual(values["image"], "https://links.test/docs/cover.jpg")
        XCTAssertEqual(values["title"], values["photo"])
        XCTAssertEqual(values["photoElement"], "one")
        XCTAssertEqual(values["titleElement"], "two")
        XCTAssertEqual(values["svgText"], "https://links.test/diagram")
        XCTAssertEqual(values["area"], "https://links.test/map")
        XCTAssertEqual(values["custom"], "https://links.test/docs/part")
        XCTAssertEqual(values["inner"], "https://links.test/component")
        for key in ["button", "script", "empty", "local", "mail", "synthetic"] {
            XCTAssertEqual(values[key], "", "Unexpected link for \(key)")
        }
        let pageAccess = try await web.evaluateJavaScript("typeof window.__dysprosiumTakePressedLink")
        XCTAssertEqual(pageAccess as? String, "undefined")
    }
}
