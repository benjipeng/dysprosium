import Foundation
import PDFKit
import SQLite3
import WebKit
import XCTest
@testable import Dysprosium

final class TabLifecycleAndCachingTests: XCTestCase {
    private func makeTempDir(_ suffix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-tab-lifecycle-\(suffix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeMinimalPDFFile(in dir: URL, name: String = "sample.pdf") throws -> URL {
        let url = dir.appendingPathComponent(name)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 200))
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 20, y: 20, width: 160, height: 160))
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    func testPlatformAndRAMBudgetResolutionIncludingUsableRAMRounding() {
        let gib: UInt64 = 1024 * 1024 * 1024

        let mac8Balanced = TabCachingBudget.resolve(mode: .balanced, isMacCatalyst: true, physicalMemoryBytes: 8 * gib)
        XCTAssertEqual(mac8Balanced.maxLiveWebViews, 14)
        XCTAssertEqual(mac8Balanced.maxInactiveProfileLiveWebViews, 4)
        XCTAssertEqual(mac8Balanced.idleHibernationInterval, 30 * 60)
        XCTAssertTrue(mac8Balanced.preloadBackgroundTabs)

        let mac16Balanced = TabCachingBudget.resolve(mode: .balanced, isMacCatalyst: true, physicalMemoryBytes: 16 * gib)
        XCTAssertEqual(mac16Balanced.maxLiveWebViews, 20)
        XCTAssertEqual(mac16Balanced.maxInactiveProfileLiveWebViews, 6)
        XCTAssertEqual(mac16Balanced.aggressiveMemoryWarningCap, 4)
        XCTAssertTrue(mac16Balanced.preloadBackgroundTabs)

        let mac32Balanced = TabCachingBudget.resolve(mode: .balanced, isMacCatalyst: true, physicalMemoryBytes: 32 * gib)
        XCTAssertEqual(mac32Balanced.maxLiveWebViews, 28)
        XCTAssertEqual(mac32Balanced.maxInactiveProfileLiveWebViews, 8)

        let macSaver = TabCachingBudget.resolve(mode: .saver, isMacCatalyst: true, physicalMemoryBytes: 16 * gib)
        XCTAssertEqual(macSaver.maxLiveWebViews, 8)
        XCTAssertEqual(macSaver.idleHibernationInterval, 10 * 60)
        XCTAssertFalse(macSaver.preloadBackgroundTabs)

        let macPerf = TabCachingBudget.resolve(mode: .performance, isMacCatalyst: true, physicalMemoryBytes: 16 * gib)
        XCTAssertEqual(macPerf.maxLiveWebViews, 36)
        XCTAssertNil(macPerf.idleHibernationInterval)
        XCTAssertTrue(macPerf.preloadBackgroundTabs)

        let ios6Balanced = TabCachingBudget.resolve(mode: .balanced, isMacCatalyst: false, physicalMemoryBytes: 6 * gib)
        XCTAssertEqual(ios6Balanced.maxLiveWebViews, 4)
        XCTAssertEqual(ios6Balanced.maxInactiveProfileLiveWebViews, 1)
        XCTAssertEqual(ios6Balanced.aggressiveMemoryWarningCap, 1)
        XCTAssertFalse(ios6Balanced.preloadBackgroundTabs)

        // 8 GB iOS/iPadOS devices report ~7.6 GiB usable RAM after kernel/GPU carveouts.
        let usable8GBBytes = UInt64(7.6 * Double(gib))
        let ios8Balanced = TabCachingBudget.resolve(mode: .balanced, isMacCatalyst: false, physicalMemoryBytes: usable8GBBytes)
        XCTAssertEqual(ios8Balanced.maxLiveWebViews, 6)
        XCTAssertEqual(ios8Balanced.idleHibernationInterval, 15 * 60)
        XCTAssertFalse(ios8Balanced.preloadBackgroundTabs)

        let ios8Perf = TabCachingBudget.resolve(mode: .performance, isMacCatalyst: false, physicalMemoryBytes: usable8GBBytes)
        XCTAssertEqual(ios8Perf.maxLiveWebViews, 10)
    }

    @MainActor
    func testBackgroundPreloadWithinBudgetAndDeferWhenFullOrDisabled() async throws {
        let dir = try makeTempDir("bg-preload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 4,
            maxInactiveProfileLiveWebViews: 2,
            aggressiveMemoryWarningCap: 2,
            idleHibernationInterval: 30 * 60,
            preloadBackgroundTabs: true
        )

        let activeTab = store.activeSession
        activeTab.load(urlString: "https://example.com/1")
        XCTAssertTrue(activeTab.hasLiveWebView)
        XCTAssertEqual(store.liveWebViewCount, 1)

        // Preload 3 background tabs up to cap 4; none should evict earlier queued tabs.
        let bg1 = store.openNewTab(urlString: "https://example.com/2", isPrivate: false, activate: false)
        let bg2 = store.openNewTab(urlString: "https://example.com/3", isPrivate: false, activate: false)
        let bg3 = store.openNewTab(urlString: "https://example.com/4", isPrivate: false, activate: false)

        XCTAssertEqual(store.activeTabID, activeTab.id)
        XCTAssertTrue(bg1.hasLiveWebView)
        XCTAssertTrue(bg2.hasLiveWebView)
        XCTAssertTrue(bg3.hasLiveWebView)
        XCTAssertTrue(bg1.wasLoadedInBackgroundWithoutActivation)
        XCTAssertEqual(bg1.lifecycleState, .active)
        XCTAssertEqual(store.liveWebViewCount, 4)

        // 5th tab exceeds budget -> defers cleanly without thrashing already-preloaded tabs.
        let bg4 = store.openNewTab(urlString: "https://example.com/5", isPrivate: false, activate: false)
        XCTAssertFalse(bg4.hasLiveWebView)
        XCTAssertTrue(bg4.hasDeferredRestoreURL)
        XCTAssertEqual(bg4.lifecycleState, .deferred)
        XCTAssertEqual(store.liveWebViewCount, 4)
        XCTAssertEqual(store.sleepingTabCount, 1)

        // Activating bg1 clears its background preload flag.
        store.switchToTab(id: bg1.id)
        XCTAssertFalse(bg1.wasLoadedInBackgroundWithoutActivation)
        XCTAssertNil(bg1.lastDeactivatedAt)

        // When background preloading is disabled (Saver / mobile), background opens always defer.
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 10,
            maxInactiveProfileLiveWebViews: 2,
            aggressiveMemoryWarningCap: 1,
            idleHibernationInterval: 600,
            preloadBackgroundTabs: false
        )
        let deferredTab = store.openNewTab(urlString: "https://example.com/6", isPrivate: false, activate: false)
        XCTAssertFalse(deferredTab.hasLiveWebView)
        XCTAssertEqual(deferredTab.lifecycleState, .deferred)
    }

    @MainActor
    func testPinningOrderingProtectionCloseOthersAndAggressiveEvictsUnpinnedBeforePinned() async throws {
        let dir = try makeTempDir("pinning")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 5,
            maxInactiveProfileLiveWebViews: 2,
            aggressiveMemoryWarningCap: 2,
            idleHibernationInterval: 1800,
            preloadBackgroundTabs: false
        )

        // Create 4 tabs: tabA (oldest, will be pinned), tabB, tabC (newer unpinned), tabD (active).
        let tabA = store.activeSession
        tabA.load(urlString: "https://example.com/a")
        let tabB = store.openNewTab(urlString: "https://example.com/b", activate: true)
        let tabC = store.openNewTab(urlString: "https://example.com/c", activate: true)
        let tabD = store.openNewTab(urlString: "https://example.com/d", activate: true)
        XCTAssertEqual(store.activeProfileTabs.map(\.id), [tabA.id, tabB.id, tabC.id, tabD.id])

        // Pin A (oldest in LRU): pinned partition strictly leads [A, B, C, D].
        XCTAssertTrue(store.setTabPinned(id: tabA.id, pinned: true))
        XCTAssertTrue(tabA.isPinned)

        // Aggressive OS memory warning (cap 2) MUST evict newer unpinned B & C in Pass 2
        // and preserve older pinned tab A alongside active tab D!
        store.enforceLiveWebViewBudget(aggressive: true)
        XCTAssertEqual(store.liveWebViewCount, 2)
        XCTAssertTrue(tabD.hasLiveWebView, "Active tab must remain live")
        XCTAssertTrue(tabA.hasLiveWebView, "Older pinned tab must survive ahead of newer unpinned tabs")
        XCTAssertTrue(tabB.isHibernated, "Unpinned tab B must be evicted before pinned tab A")
        XCTAssertTrue(tabC.isHibernated, "Unpinned tab C must be evicted before pinned tab A")

        // Now lower aggressive cap to 1: Pass 3 reclaims pinned tab A while keeping isPinned = true.
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 5,
            maxInactiveProfileLiveWebViews: 2,
            aggressiveMemoryWarningCap: 1,
            idleHibernationInterval: 1800,
            preloadBackgroundTabs: false
        )
        store.enforceLiveWebViewBudget(aggressive: true)
        XCTAssertEqual(store.liveWebViewCount, 1)
        XCTAssertTrue(tabD.hasLiveWebView)
        XCTAssertTrue(tabA.isPinned)
        XCTAssertTrue(tabA.isHibernated)

        // Pin C as well -> [A, C, B, D]; verify reorder boundary & duplicate placement.
        XCTAssertTrue(store.setTabPinned(id: tabC.id, pinned: true))
        XCTAssertEqual(store.activeProfileTabs.map(\.id), [tabA.id, tabC.id, tabB.id, tabD.id])
        XCTAssertTrue(store.moveTab(id: tabC.id, toSlotOf: tabA.id))
        XCTAssertEqual(store.activeProfileTabs.map(\.id), [tabC.id, tabA.id, tabB.id, tabD.id])
        XCTAssertFalse(store.moveTab(id: tabA.id, toSlotOf: tabB.id), "Cannot drag across pinned/unpinned boundary")

        // Duplicating a pinned tab inserts an unpinned copy after the pinned partition.
        store.duplicateTab(id: tabC.id)
        let afterDup = store.activeProfileTabs
        XCTAssertEqual(afterDup.count, 5)
        XCTAssertEqual(afterDup[0].id, tabC.id)
        XCTAssertEqual(afterDup[1].id, tabA.id)
        XCTAssertFalse(afterDup[2].isPinned)

        // Close Other Tabs keeps pinned tabs safe by default.
        let dupTab = afterDup[2]
        store.closeOtherTabs(keeping: dupTab.id)
        XCTAssertEqual(store.activeProfileTabs.map(\.id), [tabC.id, tabA.id, dupTab.id])
    }

    @MainActor
    func testOpenerProtectionExpiresAfterTTLAndEligibleCountIsReadOnly() async throws {
        let dir = try makeTempDir("opener-ttl")
        defer { try? FileManager.default.removeItem(at: dir) }

        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        store.nowProvider = { clock }
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 2,
            maxInactiveProfileLiveWebViews: 1,
            aggressiveMemoryWarningCap: 1,
            idleHibernationInterval: nil,
            preloadBackgroundTabs: false,
            maxProtectedOpenerAge: 120
        )

        let opener = store.activeSession
        opener.load(urlString: "https://example.com/opener")
        let childConfig = WKWebViewConfiguration()
        _ = store.openChildTab(
            configuration: childConfig,
            initialURL: URL(string: "https://example.com/oauth"),
            isPrivate: false,
            openerTabID: opener.id
        )
        let third = store.openNewTab(urlString: "https://example.com/third", activate: true)

        // At t = 0 (< 120s TTL): opener is protected, so child is evicted instead of opener.
        XCTAssertTrue(opener.hasLiveWebView)
        XCTAssertTrue(third.hasLiveWebView)
        XCTAssertEqual(store.liveWebViewCount, 2)
        XCTAssertEqual(store.eligibleBackgroundSleepTabCount, 0)

        // Advance past 120s TTL: reading `eligibleBackgroundSleepTabCount` is pure/read-only and sees opener eligible.
        clock = clock.addingTimeInterval(180)
        XCTAssertEqual(store.eligibleBackgroundSleepTabCount, 1)

        let fourth = store.openNewTab(urlString: "https://example.com/fourth", activate: true)
        XCTAssertFalse(opener.hasLiveWebView)
        XCTAssertTrue(opener.isHibernated)
        XCTAssertTrue(third.hasLiveWebView)
        XCTAssertTrue(fourth.hasLiveWebView)
    }

    @MainActor
    func testIdleHibernationSweepRespectsActivePinnedAndPerformanceMode() async throws {
        let dir = try makeTempDir("idle-sweep")
        defer { try? FileManager.default.removeItem(at: dir) }

        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        store.nowProvider = { clock }
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 10,
            maxInactiveProfileLiveWebViews: 4,
            aggressiveMemoryWarningCap: 2,
            idleHibernationInterval: 30 * 60,
            preloadBackgroundTabs: true
        )

        let tabA = store.activeSession
        tabA.load(urlString: "https://example.com/a")
        let tabB = store.openNewTab(urlString: "https://example.com/b", activate: true)
        let tabC = store.openNewTab(urlString: "https://example.com/c", activate: true)
        XCTAssertTrue(store.setTabPinned(id: tabB.id, pinned: true))
        XCTAssertEqual(store.activeTabID, tabC.id)

        // After 20 minutes (< 30 min threshold): nothing sleeps.
        clock = clock.addingTimeInterval(20 * 60)
        XCTAssertEqual(store.hibernateIdleTabs(), 0)
        XCTAssertTrue(tabA.hasLiveWebView)

        // After 35 minutes (>= 30 min): unpinned inactive tab A sleeps; pinned B & active C stay live.
        clock = clock.addingTimeInterval(15 * 60)
        XCTAssertEqual(store.hibernateIdleTabs(), 1)
        XCTAssertFalse(tabA.hasLiveWebView)
        XCTAssertTrue(tabA.isHibernated)
        XCTAssertTrue(tabB.hasLiveWebView)
        XCTAssertTrue(tabC.hasLiveWebView)

        // Unpin B and disable idle timeout (Performance mode): even +5 hours sleeps 0 tabs.
        XCTAssertTrue(store.setTabPinned(id: tabB.id, pinned: false))
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 20,
            maxInactiveProfileLiveWebViews: 8,
            aggressiveMemoryWarningCap: 4,
            idleHibernationInterval: nil,
            preloadBackgroundTabs: true
        )
        clock = clock.addingTimeInterval(5 * 3600)
        XCTAssertEqual(store.hibernateIdleTabs(), 0)
        XCTAssertTrue(tabB.hasLiveWebView)
    }

    @MainActor
    func testManualSleepWakeAndHibernateAllInactive() async throws {
        let dir = try makeTempDir("manual-sleep")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 10,
            maxInactiveProfileLiveWebViews: 4,
            aggressiveMemoryWarningCap: 2,
            idleHibernationInterval: 1800,
            preloadBackgroundTabs: true
        )

        let tab1 = store.activeSession
        tab1.load(urlString: "https://example.com/1")
        let tab2 = store.openNewTab(urlString: "https://example.com/2", activate: true)
        let tab3 = store.openNewTab(urlString: "https://example.com/3", activate: true)
        XCTAssertTrue(store.setTabPinned(id: tab2.id, pinned: true))

        // Active tab cannot be manually hibernated.
        XCTAssertFalse(store.hibernateTab(id: tab3.id))
        XCTAssertTrue(store.hibernateTab(id: tab1.id))
        XCTAssertEqual(tab1.lifecycleState, .hibernated)
        XCTAssertEqual(store.sleepingTabCount, 1)

        // Wake tab1 silently in background without changing activeTabID.
        XCTAssertTrue(store.wakeTab(id: tab1.id, activate: false))
        XCTAssertEqual(store.activeTabID, tab3.id)
        XCTAssertTrue(tab1.hasLiveWebView)
        XCTAssertEqual(tab1.lifecycleState, .active)

        // Hibernate all eligible inactive tabs sleeps unpinned tab1, keeping pinned tab2 and active tab3 live.
        XCTAssertEqual(store.eligibleBackgroundSleepTabCount, 1)
        XCTAssertEqual(store.hibernateAllInactiveTabs(), 1)
        XCTAssertEqual(tab1.lifecycleState, .hibernated)
        XCTAssertTrue(tab2.hasLiveWebView)
        XCTAssertTrue(tab3.hasLiveWebView)
        XCTAssertEqual(store.eligibleBackgroundSleepTabCount, 0)
    }

    @MainActor
    func testPDFTabWithUnderlyingWebViewSurvivesHibernationAndWebContentTermination() async throws {
        let dir = try makeTempDir("pdf-survive")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = try makeMinimalPDFFile(in: dir)
        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 2,
            maxInactiveProfileLiveWebViews: 1,
            aggressiveMemoryWarningCap: 1,
            idleHibernationInterval: 1800,
            preloadBackgroundTabs: false
        )

        // Tab 1 has a live underlying WKWebView AND an open inline PDF layered above it.
        let pdfTab = store.activeSession
        pdfTab.load(urlString: "https://example.com/article")
        XCTAssertTrue(pdfTab.hasLiveWebView)
        pdfTab.openLocalPDF(fileURL: pdfURL, displayTitle: "Sample Paper")
        for _ in 0..<100 where pdfTab.activePDF == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(pdfTab.activePDF)
        XCTAssertTrue(pdfTab.hasLiveWebView)
        XCTAssertFalse(pdfTab.canBePutToSleep, "Active PDF tabs must not advertise manual WebView sleep")

        // Switch away and trigger budget hibernation on the underlying WKWebView.
        let other1 = store.openNewTab(urlString: "https://example.com/other1", activate: true)
        let other2 = store.openNewTab(urlString: "https://example.com/other2", activate: true)
        XCTAssertEqual(store.activeTabID, other2.id)

        // Even after underlying WKWebView is reclaimed, the PDF must remain intact and NOT marked hibernated.
        pdfTab.hibernateWebView()
        XCTAssertFalse(pdfTab.hasLiveWebView)
        XCTAssertFalse(pdfTab.isHibernated)
        XCTAssertNotNil(pdfTab.activePDF)
        XCTAssertEqual(pdfTab.lifecycleState, .active)

        // Switching back to the PDF tab must NOT reload the underlying webpage or dismiss the PDF.
        store.switchToTab(id: pdfTab.id)
        XCTAssertNotNil(pdfTab.activePDF)
        XCTAssertEqual(pdfTab.activePDF?.displayTitle, "Sample Paper")
        XCTAssertFalse(pdfTab.hasLiveWebView)

        // Also test WebContent termination on an underlying WKWebView while viewing a PDF.
        let underlyingWV = pdfTab.ensureWebView()
        pdfTab.webViewWebContentProcessDidTerminate(underlyingWV)
        XCTAssertFalse(pdfTab.hasLiveWebView)
        XCTAssertFalse(pdfTab.isHibernated)
        XCTAssertNotNil(pdfTab.activePDF)
        _ = other1
    }

    @MainActor
    func testProbeAudibleMediaPlaybackDistinguishesMutedFromAudibleAndCrossOriginIframe() async throws {
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let navDelegate = TestNavigationWaiter()
        wv.navigationDelegate = navDelegate

        // 1. Top-frame playing muted <video> with no cross-origin iframe -> false (silent autoplay).
        try await navDelegate.loadHTML("<!doctype html><html><body><video id=\"v\" muted></video></body></html>", in: wv)
        _ = try await wv.callAsyncJavaScript(
            """
            const v = document.getElementById('v');
            Object.defineProperty(v, 'paused', { get: () => false, configurable: true });
            Object.defineProperty(v, 'ended', { get: () => false, configurable: true });
            Object.defineProperty(v, 'muted', { get: () => true, configurable: true });
            Object.defineProperty(v, 'volume', { get: () => 0, configurable: true });
            """,
            contentWorld: .defaultClient
        )
        let mutedResult = await CleanroomWebKitSession.probeAudibleMediaPlayback(in: wv)
        XCTAssertFalse(mutedResult, "Muted autoplay video must NOT be misclassified as audible")

        // 2. Top-frame playing unmuted <video> -> true.
        _ = try await wv.callAsyncJavaScript(
            """
            const v = document.getElementById('v');
            Object.defineProperty(v, 'muted', { get: () => false, configurable: true });
            Object.defineProperty(v, 'volume', { get: () => 0.8, configurable: true });
            """,
            contentWorld: .defaultClient
        )
        let audibleResult = await CleanroomWebKitSession.probeAudibleMediaPlayback(in: wv)
        XCTAssertTrue(audibleResult, "Unmuted playing video must be classified as audible")

        // 3. Muted top-frame <video> alongside an opaque cross-origin <iframe> -> conservatively true.
        _ = try await wv.callAsyncJavaScript(
            """
            const v = document.getElementById('v');
            Object.defineProperty(v, 'muted', { get: () => true, configurable: true });
            Object.defineProperty(v, 'volume', { get: () => 0, configurable: true });
            const f = document.createElement('iframe');
            Object.defineProperty(f, 'contentDocument', { get: () => null, configurable: true });
            document.body.appendChild(f);
            """,
            contentWorld: .defaultClient
        )
        let iframeResult = await CleanroomWebKitSession.probeAudibleMediaPlayback(in: wv)
        XCTAssertTrue(iframeResult, "Cross-origin iframe alongside muted video must conservatively stay audible")

        // 4. No <video>/<audio> elements (e.g. Web Audio API AudioContext) -> conservatively true.
        try await navDelegate.loadHTML("<!doctype html><html><body><p>Synth</p></body></html>", in: wv)
        let webAudioResult = await CleanroomWebKitSession.probeAudibleMediaPlayback(in: wv)
        XCTAssertTrue(webAudioResult, "Pure Web Audio pages with zero media tags must stay audible")
    }

    @MainActor
    func testHistoryClearScrubsLiveAndPersistedInteractionStateEvenWithPendingDebounce() async throws {
        let dir = try makeTempDir("privacy-scrub")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        let pid = store.activeProfileID

        let tab1 = store.activeSession
        tab1.load(urlString: "https://example.com/secret-1")
        let tab2 = store.openNewTab(urlString: "https://example.com/secret-2", activate: true)
        await store.flushPendingOpenTabsWrites()

        // Seed persisted interactionState blobs for both tabs on disk.
        let blob1 = Data([0xAA, 0xBB, 0xCC])
        let blob2 = Data([0x11, 0x22, 0x33])
        store.sqliteStore.saveOpenTabs([
            PersistedOpenTab(id: tab1.id, profileID: pid, urlString: "https://example.com/secret-1", title: "S1", sortOrder: 100, isActive: false, isPinned: false, interactionStateData: blob1),
            PersistedOpenTab(id: tab2.id, profileID: pid, urlString: "https://example.com/secret-2", title: "S2", sortOrder: 200, isActive: true, isPinned: false, interactionStateData: blob2)
        ], forProfileID: pid)

        // Verify routine foreground metadata save preserves existing blobs (`preserveExistingInteractionState == true`).
        store.setTabPinned(id: tab1.id, pinned: true)
        await store.flushPendingOpenTabsWrites()
        let beforeClear = store.sqliteStore.loadOpenTabs(profileID: pid)
        XCTAssertEqual(beforeClear.first(where: { $0.id == tab1.id })?.interactionStateData, blob1)

        // Schedule a debounced save AND immediately run clearHistory -> pending save must be cancelled,
        // inactive live WebView detached to clean deferred reload, and disk blobs scrubbed to nil.
        store.setTabPinned(id: tab1.id, pinned: false)
        store.clearHistory(profileID: pid)
        try? await Task.sleep(for: .milliseconds(200))
        await store.flushPendingOpenTabsWrites()

        XCTAssertFalse(tab1.hasLiveWebView, "Cleared inactive live tab must tear down its WKBackForwardList")
        XCTAssertEqual(tab1.lifecycleState, .deferred)
        XCTAssertNil(tab1.persistedInteractionStateData(maxBytes: 512 * 1024, captureLive: false))
        let afterClear = store.sqliteStore.loadOpenTabs(profileID: pid)
        for rec in afterClear {
            XCTAssertNil(rec.interactionStateData, "Cleared profile must retain zero persisted interaction_state blobs")
        }
    }

    @MainActor
    func testCrossProfileWakeUsesOwningProfileUAAndCloseOtherTabsUpdatesRememberedActive() async throws {
        let dir = try makeTempDir("cross-profile")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CleanroomBrowserStore(customStateDirectory: dir)
        await store.waitForInitialHydration()
        store.tabBudgetOverride = TabCachingBudget(
            maxLiveWebViews: 10,
            maxInactiveProfileLiveWebViews: 4,
            aggressiveMemoryWarningCap: 2,
            idleHibernationInterval: 1800,
            preloadBackgroundTabs: false
        )

        let personalID = store.activeProfileID
        store.userAgentProfile = .iosSafari
        let workProfile = try XCTUnwrap(
            store.createProfile(name: "Work", userAgentProfile: .macosSafari, activate: true)
        )
        let workTab1 = store.activeSession
        workTab1.load(urlString: "https://example.com/work-1")
        let workTab2 = store.openNewTab(urlString: "https://example.com/work-2", activate: true)
        XCTAssertEqual(store.activeTabID, workTab2.id)

        // Switch back to Personal (active profile uses .iosSafari).
        store.switchToProfile(id: personalID, activateTab: true)
        XCTAssertEqual(store.activeProfileID, personalID)

        // Sleep workTab1 and wake it in background while Personal is active: must keep Work's .macosSafari UA!
        XCTAssertTrue(store.hibernateTab(id: workTab1.id))
        workTab1.markNeedsSettingsSyncOnActivate()
        XCTAssertTrue(store.wakeTab(id: workTab1.id, activate: false))
        XCTAssertEqual(workTab1.webView.configuration.defaultWebpagePreferences.preferredContentMode, .desktop)

        // Close Other Tabs on inactive Work profile keeping workTab1 (while workTab2 was last remembered active).
        store.closeOtherTabs(keeping: workTab1.id)
        await store.flushPendingOpenTabsWrites()
        let persistedWork = store.sqliteStore.loadOpenTabs(profileID: workProfile.id)
        XCTAssertEqual(persistedWork.count, 1)
        XCTAssertTrue(persistedWork[0].isActive, "Remaining keeper tab must become the remembered active tab for its profile")
    }

    func testSQLiteV4ToV5MigrationPinAndInteractionStateScrubbing() throws {
        let dir = try makeTempDir("sqlite-v5")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("browser.sqlite3").path
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &rawDB), SQLITE_OK)
        let db = try XCTUnwrap(rawDB)
        let defaultID = BrowserProfile.defaultID
        let legacyTabID = UUID()
        let v4SQL = """
            PRAGMA foreign_keys = ON;
            CREATE TABLE profiles (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                symbol_name TEXT NOT NULL DEFAULT 'person.crop.circle',
                palette_preset TEXT NOT NULL DEFAULT 'cerulean',
                is_default INTEGER NOT NULL DEFAULT 0,
                webkit_store_id TEXT,
                fingerprint_seed TEXT NOT NULL,
                ua_profile TEXT NOT NULL DEFAULT 'iosSafari',
                search_engine TEXT NOT NULL DEFAULT 'duckDuckGo',
                custom_search_template TEXT NOT NULL DEFAULT '',
                sort_order REAL NOT NULL DEFAULT 100.0,
                created_at_ms INTEGER NOT NULL
            );
            INSERT INTO profiles (id, name, is_default, fingerprint_seed, created_at_ms)
            VALUES ('\(defaultID)', 'Personal', 1, 'seed-v4', 1);
            CREATE TABLE places (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                profile_id TEXT NOT NULL DEFAULT '\(defaultID)',
                url_key TEXT NOT NULL,
                url TEXT NOT NULL,
                host TEXT NOT NULL,
                title TEXT NOT NULL,
                visit_count INTEGER NOT NULL DEFAULT 1,
                last_visited_at_ms INTEGER NOT NULL,
                UNIQUE(profile_id, url_key)
            );
            CREATE VIRTUAL TABLE places_fts USING fts5(
                title, url, host,
                content='places', content_rowid='id',
                tokenize='trigram case_sensitive 0'
            );
            CREATE TABLE history_visits (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                profile_id TEXT NOT NULL DEFAULT '\(defaultID)',
                place_id INTEGER NOT NULL,
                visited_at_ms INTEGER NOT NULL,
                day_ymd INTEGER NOT NULL
            );
            CREATE TABLE favorite_folders (
                id TEXT PRIMARY KEY NOT NULL,
                profile_id TEXT NOT NULL DEFAULT '\(defaultID)',
                parent_id TEXT,
                title TEXT NOT NULL,
                sort_order REAL NOT NULL,
                created_at_ms INTEGER NOT NULL
            );
            CREATE TABLE favorites (
                id TEXT PRIMARY KEY NOT NULL,
                profile_id TEXT NOT NULL DEFAULT '\(defaultID)',
                folder_id TEXT,
                url_key TEXT NOT NULL,
                url TEXT NOT NULL,
                title TEXT NOT NULL,
                symbol_name TEXT NOT NULL DEFAULT 'globe',
                sort_order REAL NOT NULL,
                created_at_ms INTEGER NOT NULL,
                UNIQUE(profile_id, url_key)
            );
            CREATE TABLE open_tabs (
                id TEXT PRIMARY KEY NOT NULL,
                profile_id TEXT NOT NULL DEFAULT '\(defaultID)',
                url TEXT NOT NULL,
                title TEXT NOT NULL,
                sort_order REAL NOT NULL,
                is_active INTEGER NOT NULL DEFAULT 0
            );
            INSERT INTO open_tabs (id, profile_id, url, title, sort_order, is_active)
            VALUES ('\(legacyTabID.uuidString)', '\(defaultID)', 'https://example.com/legacy', 'Legacy', 100.0, 1);
            CREATE TABLE site_rules (
                profile_id TEXT NOT NULL DEFAULT '\(defaultID)',
                host TEXT NOT NULL,
                shield_mode INTEGER NOT NULL DEFAULT 0,
                dark_mode INTEGER NOT NULL DEFAULT 0,
                ua_mode INTEGER NOT NULL DEFAULT 0,
                page_zoom REAL,
                updated_at_ms INTEGER NOT NULL,
                PRIMARY KEY (profile_id, host)
            );
            PRAGMA user_version = 4;
            """
        XCTAssertEqual(sqlite3_exec(db, v4SQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let store = BrowserSQLiteStore(stateDirectory: dir, deferOpen: false)
        XCTAssertEqual(store.schemaVersion, 5)
        let migrated = store.loadOpenTabs(profileID: defaultID)
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated[0].id, legacyTabID)
        XCTAssertFalse(migrated[0].isPinned)
        XCTAssertNil(migrated[0].interactionStateData)

        let blob = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x42])
        let updated = PersistedOpenTab(
            id: legacyTabID,
            profileID: defaultID,
            urlString: "https://example.com/pinned",
            title: "Pinned",
            sortOrder: 100,
            isActive: true,
            isPinned: true,
            interactionStateData: blob
        )
        store.saveOpenTabs([updated], forProfileID: defaultID)
        let reloaded = store.loadOpenTabs(profileID: defaultID)
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertTrue(reloaded[0].isPinned)
        XCTAssertEqual(reloaded[0].interactionStateData, blob)

        store.clearOpenTabInteractionStates(profileID: defaultID)
        let scrubbed = store.loadOpenTabs(profileID: defaultID)
        XCTAssertEqual(scrubbed.count, 1)
        XCTAssertTrue(scrubbed[0].isPinned)
        XCTAssertNil(scrubbed[0].interactionStateData)
    }

    @MainActor
    func testWebContentProcessTerminationRecoversInactiveAndGuardsActiveCrashLoop() {
        let inactive = CleanroomWebKitSession(id: UUID(), isPrivate: false)
        inactive.load(urlString: "https://example.com/bg")
        inactive.onWebContentProcessTerminated = { false }
        let bgWV = inactive.webView
        XCTAssertTrue(inactive.hasLiveWebView)

        inactive.webViewWebContentProcessDidTerminate(bgWV)
        XCTAssertFalse(inactive.hasLiveWebView)
        XCTAssertTrue(inactive.isHibernated)
        XCTAssertEqual(inactive.lifecycleState, .hibernated)

        let active = CleanroomWebKitSession(id: UUID(), isPrivate: false)
        active.load(urlString: "https://example.com/fg")
        active.onWebContentProcessTerminated = { true }
        let fgWV = active.webView

        // First termination triggers single clean auto-recovery.
        active.webViewWebContentProcessDidTerminate(fgWV)
        XCTAssertTrue(active.hasLiveWebView)
        XCTAssertNil(active.lastLoadError)

        // Immediate second termination within cooldown stops crash loop and surfaces a recoverable error.
        active.webViewWebContentProcessDidTerminate(fgWV)
        XCTAssertNotNil(active.lastLoadError)
        XCTAssertEqual(active.lastLoadError?.code, WKError.webContentProcessTerminated.rawValue)
    }
}

@MainActor
private final class TestNavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func loadHTML(_ html: String, in webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            webView.loadHTMLString(html, baseURL: URL(string: "https://example.com"))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
