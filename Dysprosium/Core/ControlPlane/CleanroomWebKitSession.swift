import CryptoKit
import Foundation
import Network
import Observation
import OSLog
import PDFKit
import Security
import UIKit
import WebKit

@MainActor
private enum SystemProxyWebKitRegistry {
    final class TrackedDataStore {
        weak var store: WKWebsiteDataStore?
        var applied: SystemProxyBridge.ProxyDescriptor?

        init(store: WKWebsiteDataStore, applied: SystemProxyBridge.ProxyDescriptor?) {
            self.store = store
            self.applied = applied
        }
    }

    static var trackedDataStores: [ObjectIdentifier: TrackedDataStore] = [:]
    static var pathMonitor: NWPathMonitor?
}

/// WebKit `WKWebsiteDataStore` synchronization adapter for `SystemProxyBridge` (core lives in `Core/Transport/SystemProxyBridge.swift`).
public extension SystemProxyBridge {
    @MainActor
    private static func ensurePathMonitorStarted() {
        guard SystemProxyWebKitRegistry.pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { _ in
            let current = Self.currentDescriptor()
            Task { @MainActor in
                Self.applyToAllTrackedDataStores(descriptor: current)
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.dysprosium.system-proxy-monitor", qos: .utility))
        SystemProxyWebKitRegistry.pathMonitor = monitor
    }

    /// Re-evaluates all live `WKWebsiteDataStore` instances off `@MainActor` (avoiding main-thread
    /// socket probes on Mac Catalyst) and applies any updated proxy configuration on `@MainActor`.
    static func syncAllTrackedDataStoresAsync() {
        Task.detached(priority: .utility) {
            let current = Self.currentDescriptor()
            await MainActor.run {
                Self.applyToAllTrackedDataStores(descriptor: current)
            }
        }
    }

    /// Re-evaluates all live `WKWebsiteDataStore` instances whenever network interfaces, VPN/TUN
    /// state, or Wi-Fi proxy settings change in foreground (e.g., Wi-Fi -> 5G handoff or Control Center VPN toggle).
    @MainActor
    static func syncAllTrackedDataStores() {
        applyToAllTrackedDataStores(descriptor: currentDescriptor())
    }

    @MainActor
    private static func applyToAllTrackedDataStores(descriptor current: ProxyDescriptor?) {
        var staleKeys: [ObjectIdentifier] = []
        for (key, tracked) in SystemProxyWebKitRegistry.trackedDataStores {
            guard let store = tracked.store else {
                staleKeys.append(key)
                continue
            }
            apply(descriptor: current, to: store, tracked: tracked)
        }
        for key in staleKeys {
            SystemProxyWebKitRegistry.trackedDataStores.removeValue(forKey: key)
        }
    }

    @MainActor
    private static func apply(
        descriptor current: ProxyDescriptor?,
        to dataStore: WKWebsiteDataStore,
        tracked: SystemProxyWebKitRegistry.TrackedDataStore
    ) {
        guard tracked.applied != current else { return }
        if let current {
            dataStore.proxyConfigurations = makeProxyConfigurations(for: current)
            logger.notice("Synced WKWebsiteDataStore proxy=\(current.kind.rawValue, privacy: .public) \(current.host, privacy: .public):\(current.port) (allowFailover=false, excluded=\(current.excludedDomains.count))")
        } else {
            dataStore.proxyConfigurations = []
            logger.notice("Cleared WKWebsiteDataStore explicit proxy (no active manual OS proxy)")
        }
        tracked.applied = current
    }

    /// Idempotently synchronizes `WKWebsiteDataStore.proxyConfigurations` with the OS manual proxy
    /// and registers the data store for live `NWPathMonitor` updates.
    /// Uses the cached descriptor so WebView creation never blocks `@MainActor` on a loopback probe; a stale
    /// cache refreshes off-main and re-applies to every tracked store via `syncAllTrackedDataStoresAsync()`.
    @MainActor
    static func sync(dataStore: WKWebsiteDataStore) {
        ensurePathMonitorStarted()
        let current = currentDescriptorNonBlocking()
        let key = ObjectIdentifier(dataStore)
        if let existing = SystemProxyWebKitRegistry.trackedDataStores[key], existing.store != nil {
            apply(descriptor: current, to: dataStore, tracked: existing)
            return
        }
        let tracked = SystemProxyWebKitRegistry.TrackedDataStore(store: dataStore, applied: nil)
        SystemProxyWebKitRegistry.trackedDataStores[key] = tracked
        apply(descriptor: current, to: dataStore, tracked: tracked)
    }
}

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

@MainActor
private final class JSDialogCompletionBox {
    enum Handler {
        case alert(@MainActor () -> Void)
        case confirm(@MainActor (Bool) -> Void)
        case prompt(@MainActor (String?) -> Void)
    }

    private var handler: Handler?
    private var onResolved: (@MainActor () -> Void)?

    init(handler: Handler, onResolved: (@MainActor () -> Void)? = nil) {
        self.handler = handler
        self.onResolved = onResolved
    }

    func resolveAlert() {
        guard let current = takeHandler() else { return }
        switch current {
        case .alert(let fn): fn()
        case .confirm(let fn): fn(false)
        case .prompt(let fn): fn(nil)
        }
    }

    func resolveConfirm(_ accepted: Bool) {
        guard let current = takeHandler() else { return }
        switch current {
        case .alert(let fn): fn()
        case .confirm(let fn): fn(accepted)
        case .prompt(let fn): fn(nil)
        }
    }

    func resolvePrompt(_ text: String?) {
        guard let current = takeHandler() else { return }
        switch current {
        case .alert(let fn): fn()
        case .confirm(let fn): fn(text != nil)
        case .prompt(let fn): fn(text)
        }
    }

    func cancel() {
        guard let current = takeHandler() else { return }
        switch current {
        case .alert(let fn): fn()
        case .confirm(let fn): fn(false)
        case .prompt(let fn): fn(nil)
        }
    }

    private func takeHandler() -> Handler? {
        guard let current = handler else { return nil }
        handler = nil
        let cleanup = onResolved
        onResolved = nil
        // Clear session state BEFORE invoking WebKit's completion handler so consecutive
        // synchronous JS dialogs (`alert('1'); alert('2');`) never get clobbered.
        cleanup?()
        return current
    }

    isolated deinit {
        guard let current = handler else { return }
        handler = nil
        onResolved = nil
        switch current {
        case .alert(let fn): fn()
        case .confirm(let fn): fn(false)
        case .prompt(let fn): fn(nil)
        }
    }
}

/// One-shot JavaScript dialog bridge (`alert`, `confirm`, `prompt`) guaranteeing WebKit's
/// completion handler is invoked at most once and always resolved on cancel/deinit/tab close.
public struct WebJSDialogRequest: Identifiable {
    public enum Kind: Equatable, Sendable {
        case alert
        case confirm
        case prompt(defaultText: String?)
    }

    public let id: UUID
    public let kind: Kind
    public let message: String
    private let box: JSDialogCompletionBox

    @MainActor
    fileprivate init(
        id: UUID = UUID(),
        kind: Kind,
        message: String,
        handler: JSDialogCompletionBox.Handler,
        onResolved: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.kind = kind
        self.message = message
        self.box = JSDialogCompletionBox(handler: handler, onResolved: onResolved)
    }

    @MainActor
    public func resolveAlert() {
        box.resolveAlert()
    }

    @MainActor
    public func resolveConfirm(_ accepted: Bool) {
        box.resolveConfirm(accepted)
    }

    @MainActor
    public func resolvePrompt(_ text: String?) {
        box.resolvePrompt(text)
    }

    @MainActor
    public func cancel() {
        box.cancel()
    }
}

@MainActor
private final class AuthChallengeCompletionBox {
    enum Handler {
        case httpCredentials(@MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void)
        case lanSelfSignedTrust(
            trust: SecTrust,
            onTrustApproved: (@MainActor () -> Void)?,
            completion: @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        )
    }

    private var handler: Handler?
    private var onResolved: (@MainActor () -> Void)?

    init(handler: Handler, onResolved: (@MainActor () -> Void)? = nil) {
        self.handler = handler
        self.onResolved = onResolved
    }

    func resolveCredentials(username: String, password: String) {
        guard let current = takeHandler() else { return }
        switch current {
        case .httpCredentials(let fn):
            let credential = URLCredential(user: username, password: password, persistence: .forSession)
            fn(.useCredential, credential)
        case .lanSelfSignedTrust(_, _, let fn):
            fn(.cancelAuthenticationChallenge, nil)
        }
    }

    func resolveTrust(proceed: Bool) {
        guard let current = takeHandler() else { return }
        switch current {
        case .httpCredentials(let fn):
            fn(.cancelAuthenticationChallenge, nil)
        case .lanSelfSignedTrust(let trust, let onTrustApproved, let fn):
            if proceed {
                onTrustApproved?()
                fn(.useCredential, URLCredential(trust: trust))
            } else {
                fn(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    func cancel() {
        guard let current = takeHandler() else { return }
        switch current {
        case .httpCredentials(let fn):
            fn(.cancelAuthenticationChallenge, nil)
        case .lanSelfSignedTrust(_, _, let fn):
            fn(.cancelAuthenticationChallenge, nil)
        }
    }

    private func takeHandler() -> Handler? {
        guard let current = handler else { return nil }
        handler = nil
        let cleanup = onResolved
        onResolved = nil
        cleanup?()
        return current
    }

    isolated deinit {
        guard let current = handler else { return }
        handler = nil
        onResolved = nil
        switch current {
        case .httpCredentials(let fn):
            fn(.cancelAuthenticationChallenge, nil)
        case .lanSelfSignedTrust(_, _, let fn):
            fn(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// One-shot authentication / LAN self-signed TLS challenge bridge guaranteeing WebKit's
/// challenge completion handler is invoked once and always cancelled on dismiss/deinit/tab close.
public struct WebAuthChallengeRequest: Identifiable {
    public enum Kind: Equatable, Sendable {
        case httpCredentials(realm: String?)
        case lanSelfSignedTrust(reason: String)
    }

    public let id: UUID
    public let host: String
    public let kind: Kind
    private let box: AuthChallengeCompletionBox

    @MainActor
    fileprivate init(
        id: UUID = UUID(),
        host: String,
        kind: Kind,
        handler: AuthChallengeCompletionBox.Handler,
        onResolved: (@MainActor () -> Void)? = nil
    ) {
        self.id = id
        self.host = host
        self.kind = kind
        self.box = AuthChallengeCompletionBox(handler: handler, onResolved: onResolved)
    }

    @MainActor
    public func resolveCredentials(username: String, password: String) {
        box.resolveCredentials(username: username, password: password)
    }

    @MainActor
    public func resolveTrust(proceed: Bool) {
        box.resolveTrust(proceed: proceed)
    }

    @MainActor
    public func cancel() {
        box.cancel()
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

/// Per-tab Cleanroom WebKit session managing `WKWebView` lifecycle, navigation/UI delegates,
/// per-host Content Shield bypass & subframe scriptlet wiring, and delegating all media discovery,
/// probing, and manifest capture to `MediaCaptureCoordinator`.
@Observable
@MainActor
public final class CleanroomWebKitSession: NSObject, Identifiable {
    public let id: UUID
    public let isPrivate: Bool
    /// Owning persistent profile identifier (`nil` iff `isPrivate == true`).
    public let profileID: String?
    public let mediaCapture: MediaCaptureCoordinator

    public private(set) var currentURLString: String = ""
    public private(set) var pageTitle: String = ""
    public private(set) var isLoading: Bool = false
    public private(set) var estimatedProgress: Double = 0
    public private(set) var canGoBack: Bool = false
    public private(set) var canGoForward: Bool = false
    public private(set) var blockedPopupCount: Int = 0
    public private(set) var pageShieldStats: PageShieldStats = PageShieldStats()
    public private(set) var activeElementPickerMode: ElementPickerMode? = nil
    public private(set) var elementPickerState: ElementPickerState? = nil
    public private(set) var isShieldEnabled: Bool = true
    public private(set) var previewSnapshot: UIImage?
    /// Active native `PDFKit` document hosted directly inside this tab (zero forced download).
    public private(set) var activePDF: PDFTabDocument?
    /// True while a main-frame inline `application/pdf` response is streaming via `WKDownload` into temporary preview storage.
    public private(set) var isLoadingInlinePDF: Bool = false

    public var isViewingPDF: Bool {
        activePDF != nil
    }

    // MARK: - Media Capture Forwarding (100% Reactive via `@Observable` `MediaCaptureCoordinator`)

    public var capturePhase: MediaCapturePhase {
        mediaCapture.capturePhase
    }

    public var isProbingMedia: Bool {
        mediaCapture.isProbing
    }

    public var activeProbeCount: Int {
        mediaCapture.activeProbeCount
    }

    public var candidates: [SniffedStreamCandidate] {
        mediaCapture.candidates
    }

    public var sniffedMedia: [SniffedStreamCandidate] {
        mediaCapture.candidates
    }

    public var mediaGroups: [DiscoveredMediaGroup] {
        mediaCapture.mediaGroups
    }

    public var discoveredMediaGroups: [DiscoveredMediaGroup] {
        mediaCapture.mediaGroups
    }

    public var pendingCandidateCount: Int {
        mediaCapture.pendingCandidateCount
    }

    public var discoveredMediaBadgeCount: Int {
        mediaCapture.discoveredMediaBadgeCount
    }

    public var selectedGroupsForDownload: [DiscoveredMediaGroup] {
        mediaCapture.selectedGroupsForDownload
    }

    // MARK: - Per-Host Content Shield Bypass

    public var currentURL: URL? {
        if !currentURLString.isEmpty, let parsed = URL(string: currentURLString) {
            return parsed
        }
        return backingWebView?.url
    }

    /// Normalized lowercase host (leading `www.` stripped) of the current HTTP(S) page,
    /// or `nil` on the Start Page, `about:` documents, or non-web schemes.
    public var currentBypassableHost: String? {
        let candidateURL = currentURLString.isEmpty
            ? backingWebView?.url
            : (URL(string: currentURLString) ?? backingWebView?.url)
        guard let candidateURL,
              let scheme = candidateURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return contentBlocker.normalizeSiteRuleHost(candidateURL.host())
    }

    public var isShieldBypassedForCurrentHost: Bool {
        guard let host = currentBypassableHost else { return false }
        if let rule = siteRuleProvider?(host) {
            if rule.shieldMode == -1 { return true }
            if rule.shieldMode >= 1 { return false }
        }
        if profileID == nil || profileID == BrowserProfile.defaultID {
            return contentBlocker.isHostBypassed(host)
        }
        return false
    }

    public var isEffectiveShieldEnabled: Bool {
        resolvedEffectiveShield(forHost: currentBypassableHost, globalEnabled: isShieldEnabled)
    }

    public func toggleShieldBypassForCurrentHost() {
        setShieldBypassedForCurrentHost(!isShieldBypassedForCurrentHost)
    }

    public var isAutoDarkBypassedForCurrentHost: Bool {
        guard let host = currentBypassableHost else { return false }
        if let rule = siteRuleProvider?(host) {
            if rule.darkMode == -1 { return true }
            if rule.darkMode == 1 { return false }
        }
        if profileID == nil || profileID == BrowserProfile.defaultID {
            return DarkReaderEngine.shared.isHostBypassed(host)
        }
        return false
    }

    /// Toggles per-site Auto Dark Mode pause for the current website and updates live immediately.
    public func toggleAutoDarkBypassForCurrentHost() {
        guard let host = currentBypassableHost else { return }
        let nextBypassed = !isAutoDarkBypassedForCurrentHost
        if let onUpdateSiteRule {
            onUpdateSiteRule(host, nil, nextBypassed ? -1 : 0)
        } else {
            DarkReaderEngine.shared.setHostBypassed(nextBypassed, for: host)
        }

        guard let wv = backingWebView else { return }
        let controller = wv.configuration.userContentController
        let ruleHost = activeRuleMatchHost ?? host
        let effectiveShield = resolvedEffectiveShield(forHost: host, globalEnabled: isShieldEnabled)
        Task { @MainActor [weak self] in
            guard let self, let liveWV = self.backingWebView else { return }
            await self.contentBlocker.apply(
                enabled: effectiveShield,
                to: controller,
                forHost: ruleHost,
                autoWebPageDarkModeOverride: !nextBypassed && CleanroomBrowserStore.persistedAutoWebPageDarkMode
            )
            self.recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: self.isShieldEnabled)
            let enableJS = nextBypassed ? "false" : "true"
            let script = "if (typeof window.__dysprosiumSetAutoDark === 'function') { window.__dysprosiumSetAutoDark(\(enableJS)); }"
            _ = try? await liveWV.evaluateJavaScript(script)
            if nextBypassed {
                self.isSyntheticDarkActive = false
                liveWV.underPageBackgroundColor = nil
                liveWV.scrollView.backgroundColor = .systemBackground
                self.syncPageCanvasColor(from: liveWV)
            } else if !self.currentURLString.isEmpty, self.deferredRestoreURLString == nil {
                liveWV.reload()
            }
        }
    }

    /// Rotates the active 256-bit anti-fingerprinting seed without restarting the app,
    /// purges tracking cookies/storage/IndexedDB/HTTP caches for the active site (or entire
    /// ephemeral store in Private mode), re-installs 0-frame scripts, and reloads ignoring ETag cache.
    public func rotateFingerprintAndReload() {
        let wv = ensureWebView()
        let activeProfile = resolvedUserAgentProfile(global: effectiveProfileUserAgent)
        let newSeed: String
        if isPrivate {
            newSeed = FingerprintShieldEngine.generateDistinctCryptographicSeed(
                avoiding: privateFingerprintSeed,
                profile: activeProfile
            )
            privateFingerprintSeed = newSeed
        } else {
            if !FingerprintShieldEngine.shared.isEnabled {
                FingerprintShieldEngine.shared.isEnabled = true
            }
            if let onRotateProfileFingerprintSeed {
                newSeed = onRotateProfileFingerprintSeed()
            } else {
                FingerprintShieldEngine.shared.rotateStandardSeed()
                newSeed = FingerprintShieldEngine.shared.standardSeed
            }
        }

        let controller = wv.configuration.userContentController
        let dataStore = wv.configuration.websiteDataStore
        let host = activeNavigationHost
        let ruleHost = activeRuleMatchHost ?? host
        let effectiveShield = resolvedEffectiveShield(forHost: host, globalEnabled: isShieldEnabled)
        let targetURL = wv.url ?? URL(string: currentURLString)
        let isPrivateTab = isPrivate

        Task { @MainActor [weak self] in
            // 1. Clear in-page sessionStorage / localStorage immediately before wiping WKWebsiteDataStore.
            if let self, let liveWV = self.backingWebView {
                _ = try? await liveWV.evaluateJavaScript(
                    "try { sessionStorage.clear(); localStorage.clear(); } catch (_) {}"
                )
            }

            // 2. Purge persistent/ephemeral cookies, IndexedDB, CacheStorage, ServiceWorkers, and HTTP caches.
            let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
            if isPrivateTab {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    dataStore.removeData(ofTypes: allTypes, modifiedSince: .distantPast) {
                        cont.resume()
                    }
                }
            } else {
                let targetDomains = Self.siteAndTrackerPurgeDomains(forHost: host)
                let records = await withCheckedContinuation { (cont: CheckedContinuation<[WKWebsiteDataRecord], Never>) in
                    dataStore.fetchDataRecords(ofTypes: allTypes) { fetched in
                        cont.resume(returning: fetched)
                    }
                }
                let matching = records.filter { rec in
                    let name = rec.displayName.lowercased()
                    return targetDomains.contains { domain in
                        name == domain || name.hasSuffix(".\(domain)") || domain.hasSuffix(".\(name)")
                    }
                }
                if !matching.isEmpty {
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        dataStore.removeData(ofTypes: allTypes, for: matching) {
                            cont.resume()
                        }
                    }
                }
                // Also explicitly purge live HttpOnly identification cookies (such as Fingerprint Pro's
                // `_iidt` / `_vid_t` tokens) regardless of first-party proxy subdomain naming.
                let liveCookies = await withCheckedContinuation { (cont: CheckedContinuation<[HTTPCookie], Never>) in
                    dataStore.httpCookieStore.getAllCookies { cookies in
                        cont.resume(returning: cookies)
                    }
                }
                for cookie in liveCookies {
                    let dom = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    let cname = cookie.name.lowercased()
                    let isTrackerToken = cname == "_iidt" || cname == "_vid_t" || cname.hasPrefix("_fpjs")
                    let matchesDomain = targetDomains.contains { d in
                        dom == d || dom.hasSuffix(".\(d)") || d.hasSuffix(".\(dom)")
                    }
                    if isTrackerToken || matchesDomain {
                        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                            dataStore.httpCookieStore.delete(cookie) {
                                cont.resume()
                            }
                        }
                    }
                }
            }

            // 3. Apply the brand-new OS-coherent Apple persona UA (HTTP + Main + Iframe + Worker parity),
            // re-install 0-frame scripts with the fresh 256-bit seed, and reload ignoring HTTP ETag cache.
            guard let self, let liveWV = self.backingWebView else { return }
            let profile = self.resolvedUserAgentProfile(global: self.effectiveProfileUserAgent)
            liveWV.customUserAgent = FingerprintShieldEngine.persona(forSeed: newSeed, profile: profile).userAgent
            self.lastAppliedUserAgentProfile = profile
            await self.contentBlocker.apply(
                enabled: effectiveShield,
                to: controller,
                forHost: ruleHost,
                includeFingerprintShield: true,
                fingerprintSeedOverride: newSeed,
                userAgentProfileOverride: profile
            )
            self.recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: self.isShieldEnabled)
            if let targetURL, self.deferredRestoreURLString == nil {
                var req = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
                req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                req.setValue("no-cache", forHTTPHeaderField: "Pragma")
                liveWV.load(req)
            } else if !self.currentURLString.isEmpty, self.deferredRestoreURLString == nil {
                liveWV.reloadFromOrigin()
            }
        }
    }

    private static func siteAndTrackerPurgeDomains(forHost rawHost: String?) -> Set<String> {
        var domains: Set<String> = [
            "fpjs.io",
            "fpcdn.io",
            "openfpcdn.io",
            "fpnpmcdn.net",
            "fingerprint.com",
            "fingerprintjs.com"
        ]
        if let rawHost = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawHost.isEmpty {
            let clean = LiveContainerEnvironment.HostNormalizer.normalize(rawHost)
            if !clean.isEmpty {
                domains.insert(clean)
                let parts = clean.split(separator: ".")
                if parts.count >= 2 {
                    domains.insert(parts.suffix(2).joined(separator: "."))
                }
            }
        }
        return domains
    }

    public func setShieldBypassedForCurrentHost(_ bypassed: Bool) {
        guard let host = currentBypassableHost else { return }
        let ruleHost = activeRuleMatchHost ?? host
        mediaCapture.clear()
        if let onUpdateSiteRule {
            onUpdateSiteRule(host, bypassed ? -1 : 1, nil)
            guard let liveWV = backingWebView else { return }
            let controller = liveWV.configuration.userContentController
            let effectiveShield = resolvedEffectiveShield(forHost: host, globalEnabled: isShieldEnabled)
            shieldApplyToken &+= 1
            let token = shieldApplyToken
            Task { @MainActor [weak self] in
                guard let self,
                      self.shieldApplyToken == token,
                      let currentWV = self.backingWebView,
                      currentWV === liveWV else { return }
                await self.contentBlocker.apply(enabled: effectiveShield, to: controller, forHost: ruleHost)
                guard self.shieldApplyToken == token, self.backingWebView === liveWV else {
                    if self.backingWebView === liveWV {
                        self.lastAppliedEffectiveShield = nil
                        self.lastInstalledScriptSignature = nil
                        self.syncContentBlockerForHostNavigation(self.activeRuleMatchHost)
                    }
                    return
                }
                self.recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: self.isShieldEnabled)
                if !self.currentURLString.isEmpty, self.deferredRestoreURLString == nil {
                    liveWV.reload()
                }
            }
            return
        }
        let enabled = isShieldEnabled
        shieldApplyToken &+= 1
        let token = shieldApplyToken
        Task { @MainActor [weak self] in
            guard let self, self.shieldApplyToken == token else { return }
            await self.contentBlocker.setHostBypassed(bypassed, for: host)
            guard self.shieldApplyToken == token, let liveWV = self.backingWebView else { return }
            let controller = liveWV.configuration.userContentController
            await self.contentBlocker.apply(enabled: enabled, to: controller, forHost: ruleHost)
            guard self.shieldApplyToken == token, self.backingWebView === liveWV else {
                if self.backingWebView === liveWV {
                    self.lastAppliedEffectiveShield = nil
                    self.lastInstalledScriptSignature = nil
                    self.syncContentBlockerForHostNavigation(self.activeRuleMatchHost)
                }
                return
            }
            self.recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: self.isShieldEnabled)
            if !self.currentURLString.isEmpty, self.deferredRestoreURLString == nil {
                liveWV.reload()
            }
        }
    }

    public var onOpenLinkInTab: (@MainActor (URL, _ isPrivate: Bool, _ activate: Bool) -> Void)?
    public var onNavigationCommitted: (@MainActor (URL, String) -> Void)?
    public var onEnqueueBrowserDownload: (@MainActor (BrowserDownloadRequest) -> Void)?
    public var onWKDownloadFinished: (@MainActor (URL) -> Void)?
    public var onWKDownloadFailed: (@MainActor (String) -> Void)?
    public var onPDFSavedToVault: (@MainActor (URL) -> Void)?
    public var onShareURL: (@MainActor (URL) -> Void)?
    public var onCreateChildWebViewTab: (@MainActor (WKWebViewConfiguration, URL?) -> WKWebView?)?
    public var onRequestCloseSelf: (@MainActor () -> Void)?
    /// Invoked when WebKit terminates the backing `WebContent` process (crash or Jetsam).
    /// Returns `true` when this tab is currently active/visible so it can auto-recover once,
    /// or `false` when inactive so it cleanly transitions to hibernated without leaving a dead WebView.
    public var onWebContentProcessTerminated: (@MainActor () -> Bool)?

    public var isSecureConnection: Bool = false
    public var lastLoadError: WebLoadError?
    public var pendingPasswordSaveOffer: PendingPasswordSaveOffer?
    public var matchingSavedPasswords: [SavedPasswordEntry] = []
    public var isPasswordFieldFocused: Bool = false
    public var passwordVaultProfileID: String {
        profileID ?? BrowserProfile.defaultID
    }
    public var activeJSDialog: WebJSDialogRequest? {
        didSet {
            if let old = oldValue, old.id != activeJSDialog?.id {
                old.cancel()
            }
        }
    }
    public var activeAuthChallenge: WebAuthChallengeRequest? {
        didSet {
            if let old = oldValue, old.id != activeAuthChallenge?.id {
                old.cancel()
            }
        }
    }
    public var lastBlockedPopupURL: URL?
    public var hasActiveWKDownload: Bool = false

    public var activeShieldRuleCount: Int {
        contentBlocker.activeRuleCount
    }

    public var displayTabTitle: String {
        if let pdf = activePDF { return pdf.displayTitle }
        if !pageTitle.isEmpty { return pageTitle }
        if let host = URL(string: currentURLString)?.host() { return host }
        return isPrivate ? L("Private Tab") : L("New Tab")
    }

    /// Clean text displayed in the Omnibox when not editing: shows the document title for local `file://` PDFs
    /// instead of raw sandbox container paths, while keeping full `https://` URLs for remote pages and PDFs.
    public var omniboxDisplayText: String {
        if let pdf = activePDF, pdf.isLocalFileSource {
            return pdf.displayTitle
        }
        if currentURLString.lowercased().hasPrefix("file://"),
           let parsed = URL(string: currentURLString), parsed.isFileURL {
            let stem = (parsed.lastPathComponent as NSString).deletingPathExtension
            return stem.isEmpty ? parsed.lastPathComponent : stem
        }
        return currentURLString
    }

    public var displayHost: String {
        if let pdf = activePDF {
            if pdf.isLocalFileSource {
                return pdf.displayTitle
            }
            if let host = pdf.sourceURL.host() {
                let normalized = LiveContainerEnvironment.HostNormalizer.normalize(host)
                return normalized.isEmpty ? host : normalized
            }
            return pdf.displayTitle
        }
        if let parsed = URL(string: currentURLString) {
            if parsed.isFileURL {
                let name = (parsed.lastPathComponent as NSString).deletingPathExtension
                return name.isEmpty ? L("Local PDF") : name
            }
            if let host = parsed.host() {
                let normalized = LiveContainerEnvironment.HostNormalizer.normalize(host)
                return normalized.isEmpty ? host : normalized
            }
        }
        return isPrivate ? L("Ephemeral Session") : L("Start Page")
    }

    /// True while a live `WKWebView` (and backing `WebContent` process) is currently allocated for this tab.
    public private(set) var hasLiveWebView: Bool = false
    /// True when this tab previously had a live page and was hibernated to reclaim RAM, holding `interactionState`.
    public private(set) var isHibernated: Bool = false
    /// True when a deferred URL or persisted `interactionState` is staged with zero `WKWebView` allocated yet.
    public private(set) var hasDeferredRestoreURL: Bool = false
    /// User-controlled pin state; pinned tabs stay grouped at the leading edge and are exempted from routine hibernation.
    public internal(set) var isPinned: Bool = false
    /// Wall-clock timestamp recorded when the user left this tab (or opened it in background); `nil` while active.
    public internal(set) var lastDeactivatedAt: Date?
    /// True when this tab was preloaded in background (`⌘+Click`/middle-click) and has never been activated yet.
    public internal(set) var wasLoadedInBackgroundWithoutActivation: Bool = false
    /// Single-source-of-truth lifecycle state used by both tab eviction logic and UI indicators.
    public var lifecycleState: TabLifecycleState {
        if hasLiveWebView || activePDF != nil {
            return .active
        }
        if isHibernated {
            return .hibernated
        }
        if hasDeferredRestoreURL || savedInteractionState != nil {
            return .deferred
        }
        return .empty
    }
    /// Current effective page zoom (`0.5...2.0`, default `1.0`).
    public private(set) var pageZoom: Double = 1.0
    /// Marks this tab as running an active fingerprint/diagnostic audit (exempts it from LRU hibernation).
    public var isAuditInProgress: Bool = false
    /// Marks this tab as owning an active download (exempts it from LRU hibernation).
    public var hasActiveDownload: Bool = false
    /// Last sampled `WKWebView` media playback state.
    public private(set) var lastKnownMediaPlaybackState: WKMediaPlaybackState = .none
    /// True only when active playback is genuinely audible (not muted autoplay banners/GIFs)
    /// and the user has actually visited the tab.
    public private(set) var lastKnownHasAudibleMedia: Bool = false

    /// Live `WKWebView` allocated lazily on demand via `ensureWebView()`.
    /// Dormant/background/hibernated tabs never allocate a `WKWebView` until activated or explicitly accessed.
    public var webView: WKWebView {
        ensureWebView()
    }

    /// Read-only access to the live `WKWebView` without triggering lazy allocation.
    public var liveWebViewIfLoaded: WKWebView? {
        backingWebView
    }

    /// True if this tab must never be hibernated under normal LRU / idle sweeps
    /// due to pin state, active audible media/PiP, capture, downloads, probing, or auditing.
    public var isExemptFromHibernation: Bool {
        if isPinned {
            return true
        }
        if isProbingMedia || activeProbeCount > 0 || isAuditInProgress || hasActiveDownload || hasActiveWKDownload || isLoadingInlinePDF {
            return true
        }
        if lastKnownHasAudibleMedia && !wasLoadedInBackgroundWithoutActivation {
            return true
        }
        if let wv = backingWebView {
            if wv.fullscreenState != .notInFullscreen
                || wv.cameraCaptureState != .none
                || wv.microphoneCaptureState != .none {
                return true
            }
        }
        return false
    }

    @discardableResult
    public func refreshMediaPlaybackState() async -> WKMediaPlaybackState {
        guard let wv = backingWebView else {
            lastKnownMediaPlaybackState = .none
            lastKnownHasAudibleMedia = false
            return .none
        }
        let state = await wv.requestMediaPlaybackState()
        lastKnownMediaPlaybackState = state
        guard state == .playing, !wasLoadedInBackgroundWithoutActivation else {
            lastKnownHasAudibleMedia = false
            return state
        }
        lastKnownHasAudibleMedia = await Self.probeAudibleMediaPlayback(in: wv)
        return state
    }

    /// True if this tab can be safely put to sleep by the user (inactive web tab with no active download, PDF, or capture).
    public var canBePutToSleep: Bool {
        guard hasLiveWebView,
              activePDF == nil,
              !hasActiveDownload,
              !hasActiveWKDownload,
              !isLoadingInlinePDF else {
            return false
        }
        if let wv = backingWebView,
           (wv.fullscreenState != .notInFullscreen
            || wv.cameraCaptureState != .none
            || wv.microphoneCaptureState != .none) {
            return false
        }
        return true
    }

    /// Distinguishes genuinely audible media (unmuted `<video>`/`<audio>`, Web Audio `AudioContext`,
    /// or cross-origin media iframes) from silent autoplay banners/GIF `<video muted autoplay>` loops.
    internal static func probeAudibleMediaPlayback(in webView: WKWebView) async -> Bool {
        let js = """
            return (() => {
              const els = document.querySelectorAll('video, audio');
              if (els.length === 0) return true;
              let sawPlaying = false;
              for (let i = 0; i < els.length; i++) {
                const m = els[i];
                if (!m.paused && !m.ended) {
                  sawPlaying = true;
                  if (!m.muted && m.volume > 0) return true;
                }
              }
              if (!sawPlaying) return true;
              const iframes = document.querySelectorAll('iframe');
              for (let i = 0; i < iframes.length; i++) {
                try {
                  const doc = iframes[i].contentDocument;
                  if (!doc) return true;
                  const subEls = doc.querySelectorAll('video, audio');
                  for (let j = 0; j < subEls.length; j++) {
                    const sm = subEls[j];
                    if (!sm.paused && !sm.ended && !sm.muted && sm.volume > 0) return true;
                  }
                } catch (_) {
                  return true;
                }
              }
              return false;
            })();
            """
        do {
            let result = try await webView.callAsyncJavaScript(js, contentWorld: .defaultClient)
            if let audible = result as? Bool {
                return audible
            }
            if let num = result as? NSNumber {
                return num.boolValue
            }
        } catch {
            // If JS evaluation fails (e.g. restricted document), conservatively preserve `.playing`.
            return true
        }
        return true
    }

    /// Returns serialized `WKWebView.interactionState` bytes (bounded by `maxBytes`) for SQLite persistence.
    /// Never persists Private tabs or PDFs; captures live `WKWebView` state only when `captureLive == true`.
    public func persistedInteractionStateData(maxBytes: Int, captureLive: Bool) -> Data? {
        guard !isPrivate, activePDF == nil, !currentURLString.isEmpty, maxBytes > 0 else { return nil }
        if let saved = savedInteractionState as? Data, !saved.isEmpty, saved.count <= maxBytes {
            return saved
        }
        if captureLive,
           let wv = backingWebView,
           wv.url != nil,
           let liveData = wv.interactionState as? Data,
           !liveData.isEmpty,
           liveData.count <= maxBytes {
            return liveData
        }
        return nil
    }

    /// Scrubs in-memory `savedInteractionState` when browsing history or cookies/sessions are cleared,
    /// converting hibernated tabs cleanly to fresh URL reloads on next activation.
    public func clearSavedInteractionState() {
        interactionStateRestoreGeneration &+= 1
        isPendingAsyncInteractionStateRestore = false
        savedInteractionState = nil
        if isHibernated {
            isHibernated = false
            if activePDF == nil, !currentURLString.isEmpty {
                deferredRestoreURLString = currentURLString
            }
        }
    }

    private func resolveLazyInteractionStateIfNeeded() {
        guard savedInteractionState == nil, let loader = interactionStateLoader else { return }
        interactionStateLoader = nil
        if let data = loader(), !data.isEmpty {
            savedInteractionState = data
        }
    }

    /// Wipes both serialized `interactionState` AND live `WKBackForwardList` / PDF navigation stacks
    /// so cleared browsing history or sessions can never resurface via Back navigation or future flushes.
    public func scrubHistoryAndRebuildIfLoaded(isActiveTab: Bool) {
        interactionStateRestoreGeneration &+= 1
        isPendingAsyncInteractionStateRestore = false
        savedInteractionState = nil
        pdfBackStack.removeAll()
        pdfForwardStack.removeAll()
        pdfReturnAfterWebBackEntry = nil
        canGoBack = false
        canGoForward = false

        if let wv = backingWebView {
            if activePDF != nil {
                // Keep the open PDF intact while wiping the underlying WebView's back/forward stack.
                detachWebViewResources(wv)
                isHibernated = false
                return
            }
            let urlToReload = (wv.url?.absoluteString.isEmpty == false ? wv.url?.absoluteString : nil) ?? currentURLString
            if !urlToReload.isEmpty {
                currentURLString = urlToReload
            }
            detachWebViewResources(wv)
            isHibernated = false
            if !urlToReload.isEmpty {
                if isActiveTab {
                    load(urlString: urlToReload, clearPreviousStreams: false)
                } else {
                    deferredRestoreURLString = urlToReload
                }
            }
            return
        }

        clearSavedInteractionState()
    }

    private var backingWebView: WKWebView?
    /// Any assignment (including `nil`) supersedes a pending lazy SQLite loader so a stale on-disk blob
    /// can never resurface after hibernation, explicit navigation, or history scrubbing.
    private var savedInteractionState: Any? {
        didSet { interactionStateLoader = nil }
    }
    /// Deferred tabs restored with `loadOpenTabs(includeInteractionState: false)` fetch their serialized
    /// back/forward stack from SQLite only when hydrated (`ensureWebView()` / `hydrateDeferredURLIfNeeded()`).
    @ObservationIgnored public var interactionStateLoader: (@MainActor () -> Data?)?
    /// True while a deferred tab still owns an un-fetched on-disk `interaction_state` blob; snapshot writers
    /// must carry it forward (`preserveExistingInteractionState`) instead of erasing it.
    internal var hasPendingLazyInteractionState: Bool {
        interactionStateLoader != nil
    }
    /// Largest `WKWebView.interactionState` retained in RAM across hibernation (same bound as SQLite persistence).
    private static let maxRetainedInteractionStateBytes = TabCachingBudget.defaultMaxPersistedInteractionStateBytes
    internal let contentBlocker: CleanroomContentBlocker
    private let websiteDataStoreProvider: (@MainActor () -> WKWebsiteDataStore)?
    private let siteRuleProvider: (@MainActor (String) -> SiteRuleRecord?)?
    private let profileFingerprintSeedProvider: (@MainActor () -> String?)?
    private let profileUserAgentProvider: (@MainActor () -> BrowserUserAgentProfile?)?
    private let profileSearchProvider: (@MainActor () -> (BrowserSearchEngine, String))?
    public var onRotateProfileFingerprintSeed: (@MainActor () -> String)?
    public var onUpdateSiteRule: (@MainActor (_ host: String, _ shieldMode: Int?, _ darkMode: Int?) -> Void)?

    /// Profile scope attributed to downloads initiated from this tab (`BrowserProfile.privateTransferProfileID`
    /// for Private tabs so ephemeral cookies never mix with Default profile auth headers).
    public var transferSourceProfileID: String? {
        isPrivate ? BrowserProfile.privateTransferProfileID : profileID
    }
    private var privateFingerprintSeed: String?
    public private(set) var pageCanvasColor: UIColor?
    private var isSyntheticDarkActive: Bool = false
    private var lastInstalledScriptSignature: String?
    private var lastAppliedEffectiveShield: Bool?
    private var lastAppliedShieldTier: SiteShieldTier?
    private var lastAttachedRuleListGeneration: UInt64?
    private var lastAttachedUserRuleListGeneration: UInt64?
    @ObservationIgnored private var shieldApplyToken: UInt64 = 0
    @ObservationIgnored private var navigationGeneration: UInt64 = 0
    internal private(set) var lastAppliedCosmeticTier: CleanroomContentBlocker.CosmeticTier?
    private var attachedNetworkLists: [WKContentRuleList] = []
    private var attachedGenericCosmeticLists: [WKContentRuleList] = []
    private var attachedSpecificCosmeticLists: [WKContentRuleList] = []
    private var attachedUserRuleList: WKContentRuleList?
    internal var attachedNetworkRuleListCount: Int { attachedNetworkLists.count }
    internal var attachedGenericCosmeticRuleListCount: Int { attachedGenericCosmeticLists.count }
    internal var attachedSpecificCosmeticRuleListCount: Int { attachedSpecificCosmeticLists.count }

    internal struct ClickGestureAudit: Sendable {
        let isTrusted: Bool
        let isInvisibleOverlay: Bool
        let overMedia: Bool
        let areaRatio: Double
        let anchorHref: String?
        let anchorTargetBlank: Bool
        let isMainFrame: Bool
        let recordedAt: ContinuousClock.Instant
    }

    @ObservationIgnored private var lastClickGestureAudit: ClickGestureAudit?
    internal private(set) var isPendingPopupQuarantine: Bool = false
    @ObservationIgnored private var popupQuarantineOpenerURL: URL?
    @ObservationIgnored private var popupQuarantineDeadline: ContinuousClock.Instant?
    @ObservationIgnored private weak var popupQuarantineOpenerSession: CleanroomWebKitSession?
    @ObservationIgnored private var pendingExplicitLoadURL: URL?
    private struct RecentSanitizedNavigation {
        let original: String
        let sanitized: String
        let hopCount: Int
        let recordedAt: ContinuousClock.Instant
    }
    @ObservationIgnored private var recentSanitizedNavigation: RecentSanitizedNavigation?
    @ObservationIgnored private var lastAppliedUserAgentProfile: BrowserUserAgentProfile?
    @ObservationIgnored private var lastAppliedAutoDarkMode: Bool?
    @ObservationIgnored private var lastAppliedDarkConfigKey: String?
    @ObservationIgnored private var lastCommittedDocumentKey: String?
    @ObservationIgnored private var darkFetchInFlightCount: Int = 0
    @ObservationIgnored private var darkFetchNavigationCount: Int = 0
    @ObservationIgnored private var darkFetchSessionGeneration: UInt64 = 0
    private static let maxConcurrentDarkFetches = 16
    private static let maxDarkFetchesPerNavigation = 120
    #if targetEnvironment(macCatalyst)
    fileprivate struct MacHoverContextHit {
        let linkURL: URL?
        let imageURL: URL?
        let cssRect: CGRect?
        let updatedAt: TimeInterval
    }
    @ObservationIgnored fileprivate var macHoverContextHit: MacHoverContextHit?
    @ObservationIgnored private var macContextMenuBridge: MacWebViewContextMenuBridge?
    @ObservationIgnored private weak var macContextMenuInteraction: UIContextMenuInteraction?
    @ObservationIgnored private weak var macContextMenuHostView: UIView?
    #endif
    private var deferredRestoreURLString: String? {
        didSet {
            let next = (deferredRestoreURLString != nil)
            if hasDeferredRestoreURL != next {
                hasDeferredRestoreURL = next
            }
        }
    }
    @ObservationIgnored private var lastWebContentCrashRecoveryAt: Date?
    @ObservationIgnored private var interactionStateRestoreGeneration: UInt64 = 0
    @ObservationIgnored private var isPendingAsyncInteractionStateRestore: Bool = false
    @ObservationIgnored private var isCapturingSnapshot: Bool = false
    private var needsSettingsSyncOnActivate: Bool = false
    @ObservationIgnored private var lastOpenTabTimestamp: ContinuousClock.Instant?
    private struct PendingInlinePDFCapture {
        let generation: UInt64
        let sourceURL: URL
        let suggestedFilename: String
        var resolvedFilename: String
        var destinationURL: URL?
    }

    private struct PDFHistoryEntry {
        let sourceURL: URL
        let title: String
        let localFileURL: URL?
        let isTemporaryPreviewFile: Bool
        let pageIndex: Int
    }

    @ObservationIgnored private var activeWKDownloads: [ObjectIdentifier: WKDownload] = [:]
    @ObservationIgnored private var wkDownloadDestinations: [ObjectIdentifier: URL] = [:]
    @ObservationIgnored private var pendingInlinePDFCapture: PendingInlinePDFCapture?
    @ObservationIgnored private var inlinePDFDownloads: [ObjectIdentifier: PendingInlinePDFCapture] = [:]
    @ObservationIgnored private var activeInlinePDFDownloadKey: ObjectIdentifier?
    @ObservationIgnored private var inlinePDFProgressObservation: NSKeyValueObservation?
    @ObservationIgnored private var inlinePDFGeneration: UInt64 = 0
    private var pdfBackStack: [PDFHistoryEntry] = []
    private var pdfForwardStack: [PDFHistoryEntry] = []
    private var pdfReturnAfterWebBackEntry: (entry: PDFHistoryEntry, webBackCountAtPush: Int)?
    @ObservationIgnored private var approvedLANTrustCertHashes: Set<String> = []
    @ObservationIgnored private var loadingObservation: NSKeyValueObservation?
    @ObservationIgnored private var progressObservation: NSKeyValueObservation?
    @ObservationIgnored private var titleObservation: NSKeyValueObservation?
    @ObservationIgnored private var urlObservation: NSKeyValueObservation?
    @ObservationIgnored private var backObservation: NSKeyValueObservation?
    @ObservationIgnored private var forwardObservation: NSKeyValueObservation?
    @ObservationIgnored private var underPageColorObservation: NSKeyValueObservation?
    @ObservationIgnored private var themeColorObservation: NSKeyValueObservation?
    @ObservationIgnored private var secureContentObservation: NSKeyValueObservation?

    public convenience override init() {
        self.init(isPrivate: false)
    }

    /// Safety net for sessions released without `teardown()`: unhooks WebKit delegates and script handlers
    /// so a lingering `WKWebView` (still referenced by a view hierarchy or WebKit) can never message a dead tab.
    /// Avoids anything that forms a weak reference to `self` (illegal for an NSObject mid-deallocation).
    isolated deinit {
        inlinePDFProgressObservation?.invalidate()
        for download in activeWKDownloads.values {
            download.delegate = nil
            download.cancel(nil)
        }
        guard let wv = backingWebView else { return }
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.stopLoading()
        wv.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    public convenience init(isPrivate: Bool) {
        self.init(id: UUID(), isPrivate: isPrivate)
    }

    public init(
        id: UUID,
        isPrivate: Bool,
        profileID: String? = nil,
        contentBlocker: CleanroomContentBlocker = .shared,
        websiteDataStoreProvider: (@MainActor () -> WKWebsiteDataStore)? = nil,
        privateWebsiteDataStoreProvider: (@MainActor () -> WKWebsiteDataStore)? = nil,
        siteRuleProvider: (@MainActor (String) -> SiteRuleRecord?)? = nil,
        profileFingerprintSeedProvider: (@MainActor () -> String?)? = nil,
        profileUserAgentProvider: (@MainActor () -> BrowserUserAgentProfile?)? = nil,
        profileSearchProvider: (@MainActor () -> (BrowserSearchEngine, String))? = nil
    ) {
        self.id = id
        self.isPrivate = isPrivate
        self.profileID = isPrivate ? nil : (profileID ?? BrowserProfile.defaultID)
        self.contentBlocker = contentBlocker
        self.websiteDataStoreProvider = websiteDataStoreProvider ?? privateWebsiteDataStoreProvider
        self.siteRuleProvider = siteRuleProvider
        self.profileFingerprintSeedProvider = profileFingerprintSeedProvider
        self.profileUserAgentProvider = profileUserAgentProvider
        self.profileSearchProvider = profileSearchProvider
        self.isShieldEnabled = CleanroomBrowserStore.persistedGlobalShieldEnabled
        self.privateFingerprintSeed = isPrivate ? FingerprintShieldEngine.generateCryptographicSeed() : nil
        // Lightweight init: defer `WKWebView` allocation until `ensureWebView()` on activation or navigation.
        self.mediaCapture = MediaCaptureCoordinator(webView: nil)
        super.init()
    }

    private var effectiveProfileUserAgent: BrowserUserAgentProfile {
        profileUserAgentProvider?() ?? BrowserUserAgentProfile.persistedCurrent
    }

    private var effectiveFingerprintSeed: String? {
        if isPrivate {
            return privateFingerprintSeed
        }
        guard FingerprintShieldEngine.shared.isEnabled else { return nil }
        return profileFingerprintSeedProvider?() ?? FingerprintShieldEngine.shared.standardSeed
    }

    /// Lazily instantiates the backing `WKWebView`, wires delegates/KVO/scripts, attaches `MediaCaptureCoordinator`,
    /// and seamlessly restores saved `interactionState` if this tab was previously hibernated.
    @discardableResult
    public func ensureWebView() -> WKWebView {
        if let existing = backingWebView {
            return existing
        }
        return ensureWebView(initialHost: URL(string: currentURLString)?.host())
    }

    /// Variant used by navigations that already know their destination host, so the very first script/UA/zoom
    /// install targets that host instead of the stale `currentURLString` (avoids an immediate reinstall).
    @discardableResult
    internal func ensureWebView(initialHost: String?) -> WKWebView {
        if let existing = backingWebView {
            return existing
        }
        resolveLazyInteractionStateIfNeeded()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = websiteDataStoreProvider?()
            ?? (isPrivate ? .nonPersistent() : .default())

        let wv = configureAndInstallWebView(configuration: config, initialHost: initialHost)

        if let savedState = savedInteractionState {
            savedInteractionState = nil
            let fallbackURL = deferredRestoreURLString ?? currentURLString
            deferredRestoreURLString = nil
            let shieldEnabled = (lastAppliedEffectiveShield == true)
            if !shieldEnabled || hasCompiledRuleLists(contentBlocker) {
                syncContentBlockerForHostNavigation(initialHost)
                wv.interactionState = savedState
            } else {
                // Cold-launch restore: wait for cached content-blocker bytecode (~5–15 ms mmap)
                // before applying `interactionState` so initial network requests are blocked from frame 1.
                interactionStateRestoreGeneration &+= 1
                let gen = interactionStateRestoreGeneration
                isPendingAsyncInteractionStateRestore = true
                Task { @MainActor [weak self] in
                    guard let self, self.backingWebView === wv, self.interactionStateRestoreGeneration == gen else { return }
                    _ = await self.contentBlocker.fastRestoreCachedListsIfAvailable()
                    guard self.backingWebView === wv, self.interactionStateRestoreGeneration == gen else { return }
                    self.isPendingAsyncInteractionStateRestore = false
                    self.syncContentBlockerForHostNavigation(initialHost)
                    wv.interactionState = savedState
                    if wv.backForwardList.currentItem == nil && !wv.isLoading && !fallbackURL.isEmpty {
                        self.load(urlString: fallbackURL, clearPreviousStreams: true)
                    }
                }
            }
        }

        return wv
    }

    /// Instantiates the backing `WKWebView` directly from WebKit's `createWebViewWith` configuration
    /// so OAuth `window.opener.postMessage` and `window.close()` remain natively linked to the opener tab.
    @discardableResult
    internal func attachChildWebView(
        using configuration: WKWebViewConfiguration,
        initialURL: URL?
    ) -> WKWebView {
        if let existing = backingWebView {
            return existing
        }

        if let initialURL,
           let scheme = initialURL.scheme?.lowercased(),
           (scheme == "http" || scheme == "https") {
            currentURLString = initialURL.absoluteString
        } else {
            // Quarantine deferred `about:blank` / URL-less child tabs so their first real navigation
            // is evaluated against `$popup` rules before a delayed popunder redirect can escape.
            markAsPopupQuarantine(openerURL: nil, openerSession: nil)
        }

        return configureAndInstallWebView(
            configuration: configuration,
            initialHost: initialURL?.host()
        )
    }

    internal func markAsPopupQuarantine(
        openerURL: URL?,
        openerSession: CleanroomWebKitSession?,
        ttl: Duration = .seconds(4)
    ) {
        isPendingPopupQuarantine = true
        popupQuarantineOpenerURL = openerURL
        popupQuarantineOpenerSession = openerSession
        popupQuarantineDeadline = .now + ttl
    }

    private func clearPopupQuarantine() {
        isPendingPopupQuarantine = false
        popupQuarantineOpenerURL = nil
        popupQuarantineDeadline = nil
        popupQuarantineOpenerSession = nil
    }

    private func configureAndInstallWebView(
        configuration config: WKWebViewConfiguration,
        initialHost: String?
    ) -> WKWebView {
        if websiteDataStoreProvider == nil || isPrivate {
            SystemProxyBridge.sync(dataStore: config.websiteDataStore)
        }
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let activeUAProfile = resolvedUserAgentProfile(
            global: effectiveProfileUserAgent,
            forHost: initialHost
        )
        let activeAutoDark = resolvedAutoDarkMode(
            global: CleanroomBrowserStore.persistedAutoWebPageDarkMode,
            forHost: initialHost
        )
        let activeZoom = resolvedPageZoom(forHost: initialHost)
        config.defaultWebpagePreferences.preferredContentMode = activeUAProfile.preferredContentMode

        // Always allocate an isolated `WKUserContentController` per tab (even for WebKit-provided
        // child configurations) so script handlers and teardown never collide with the opener tab.
        let contentController = WKUserContentController()
        if isPrivate, privateFingerprintSeed == nil {
            privateFingerprintSeed = FingerprintShieldEngine.generateCryptographicSeed()
        }
        let activeBootSeed = effectiveFingerprintSeed
        let blocker = contentBlocker
        let siteHost = blocker.normalizeSiteRuleHost(initialHost)
        let ruleHost = blocker.normalizeRuleMatchHost(initialHost)
        let initialShieldTier = resolvedEffectiveShieldTier(
            forHost: siteHost,
            globalEnabled: isShieldEnabled
        )
        let effectiveInitialShield = initialShieldTier.isEnabled
        let initialTier: CleanroomContentBlocker.CosmeticTier? = effectiveInitialShield
            ? blocker.cosmeticTier(forHost: ruleHost)
            : nil
        // Synchronous 0-frame pre-execution install of the complete script set + already-warm rule lists
        // so the very first navigation never triggers a redundant `removeAllUserScripts()` / `add(list)` cycle.
        blocker.installUserScripts(
            on: contentController,
            shieldEnabled: effectiveInitialShield,
            forHost: ruleHost,
            includeFingerprintShield: activeBootSeed != nil,
            fingerprintSeedOverride: activeBootSeed,
            userAgentProfileOverride: activeUAProfile,
            autoWebPageDarkModeOverride: activeAutoDark,
            cosmeticTierOverride: initialTier
        )
        self.lastAppliedShieldTier = initialShieldTier
        if effectiveInitialShield && hasCompiledRuleLists(blocker), let initialTier {
            attachFullRuleListBuckets(
                on: contentController,
                tier: initialTier,
                blocker: blocker
            )
            self.lastAttachedRuleListGeneration = blocker.compiledListsGeneration
            self.lastAttachedUserRuleListGeneration = blocker.userRuleListGeneration
            self.lastAppliedCosmeticTier = initialTier
        } else {
            self.attachedNetworkLists = []
            self.attachedGenericCosmeticLists = []
            self.attachedSpecificCosmeticLists = []
            self.attachedUserRuleList = nil
            self.lastAttachedRuleListGeneration = nil
            self.lastAttachedUserRuleListGeneration = nil
            self.lastAppliedCosmeticTier = nil
        }
        config.userContentController = contentController

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        wv.isOpaque = true
        wv.backgroundColor = .systemBackground
        wv.scrollView.backgroundColor = .systemBackground
        applyWebViewInterfaceStyle(on: wv, effectiveDarkEnabled: activeAutoDark)
        if let activeBootSeed {
            wv.customUserAgent = FingerprintShieldEngine.persona(forSeed: activeBootSeed, profile: activeUAProfile).userAgent
        } else {
            wv.customUserAgent = activeUAProfile.userAgentString
        }
        wv.pageZoom = CGFloat(activeZoom)
        wv.allowsBackForwardNavigationGestures = true
        wv.isFindInteractionEnabled = true

        self.backingWebView = wv
        self.hasLiveWebView = true
        self.isHibernated = false
        self.needsSettingsSyncOnActivate = false
        self.pageZoom = activeZoom
        self.lastAppliedUserAgentProfile = activeUAProfile
        self.lastAppliedAutoDarkMode = activeAutoDark
        self.lastAppliedDarkConfigKey = Self.darkConfigKey(effectiveEnabled: activeAutoDark)
        self.lastInstalledScriptSignature = computeScriptSignature(forHost: ruleHost, shieldEnabled: isShieldEnabled)
        self.lastAppliedEffectiveShield = effectiveInitialShield
        self.mediaCapture.attach(webView: wv)

        contentController.add(
            WeakScriptMessageProxy(target: self),
            name: BrowserInjectedScripts.snifferMessageHandlerName
        )
        contentController.addScriptMessageHandler(
            WeakDarkFetchMessageProxy(target: self),
            contentWorld: .page,
            name: DarkReaderEngine.fetchMessageHandlerName
        )
        contentController.add(
            WeakClientBridgeMessageProxy(target: self),
            contentWorld: .defaultClient,
            name: BrowserInjectedScripts.clientBridgeMessageHandlerName
        )
        wv.navigationDelegate = self
        wv.uiDelegate = self
        #if targetEnvironment(macCatalyst)
        installMacContextMenuInteraction(on: wv)
        #endif

        installObservations(on: wv)

        blocker.registerController(
            contentController,
            profileID: profileID,
            currentHostProvider: { [weak self] in self?.activeRuleMatchHost },
            isEnabledProvider: { [weak self] in
                guard let self else { return false }
                return self.resolvedEffectiveShield(forHost: self.activeNavigationHost, globalEnabled: self.isShieldEnabled)
            },
            fingerprintSeedProvider: { [weak self] in
                self?.effectiveFingerprintSeed
            },
            userAgentProfileProvider: { [weak self] in
                guard let self else { return nil }
                return self.resolvedUserAgentProfile(global: self.effectiveProfileUserAgent)
            },
            autoWebPageDarkModeProvider: { [weak self] in
                guard let self else { return nil }
                return self.resolvedAutoDarkMode(global: CleanroomBrowserStore.persistedAutoWebPageDarkMode)
            }
        )
        blocker.noteControllerRuleListState(
            contentController,
            enabled: effectiveInitialShield && lastAttachedRuleListGeneration != nil,
            generation: lastAttachedRuleListGeneration,
            tier: lastAppliedCosmeticTier
        )

        if effectiveInitialShield && !hasCompiledRuleLists(blocker) {
            Task { @MainActor [weak self] in
                guard let self, self.backingWebView === wv else { return }
                let restored = await self.contentBlocker.fastRestoreCachedListsIfAvailable()
                guard self.backingWebView === wv, (!restored.isEmpty || self.hasCompiledRuleLists(self.contentBlocker)) else { return }
                self.syncContentBlockerForHostNavigation(self.activeRuleMatchHost)
            }
        }

        return wv
    }

    private func installObservations(on wv: WKWebView) {
        loadingObservation = wv.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view,
                      !self.isLoadingInlinePDF, self.activePDF == nil else { return }
                let next = view.isLoading
                if next && !self.isLoading {
                    self.navigationGeneration &+= 1
                }
                if self.isLoading != next {
                    self.isLoading = next
                }
            }
        }
        progressObservation = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view,
                      !self.isLoadingInlinePDF, self.activePDF == nil else { return }
                let next = view.estimatedProgress
                if next != self.estimatedProgress,
                   (next <= 0.01 || next >= 0.99 || abs(next - self.estimatedProgress) >= 0.03) {
                    self.estimatedProgress = next
                }
            }
        }
        titleObservation = wv.observe(\.title, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view,
                      self.activePDF == nil, !self.isLoadingInlinePDF,
                      let title = view.title, !title.isEmpty, self.pageTitle != title else { return }
                self.pageTitle = title
            }
        }
        urlObservation = wv.observe(\.url, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view,
                      self.activePDF == nil, !self.isLoadingInlinePDF,
                      let liveURL = view.url else { return }
                let str = liveURL.absoluteString
                if !str.isEmpty, self.currentURLString != str {
                    self.currentURLString = str
                }
                self.updateSecureConnectionState(for: view)
                self.mediaCapture.stageYouTubeURLIfApplicable(liveURL)
            }
        }
        backObservation = wv.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view else { return }
                self.syncEffectiveNavigationState()
            }
        }
        forwardObservation = wv.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view else { return }
                self.syncEffectiveNavigationState()
            }
        }
        underPageColorObservation = wv.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view, !self.isSyntheticDarkActive else { return }
                if let color = view.themeColor ?? view.underPageBackgroundColor, self.pageCanvasColor != color {
                    self.pageCanvasColor = color
                    view.scrollView.backgroundColor = color
                }
            }
        }
        themeColorObservation = wv.observe(\.themeColor, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view, !self.isSyntheticDarkActive else { return }
                if let color = view.themeColor ?? view.underPageBackgroundColor, self.pageCanvasColor != color {
                    self.pageCanvasColor = color
                    view.scrollView.backgroundColor = color
                }
            }
        }
        secureContentObservation = wv.observe(\.hasOnlySecureContent, options: [.initial, .new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                guard let self, self.backingWebView === view else { return }
                self.updateSecureConnectionState(for: view)
            }
        }
    }

    private func updateSecureConnectionState(for webView: WKWebView) {
        let isHTTPS = webView.url?.scheme?.lowercased() == "https"
        let next = isHTTPS && webView.hasOnlySecureContent
        if isSecureConnection != next {
            isSecureConnection = next
        }
    }

    // MARK: - Find in Page, PDF Export, History Navigation, Popups & Authenticated Headers

    public func presentFindInPage() {
        let wv = ensureWebView()
        wv.isFindInteractionEnabled = true
        wv.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    public func createCurrentPagePDF() async -> URL? {
        guard let wv = backingWebView else { return nil }
        let config = WKPDFConfiguration()
        guard let pdfData = try? await wv.pdf(configuration: config), !pdfData.isEmpty else {
            return nil
        }

        let rawBase: String = {
            let trimmedTitle = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty { return trimmedTitle }
            if let host = (wv.url ?? URL(string: currentURLString))?.host(), !host.isEmpty {
                return host
            }
            return "Page"
        }()
        let sanitizedStem = Self.sanitizeFilenameComponent(rawBase, fallback: "Page", maxLength: 80)
        let filename = sanitizedStem.lowercased().hasSuffix(".pdf") ? sanitizedStem : "\(sanitizedStem).pdf"

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent(
                "dys-tmp-pdf-\(UUID().uuidString.prefix(8))",
                isDirectory: true
            )
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let fileURL = folder.appendingPathComponent(filename, isDirectory: false)
                try pdfData.write(to: fileURL, options: .atomic)
                return fileURL
            } catch {
                return nil
            }
        }.value
    }

    // MARK: - Native In-Tab PDF Lifecycle & Unified Navigation

    private var hasUnderlyingWebPage: Bool {
        guard let url = backingWebView?.url else { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        return scheme == "http" || scheme == "https"
    }

    private func syncEffectiveNavigationState() {
        let nextCanGoBack: Bool
        let nextCanGoForward: Bool
        if activePDF != nil {
            nextCanGoBack = !pdfBackStack.isEmpty || hasUnderlyingWebPage
            nextCanGoForward = !pdfForwardStack.isEmpty
        } else {
            let webBack = backingWebView?.canGoBack ?? false
            let hasPDFReturn = pdfReturnAfterWebBackEntry != nil
            nextCanGoBack = webBack || hasPDFReturn
            nextCanGoForward = (backingWebView?.canGoForward ?? false) || !pdfForwardStack.isEmpty
        }
        if canGoBack != nextCanGoBack {
            canGoBack = nextCanGoBack
        }
        if canGoForward != nextCanGoForward {
            canGoForward = nextCanGoForward
        }
    }

    /// Unified Back navigation handling Web ↔ Native PDF transitions smoothly (0 ms return to live webpage).
    public func navigateBack() {
        if let pdf = activePDF {
            let forwardEntry = PDFHistoryEntry(
                sourceURL: pdf.sourceURL,
                title: pdf.displayTitle,
                localFileURL: pdf.isTemporaryPreviewFile ? nil : pdf.localFileURL,
                isTemporaryPreviewFile: pdf.isTemporaryPreviewFile,
                pageIndex: pdf.currentPageIndex
            )
            pdfForwardStack.append(forwardEntry)

            if let previousPDF = pdfBackStack.popLast() {
                dismissActivePDF(restoreUnderlyingWebMetadata: false)
                restorePDFHistoryEntry(previousPDF)
                return
            }

            if hasUnderlyingWebPage {
                dismissActivePDF(restoreUnderlyingWebMetadata: true)
                return
            }

            // No underlying page or prior PDF; drop pushed forward entry and sync.
            _ = pdfForwardStack.popLast()
            syncEffectiveNavigationState()
            return
        }

        if let pendingReturn = pdfReturnAfterWebBackEntry {
            let currentWebBackCount = backingWebView?.backForwardList.backList.count ?? 0
            if currentWebBackCount <= pendingReturn.webBackCountAtPush {
                pdfReturnAfterWebBackEntry = nil
                restorePDFHistoryEntry(pendingReturn.entry)
                return
            }
        }

        backingWebView?.goBack()
        syncEffectiveNavigationState()
    }

    /// Unified Forward navigation handling Web ↔ Native PDF transitions.
    public func navigateForward() {
        if activePDF != nil {
            guard let nextPDF = pdfForwardStack.popLast() else { return }
            if let current = activePDF {
                pdfBackStack.append(
                    PDFHistoryEntry(
                        sourceURL: current.sourceURL,
                        title: current.displayTitle,
                        localFileURL: current.isTemporaryPreviewFile ? nil : current.localFileURL,
                        isTemporaryPreviewFile: current.isTemporaryPreviewFile,
                        pageIndex: current.currentPageIndex
                    )
                )
            }
            dismissActivePDF(restoreUnderlyingWebMetadata: false)
            restorePDFHistoryEntry(nextPDF)
            return
        }

        if let wv = backingWebView, wv.canGoForward {
            wv.goForward()
            syncEffectiveNavigationState()
            return
        }

        if let nextPDF = pdfForwardStack.popLast() {
            restorePDFHistoryEntry(nextPDF)
        }
    }

    /// Reloads either the active native PDF or the active `WKWebView` page.
    public func reloadCurrentContent() {
        if let pdf = activePDF {
            if pdf.isLocalFileSource {
                openLocalPDF(
                    fileURL: pdf.localFileURL,
                    displayTitle: pdf.displayTitle,
                    isTemporaryPreviewFile: pdf.isTemporaryPreviewFile,
                    initialPageIndex: pdf.currentPageIndex
                )
            } else {
                let targetURL = pdf.sourceURL
                dismissActivePDF(restoreUnderlyingWebMetadata: false)
                load(urlString: targetURL.absoluteString, clearPreviousStreams: true)
            }
            return
        }
        backingWebView?.reload()
    }

    /// Stops either an in-flight inline PDF stream or `WKWebView` load.
    public func stopCurrentLoad() {
        if isLoadingInlinePDF {
            cancelActiveInlinePDFDownload()
            isLoading = false
            estimatedProgress = 0
            if activePDF == nil, let wv = backingWebView, let liveURL = wv.url {
                currentURLString = liveURL.absoluteString
                if let title = wv.title, !title.isEmpty {
                    pageTitle = title
                }
                updateSecureConnectionState(for: wv)
            }
            syncEffectiveNavigationState()
            return
        }
        backingWebView?.stopLoading()
    }

    /// Opens an external HTTP(S) hyperlink tapped inside an active PDF while remembering the PDF for Back.
    public func openURLFromPDF(_ url: URL) {
        if let current = activePDF {
            let entry = PDFHistoryEntry(
                sourceURL: current.sourceURL,
                title: current.displayTitle,
                localFileURL: current.isTemporaryPreviewFile ? nil : current.localFileURL,
                isTemporaryPreviewFile: current.isTemporaryPreviewFile,
                pageIndex: current.currentPageIndex
            )
            let backDepth = backingWebView?.backForwardList.backList.count ?? 0
            pdfReturnAfterWebBackEntry = (entry: entry, webBackCountAtPush: backDepth)
        }
        load(urlString: url.absoluteString, clearPreviousStreams: true, preservePDFReturnEntry: true)
    }

    /// Opens a local on-disk `.pdf` file (e.g. from Downloads Vault or iOS Files) directly inside this tab.
    public func openLocalPDF(
        fileURL: URL,
        displayTitle: String? = nil,
        isTemporaryPreviewFile: Bool = false,
        sourceURLOverride: URL? = nil,
        initialPageIndex: Int = 0,
        preserveNavigationHistory: Bool = false
    ) {
        cancelActiveInlinePDFDownload()
        dismissActivePDF(restoreUnderlyingWebMetadata: false)
        deferredRestoreURLString = nil
        savedInteractionState = nil
        interactionStateRestoreGeneration &+= 1
        isPendingAsyncInteractionStateRestore = false
        isHibernated = false
        lastLoadError = nil
        lastBlockedPopupURL = nil
        if !preserveNavigationHistory {
            pdfForwardStack.removeAll()
            pdfReturnAfterWebBackEntry = nil
        }

        let sourceURL = sourceURLOverride ?? fileURL
        let fallbackName = displayTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedFilename = PDFTabDocument.sanitizePDFFilename(
            (fallbackName?.isEmpty == false ? fallbackName! : fileURL.lastPathComponent)
        )

        isLoading = true
        isLoadingInlinePDF = true
        estimatedProgress = 0.25
        currentURLString = sourceURL.absoluteString
        pageTitle = (resolvedFilename as NSString).deletingPathExtension

        inlinePDFGeneration &+= 1
        let gen = inlinePDFGeneration
        let appearance = PDFAppearanceMode.persistedCurrent

        Task { @MainActor [weak self] in
            let parsed = await Task.detached(priority: .userInitiated) { () -> (PDFTransferBox<ThemedPDFDocument>, Int64, [PDFOutlineNode], UIImage?)? in
                guard let doc = ThemedPDFDocument(url: fileURL) else { return nil }
                doc.appearanceMode = appearance
                let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                let outline = doc.isLocked ? [] : doc.extractOutlineNodes()
                let thumb: UIImage? = doc.renderThemedThumbnail(pageIndex: 0, maxDimension: 300)
                return (PDFTransferBox(doc), size, outline, thumb)
            }.value

            guard let self, self.inlinePDFGeneration == gen else {
                if isTemporaryPreviewFile {
                    try? FileManager.default.removeItem(at: fileURL)
                }
                return
            }

            self.isLoading = false
            self.isLoadingInlinePDF = false
            self.estimatedProgress = 1.0

            guard let (docBox, byteCount, outline, thumb) = parsed else {
                if isTemporaryPreviewFile {
                    try? FileManager.default.removeItem(at: fileURL)
                }
                self.lastLoadError = WebLoadError(
                    urlString: sourceURL.absoluteString,
                    domain: "DysprosiumPDFErrorDomain",
                    code: -1,
                    localizedDescription: L("Unable to open PDF document (\(resolvedFilename))."),
                    isTLSFailure: false
                )
                self.syncEffectiveNavigationState()
                return
            }

            let pdfTabDoc = PDFTabDocument(
                sourceURL: sourceURL,
                localFileURL: fileURL,
                isTemporaryPreviewFile: isTemporaryPreviewFile,
                suggestedFilename: resolvedFilename,
                fileByteCount: byteCount,
                document: docBox.value,
                initialAppearance: appearance,
                initialOutline: outline
            )
            if initialPageIndex > 0, initialPageIndex < pdfTabDoc.pageCount {
                pdfTabDoc.currentPageIndex = initialPageIndex
            }
            self.activePDF = pdfTabDoc
            self.currentURLString = sourceURL.absoluteString
            self.pageTitle = pdfTabDoc.displayTitle
            self.isSecureConnection = (sourceURL.scheme?.lowercased() == "https")
            if let thumb {
                self.previewSnapshot = thumb
            }
            self.syncEffectiveNavigationState()

            if !self.isPrivate,
               let scheme = sourceURL.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                self.onNavigationCommitted?(sourceURL, pdfTabDoc.displayTitle)
            }
        }
    }

    /// Atomically saves the active untouched original PDF into Dysprosium's Downloads Vault
    /// without re-downloading a single byte over the network.
    public func saveActivePDFToVault() async -> URL? {
        guard let pdf = activePDF else { return nil }
        if let alreadySaved = pdf.savedVaultURL, FileManager.default.fileExists(atPath: alreadySaved.path) {
            return alreadySaved
        }
        if pdf.isSavedInVault {
            pdf.savedVaultURL = pdf.localFileURL
            return pdf.localFileURL
        }

        let sourceFile = pdf.localFileURL
        let desiredFilename = pdf.suggestedFilename
        let targetDir = LiveContainerEnvironment.downloadsDirectory
        let saved: URL? = await Task.detached(priority: .userInitiated) {
            try? LiveContainerEnvironment.commitStagedFile(
                from: sourceFile,
                toDirectory: targetDir,
                preferredFilename: desiredFilename,
                removeSource: false
            )
        }.value

        if let saved {
            if activePDF?.id == pdf.id {
                pdf.savedVaultURL = saved
            }
            onPDFSavedToVault?(saved)
        }
        return saved
    }

    private func restorePDFHistoryEntry(_ entry: PDFHistoryEntry) {
        if let local = entry.localFileURL, !entry.isTemporaryPreviewFile,
           FileManager.default.fileExists(atPath: local.path) {
            openLocalPDF(
                fileURL: local,
                displayTitle: entry.title,
                isTemporaryPreviewFile: false,
                sourceURLOverride: entry.sourceURL,
                initialPageIndex: entry.pageIndex,
                preserveNavigationHistory: true
            )
        } else {
            load(urlString: entry.sourceURL.absoluteString, clearPreviousStreams: true, preservePDFReturnEntry: true)
        }
    }

    private func dismissActivePDF(restoreUnderlyingWebMetadata: Bool) {
        guard let existing = activePDF else { return }
        activePDF = nil
        existing.dismissSearch()
        existing.cleanupTemporaryFileIfNeeded()

        if restoreUnderlyingWebMetadata, let wv = backingWebView {
            if let liveURL = wv.url {
                currentURLString = liveURL.absoluteString
            }
            if let liveTitle = wv.title, !liveTitle.isEmpty {
                pageTitle = liveTitle
            }
            updateSecureConnectionState(for: wv)
            syncPageCanvasColor(from: wv)
        }
        syncEffectiveNavigationState()
    }

    private func cancelActiveInlinePDFDownload() {
        inlinePDFGeneration &+= 1
        pendingInlinePDFCapture = nil
        inlinePDFProgressObservation?.invalidate()
        inlinePDFProgressObservation = nil
        isLoadingInlinePDF = false

        let keys = Array(inlinePDFDownloads.keys)
        for key in keys {
            if let capture = inlinePDFDownloads.removeValue(forKey: key),
               let tempDest = capture.destinationURL {
                try? FileManager.default.removeItem(at: tempDest)
            }
            if let download = activeWKDownloads.removeValue(forKey: key) {
                download.cancel(nil)
            }
            wkDownloadDestinations.removeValue(forKey: key)
        }
        activeInlinePDFDownloadKey = nil
        hasActiveWKDownload = !activeWKDownloads.isEmpty
    }

    public func buildHostScopedDownloadHeaders(for targetURL: URL) async -> [String: String] {
        let dataStore: WKWebsiteDataStore
        if let wv = backingWebView {
            dataStore = wv.configuration.websiteDataStore
        } else if let provided = websiteDataStoreProvider?() {
            dataStore = provided
        } else if isPrivate {
            dataStore = .nonPersistent()
        } else {
            dataStore = .default()
        }

        let targetHost = targetURL.host() ?? ""
        let isSecure = targetURL.scheme?.lowercased() == "https"
        let allCookies = await dataStore.httpCookieStore.allCookies()
        let cookieHeader = MediaCaptureCoordinator.buildCookieHeader(
            cookies: allCookies,
            for: targetURL
        )

        var headers: [String: String] = [:]
        if !cookieHeader.isEmpty {
            headers["Cookie"] = cookieHeader
        }

        if let liveUA = backingWebView?.customUserAgent, !liveUA.isEmpty {
            headers["User-Agent"] = liveUA
        } else {
            let profile = resolvedUserAgentProfile(
                global: effectiveProfileUserAgent,
                forHost: targetHost
            )
            if let activeSeed = effectiveFingerprintSeed {
                headers["User-Agent"] = FingerprintShieldEngine.persona(forSeed: activeSeed, profile: profile).userAgent
            } else {
                headers["User-Agent"] = profile.userAgentString
            }
        }

        if let refererURL = backingWebView?.url ?? URL(string: currentURLString),
           let refScheme = refererURL.scheme?.lowercased(),
           (refScheme == "http" || refScheme == "https") {
            // Respect no-referrer-when-downgrade (never leak HTTPS referer to plaintext HTTP download).
            if !(refScheme == "https" && !isSecure) {
                headers["Referer"] = refererURL.absoluteString
            }
        }

        return headers
    }

    public var backHistoryItems: [WebBackForwardItemSummary] {
        guard let list = backingWebView?.backForwardList else { return [] }
        return list.backList.reversed().prefix(15).enumerated().map { index, item in
            let rawTitle = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = rawTitle.isEmpty ? (item.url.host() ?? item.url.absoluteString) : rawTitle
            return WebBackForwardItemSummary(
                id: -(index + 1),
                title: displayTitle,
                url: item.url
            )
        }
    }

    public var forwardHistoryItems: [WebBackForwardItemSummary] {
        guard let list = backingWebView?.backForwardList else { return [] }
        return list.forwardList.prefix(15).enumerated().map { index, item in
            let rawTitle = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = rawTitle.isEmpty ? (item.url.host() ?? item.url.absoluteString) : rawTitle
            return WebBackForwardItemSummary(
                id: index + 1,
                title: displayTitle,
                url: item.url
            )
        }
    }

    public func navigateBackForward(offset: Int) {
        guard offset != 0, let wv = backingWebView else { return }
        guard let item = wv.backForwardList.item(at: offset) else { return }
        lastLoadError = nil
        wv.go(to: item)
    }

    public func retryLastFailedLoad() {
        let failedURL = lastLoadError?.urlString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lastLoadError = nil
        if !failedURL.isEmpty {
            if let ds = backingWebView?.configuration.websiteDataStore {
                SystemProxyBridge.sync(dataStore: ds)
            }
            load(urlString: failedURL, clearPreviousStreams: false)
        } else if let wv = backingWebView {
            SystemProxyBridge.sync(dataStore: wv.configuration.websiteDataStore)
            wv.reload()
        } else if !currentURLString.isEmpty {
            load(urlString: currentURLString, clearPreviousStreams: false)
        }
    }

    public func allowLastBlockedPopup() {
        guard let url = lastBlockedPopupURL ?? pageShieldStats.lastBlockedPopupURL else { return }
        lastBlockedPopupURL = nil
        if pageShieldStats.lastBlockedPopupURL != nil {
            var updated = pageShieldStats
            updated.lastBlockedPopupURL = nil
            pageShieldStats = updated
        }
        if let onOpenLinkInTab {
            onOpenLinkInTab(url, isPrivate, true)
        } else {
            load(urlString: url.absoluteString)
        }
    }

    public func dismissBlockedPopupBanner() {
        lastBlockedPopupURL = nil
    }

    private func recordBlockedPopup(url: URL?, showBanner: Bool) {
        blockedPopupCount += 1
        var updated = pageShieldStats
        updated.blockedPopupCount += 1
        if let url {
            updated.lastBlockedPopupURL = url
        }
        pageShieldStats = updated
        if showBanner, let url {
            lastBlockedPopupURL = url
        }
    }

    private func resetPageShieldStats(forHost rawHost: String?) {
        let siteHost = contentBlocker.normalizeSiteRuleHost(rawHost)
        let ruleHost = contentBlocker.normalizeRuleMatchHost(rawHost)
        let effective = resolvedEffectiveShield(forHost: siteHost, globalEnabled: isShieldEnabled)
        let scriptletCount = effective ? contentBlocker.matchedScriptletCount(forHost: ruleHost) : 0
        pageShieldStats = PageShieldStats(appliedScriptletCount: scriptletCount)
    }

    // MARK: - On-Demand Element Zapper & Picker (`.defaultClient`)

    public func startElementPicker(mode: ElementPickerMode) {
        guard let wv = backingWebView else { return }
        activeElementPickerMode = mode
        elementPickerState = ElementPickerState(mode: mode)
        let script = ShieldRuntimeProbes.makeElementPickerActivationScript(mode: mode.rawValue)
        wv.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
    }

    public func stepElementPicker(direction: Int) {
        guard activeElementPickerMode == .picker, let wv = backingWebView else { return }
        let js = direction >= 0
            ? "typeof window.__dysPickerStepParent === 'function' ? window.__dysPickerStepParent() : false;"
            : "typeof window.__dysPickerStepChild === 'function' ? window.__dysPickerStepChild() : false;"
        wv.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
    }

    public func undoLastZappedElement() {
        guard activeElementPickerMode == .zapper, let wv = backingWebView else { return }
        let js = "typeof window.__dysPickerUndoZap === 'function' ? window.__dysPickerUndoZap() : false;"
        wv.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
    }

    public func confirmElementPicker() {
        guard let mode = activeElementPickerMode, let wv = backingWebView else { return }
        let js = "typeof window.__dysPickerConfirm === 'function' ? window.__dysPickerConfirm() : false;"
        wv.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
        if mode == .zapper {
            activeElementPickerMode = nil
            elementPickerState = nil
        }
    }

    public func cancelElementPicker() {
        let wasActive = (activeElementPickerMode != nil || elementPickerState != nil)
        activeElementPickerMode = nil
        elementPickerState = nil
        guard wasActive, let wv = backingWebView else { return }
        let js = "typeof window.__dysPickerCancel === 'function' ? window.__dysPickerCancel(true) : false;"
        wv.evaluateJavaScript(js, in: nil, in: .defaultClient, completionHandler: nil)
    }

    // MARK: - Host Normalization & Content Blocker Synchronization

    /// Normalized site-rule host (`www.` stripped) for user-facing per-site settings, bypasses, and Dark Reader.
    private var activeNavigationHost: String? {
        contentBlocker.normalizeSiteRuleHost(
            (backingWebView?.url ?? URL(string: currentURLString))?.host()
        )
    }

    /// Exact rule-matching host (lowercase, trailing dots trimmed, `www.` preserved) for scriptlet,
    /// cosmetic tier (`$generichide`/`$elemhide`/`$specifichide`), and filter matching.
    private var activeRuleMatchHost: String? {
        contentBlocker.normalizeRuleMatchHost(
            (backingWebView?.url ?? URL(string: currentURLString))?.host()
        )
    }

    private func resolvedUserAgentProfile(
        global: BrowserUserAgentProfile,
        forHost hostOverride: String? = nil
    ) -> BrowserUserAgentProfile {
        let candidateHost = contentBlocker.normalizeSiteRuleHost(hostOverride) ?? activeNavigationHost
        if let candidateHost,
           let rule = siteRuleProvider?(candidateHost) {
            if rule.uaMode == 1 { return .iosSafari }
            if rule.uaMode == 2 { return .macosSafari }
        }
        return global
    }

    private func resolvedAutoDarkMode(
        global: Bool,
        forHost hostOverride: String? = nil
    ) -> Bool {
        let candidateHost = contentBlocker.normalizeSiteRuleHost(hostOverride) ?? activeNavigationHost
        if let candidateHost,
           let rule = siteRuleProvider?(candidateHost) {
            if rule.darkMode == 1 { return true }
            if rule.darkMode == -1 { return false }
        }
        return global
    }

    public func resolvedEffectiveShieldTier(
        forHost hostOverride: String? = nil,
        globalEnabled: Bool? = nil
    ) -> SiteShieldTier {
        let effectiveGlobal = globalEnabled ?? isShieldEnabled
        let candidateHost = contentBlocker.normalizeSiteRuleHost(hostOverride) ?? activeNavigationHost
        if let candidateHost,
           let rule = siteRuleProvider?(candidateHost) {
            if rule.shieldMode == SiteShieldTier.aggressive.rawValue { return .aggressive }
            if rule.shieldMode >= SiteShieldTier.standard.rawValue { return .standard }
            if rule.shieldMode == SiteShieldTier.off.rawValue { return .off }
        }
        if profileID == nil || profileID == BrowserProfile.defaultID {
            return contentBlocker.effectiveShieldEnabled(
                globalEnabled: effectiveGlobal,
                forHost: candidateHost
            ) ? .standard : .off
        }
        return effectiveGlobal ? .standard : .off
    }

    public var currentShieldTier: SiteShieldTier {
        resolvedEffectiveShieldTier(forHost: currentBypassableHost, globalEnabled: isShieldEnabled)
    }

    private func resolvedEffectiveShield(
        forHost hostOverride: String? = nil,
        globalEnabled: Bool? = nil
    ) -> Bool {
        resolvedEffectiveShieldTier(forHost: hostOverride, globalEnabled: globalEnabled).isEnabled
    }

    private func resolvedPageZoom(forHost hostOverride: String? = nil) -> Double {
        let candidateHost = contentBlocker.normalizeSiteRuleHost(hostOverride) ?? activeNavigationHost
        if let candidateHost,
           let zoom = siteRuleProvider?(candidateHost)?.pageZoom {
            return SiteRuleRecord.clampedZoom(zoom)
        }
        return 1.0
    }

    private func hasCompiledRuleLists(_ blocker: CleanroomContentBlocker) -> Bool {
        !blocker.compiledNetworkLists.isEmpty
            || !blocker.compiledGenericCosmeticLists.isEmpty
            || !blocker.compiledSpecificCosmeticLists.isEmpty
            || blocker.compiledUserRuleList != nil
            || !blocker.compiledLists.isEmpty
    }

    private func attachFullRuleListBuckets(
        on controller: WKUserContentController,
        tier: CleanroomContentBlocker.CosmeticTier,
        blocker: CleanroomContentBlocker
    ) {
        let network = blocker.compiledNetworkLists
        let wantGeneric = (tier == .full || tier == .genericOnly)
        let wantSpecific = (tier == .full || tier == .specificOnly)
        let generic = wantGeneric ? blocker.compiledGenericCosmeticLists : []
        let specific = wantSpecific ? blocker.compiledSpecificCosmeticLists : []
        let userList = blocker.compiledUserRuleList

        if network.isEmpty && blocker.compiledGenericCosmeticLists.isEmpty
            && blocker.compiledSpecificCosmeticLists.isEmpty && userList == nil
            && !blocker.compiledLists.isEmpty {
            for list in blocker.compiledLists {
                controller.add(list)
            }
            attachedNetworkLists = blocker.compiledLists
            attachedGenericCosmeticLists = []
            attachedSpecificCosmeticLists = []
            attachedUserRuleList = nil
            return
        }

        for list in network { controller.add(list) }
        for list in generic { controller.add(list) }
        for list in specific { controller.add(list) }
        if let userList { controller.add(userList) }

        attachedNetworkLists = network
        attachedGenericCosmeticLists = generic
        attachedSpecificCosmeticLists = specific
        attachedUserRuleList = userList
    }

    private func clearTrackedRuleLists() {
        attachedNetworkLists = []
        attachedGenericCosmeticLists = []
        attachedSpecificCosmeticLists = []
        attachedUserRuleList = nil
        lastAttachedRuleListGeneration = nil
        lastAttachedUserRuleListGeneration = nil
        lastAppliedCosmeticTier = nil
    }

    /// Keyed strictly on effective injected script inputs (NOT raw hostname or cosmetic tier) so routine
    /// cross-site navigations and surgical `$generichide`/`$elemhide` transitions skip `removeAllUserScripts()`
    /// and retain JavaScriptCore's compiled bytecode cache across navigations.
    private func computeScriptSignature(forHost host: String?, shieldEnabled: Bool) -> String {
        let blocker = contentBlocker
        let siteHost = blocker.normalizeSiteRuleHost(host)
        let ruleHost = blocker.normalizeRuleMatchHost(host)
        let effective = resolvedEffectiveShield(forHost: siteHost, globalEnabled: shieldEnabled)
        let ua = resolvedUserAgentProfile(global: effectiveProfileUserAgent, forHost: siteHost).rawValue
        let autoDark = resolvedAutoDarkMode(global: CleanroomBrowserStore.persistedAutoWebPageDarkMode, forHost: siteHost)
        let dark = DarkReaderEngine.shared
        let darkBehavior = dark.modeBehavior
        let darkPreset = dark.themePreset
        let needsDarkDetector: Bool = {
            guard autoDark, let siteHost, !siteHost.isEmpty else { return false }
            if (profileID == nil || profileID == BrowserProfile.defaultID) && dark.isHostBypassed(siteHost) { return false }
            return !darkPreset.isDarkScheme || !dark.isKnownNativeDarkHostIfCached(siteHost)
        }()
        let darkKey = needsDarkDetector ? "1:\(darkBehavior.rawValue):\(darkPreset.rawValue)" : "0"
        let activeSeed = effectiveFingerprintSeed ?? ""
        let maskScreen = FingerprintShieldEngine.shared.maskFoldableScreen ? "1" : "0"
        let hasDefuser = (effective && blocker.hasEnabledAntiAdblockSubscription) ? "1" : "0"
        let cosmeticTier: CleanroomContentBlocker.CosmeticTier = effective
            ? blocker.cosmeticTier(forHost: ruleHost)
            : .none
        let scriptletKey = effective ? blocker.scriptletCacheKey(forHost: ruleHost, tier: cosmeticTier) : ""
        return "\(effective ? "1" : "0")|\(ua)|\(darkKey)|\(activeSeed)|\(maskScreen)|\(hasDefuser)|\(scriptletKey)"
    }

    private func recordAppliedBlockerState(forHost host: String?, shieldEnabled: Bool) {
        let blocker = contentBlocker
        let siteHost = blocker.normalizeSiteRuleHost(host)
        let ruleHost = blocker.normalizeRuleMatchHost(host)
        let shieldTier = resolvedEffectiveShieldTier(forHost: siteHost, globalEnabled: shieldEnabled)
        let effective = shieldTier.isEnabled
        lastInstalledScriptSignature = computeScriptSignature(forHost: ruleHost, shieldEnabled: shieldEnabled)
        lastAppliedEffectiveShield = effective
        lastAppliedShieldTier = shieldTier
        if effective && hasCompiledRuleLists(blocker) {
            let tier = blocker.cosmeticTier(forHost: ruleHost)
            lastAttachedRuleListGeneration = blocker.compiledListsGeneration
            lastAttachedUserRuleListGeneration = blocker.userRuleListGeneration
            lastAppliedCosmeticTier = tier
            attachedNetworkLists = blocker.compiledNetworkLists.isEmpty && blocker.compiledGenericCosmeticLists.isEmpty
                && blocker.compiledSpecificCosmeticLists.isEmpty && blocker.compiledUserRuleList == nil
                ? blocker.compiledLists
                : blocker.compiledNetworkLists
            attachedGenericCosmeticLists = (tier == .full || tier == .genericOnly) ? blocker.compiledGenericCosmeticLists : []
            attachedSpecificCosmeticLists = (tier == .full || tier == .specificOnly) ? blocker.compiledSpecificCosmeticLists : []
            attachedUserRuleList = blocker.compiledUserRuleList
        } else {
            clearTrackedRuleLists()
        }
    }

    /// Synchronizes user scripts and `WKContentRuleList` attachment independently before a main-frame
    /// navigation begins. Never re-IPCs network `WKContentRuleList` shards or tears down `WKUserScript`s
    /// unless effective inputs changed; `$generichide`/`$elemhide`/`$specifichide` transitions surgically
    /// add/remove ONLY the tiny cosmetic rule lists.
    internal func syncContentBlockerForHostNavigation(_ targetHost: String?) {
        guard let wv = backingWebView else { return }
        let blocker = contentBlocker
        let siteHost = blocker.normalizeSiteRuleHost(targetHost)
        let ruleHost = blocker.normalizeRuleMatchHost(targetHost)
        let shieldTier = resolvedEffectiveShieldTier(forHost: siteHost, globalEnabled: isShieldEnabled)
        let effective = shieldTier.isEnabled
        let targetTier: CleanroomContentBlocker.CosmeticTier = effective
            ? blocker.cosmeticTier(forHost: ruleHost)
            : .none
        let sig = computeScriptSignature(forHost: ruleHost, shieldEnabled: isShieldEnabled)

        let controller = wv.configuration.userContentController
        let scriptsNeedUpdate = (sig != lastInstalledScriptSignature)
        let effectiveDarkForHost = resolvedAutoDarkMode(
            global: CleanroomBrowserStore.persistedAutoWebPageDarkMode,
            forHost: siteHost
        )
        applyWebViewInterfaceStyle(on: wv, effectiveDarkEnabled: effectiveDarkForHost)
        lastAppliedShieldTier = shieldTier

        if scriptsNeedUpdate {
            lastInstalledScriptSignature = sig
            let activeSeed = effectiveFingerprintSeed
            let effectiveUA = resolvedUserAgentProfile(
                global: effectiveProfileUserAgent,
                forHost: siteHost
            )

            blocker.installUserScripts(
                on: controller,
                shieldEnabled: effective,
                forHost: ruleHost,
                includeFingerprintShield: activeSeed != nil,
                fingerprintSeedOverride: activeSeed,
                userAgentProfileOverride: effectiveUA,
                autoWebPageDarkModeOverride: effectiveDarkForHost,
                cosmeticTierOverride: effective ? targetTier : nil
            )
        } else {
            blocker.pruneSubframeScriptletsIfMainHostChanged(to: ruleHost, on: controller)
        }

        if !effective {
            if lastAppliedEffectiveShield != false || !attachedNetworkLists.isEmpty
                || !attachedGenericCosmeticLists.isEmpty || !attachedSpecificCosmeticLists.isEmpty
                || attachedUserRuleList != nil {
                controller.removeAllContentRuleLists()
            }
            lastAppliedEffectiveShield = false
            clearTrackedRuleLists()
            blocker.noteControllerRuleListState(controller, enabled: false, generation: nil, tier: nil)
            return
        }

        let listsAvailable = hasCompiledRuleLists(blocker)
        if !listsAvailable {
            if lastAppliedEffectiveShield != true || !attachedNetworkLists.isEmpty
                || !attachedGenericCosmeticLists.isEmpty || !attachedSpecificCosmeticLists.isEmpty
                || attachedUserRuleList != nil {
                controller.removeAllContentRuleLists()
            }
            lastAppliedEffectiveShield = true
            clearTrackedRuleLists()
            blocker.noteControllerRuleListState(controller, enabled: false, generation: nil, tier: nil)
            Task { @MainActor [weak self] in
                guard let self, self.backingWebView === wv else { return }
                let restored = await self.contentBlocker.fastRestoreCachedListsIfAvailable()
                guard self.backingWebView === wv, (!restored.isEmpty || self.hasCompiledRuleLists(self.contentBlocker)) else { return }
                self.syncContentBlockerForHostNavigation(self.activeRuleMatchHost)
            }
            return
        }

        let needsFullRuleListAttach = (lastAppliedEffectiveShield != true)
            || (lastAttachedRuleListGeneration != blocker.compiledListsGeneration)

        if needsFullRuleListAttach {
            lastAppliedEffectiveShield = true
            controller.removeAllContentRuleLists()
            attachFullRuleListBuckets(on: controller, tier: targetTier, blocker: blocker)
            lastAttachedRuleListGeneration = blocker.compiledListsGeneration
            lastAttachedUserRuleListGeneration = blocker.userRuleListGeneration
            lastAppliedCosmeticTier = targetTier
            blocker.noteControllerRuleListState(
                controller,
                enabled: true,
                generation: blocker.compiledListsGeneration,
                tier: targetTier
            )
            return
        }

        // Fast surgical cosmetic / user-rule delta swap: leave `compiledNetworkLists` & `WKUserScript`s untouched.
        var didMutateRuleLists = false
        if lastAttachedUserRuleListGeneration != blocker.userRuleListGeneration
            || attachedUserRuleList !== blocker.compiledUserRuleList {
            if let oldUser = attachedUserRuleList {
                controller.remove(oldUser)
            }
            if let newUser = blocker.compiledUserRuleList {
                controller.add(newUser)
            }
            attachedUserRuleList = blocker.compiledUserRuleList
            lastAttachedUserRuleListGeneration = blocker.userRuleListGeneration
            didMutateRuleLists = true
        }

        if targetTier != lastAppliedCosmeticTier {
            let wantGeneric = (targetTier == .full || targetTier == .genericOnly)
            let wantSpecific = (targetTier == .full || targetTier == .specificOnly)

            if wantGeneric && attachedGenericCosmeticLists.isEmpty && !blocker.compiledGenericCosmeticLists.isEmpty {
                for list in blocker.compiledGenericCosmeticLists {
                    controller.add(list)
                }
                attachedGenericCosmeticLists = blocker.compiledGenericCosmeticLists
            } else if !wantGeneric && !attachedGenericCosmeticLists.isEmpty {
                for list in attachedGenericCosmeticLists {
                    controller.remove(list)
                }
                attachedGenericCosmeticLists = []
            }

            if wantSpecific && attachedSpecificCosmeticLists.isEmpty && !blocker.compiledSpecificCosmeticLists.isEmpty {
                for list in blocker.compiledSpecificCosmeticLists {
                    controller.add(list)
                }
                attachedSpecificCosmeticLists = blocker.compiledSpecificCosmeticLists
            } else if !wantSpecific && !attachedSpecificCosmeticLists.isEmpty {
                for list in attachedSpecificCosmeticLists {
                    controller.remove(list)
                }
                attachedSpecificCosmeticLists = []
            }

            lastAppliedCosmeticTier = targetTier
            didMutateRuleLists = true
        }

        if didMutateRuleLists {
            blocker.noteControllerRuleListState(
                controller,
                enabled: true,
                generation: blocker.compiledListsGeneration,
                tier: targetTier
            )
        }
    }

    private static func documentKey(for url: URL?) -> String? {
        guard let url, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        comps.fragment = nil
        return comps.string ?? url.absoluteString
    }

    // MARK: - Shield, User-Agent & Appearance Controls

    public func setShieldEnabled(_ enabled: Bool) {
        guard isShieldEnabled != enabled else { return }
        isShieldEnabled = enabled
        guard let wv = backingWebView else { return }
        let siteHost = activeNavigationHost
        let ruleHost = activeRuleMatchHost ?? siteHost
        let effectiveShield = resolvedEffectiveShield(forHost: siteHost, globalEnabled: enabled)
        let controller = wv.configuration.userContentController
        recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: enabled)
        shieldApplyToken &+= 1
        let token = shieldApplyToken
        let startNavGen = navigationGeneration
        Task { @MainActor [weak self] in
            guard let self, self.shieldApplyToken == token, self.backingWebView === wv else { return }
            await self.contentBlocker.apply(enabled: effectiveShield, to: controller, forHost: ruleHost)
            guard self.shieldApplyToken == token, self.backingWebView === wv else {
                if self.backingWebView === wv {
                    self.lastAppliedEffectiveShield = nil
                    self.lastInstalledScriptSignature = nil
                    self.syncContentBlockerForHostNavigation(self.activeRuleMatchHost)
                }
                return
            }
            self.recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: self.isShieldEnabled)
            if self.navigationGeneration == startNavGen {
                wv.reload()
            }
        }
    }

    /// Re-evaluates per-site shield rules (`WKContentRuleList` + host scriptlets) for the current host
    /// and reloads when the effective on/off shield decision changed (switching Standard <-> Aggressive
    /// takes effect immediately without forcing a page reload).
    public func syncShieldRulesForCurrentHost(reloadIfChanged: Bool = true) {
        guard let wv = backingWebView else { return }
        let siteHost = activeNavigationHost
        let ruleHost = activeRuleMatchHost ?? siteHost
        let nextTier = resolvedEffectiveShieldTier(forHost: siteHost, globalEnabled: isShieldEnabled)
        let effectiveShield = nextTier.isEnabled
        let enabledChanged = (lastAppliedEffectiveShield != effectiveShield)
        lastAppliedShieldTier = nextTier
        guard enabledChanged else { return }
        let controller = wv.configuration.userContentController
        recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: isShieldEnabled)
        shieldApplyToken &+= 1
        let token = shieldApplyToken
        let startNavGen = navigationGeneration
        Task { @MainActor [weak self] in
            guard let self, self.shieldApplyToken == token, self.backingWebView === wv else { return }
            await self.contentBlocker.apply(enabled: effectiveShield, to: controller, forHost: ruleHost)
            guard self.shieldApplyToken == token, self.backingWebView === wv else {
                if self.backingWebView === wv {
                    self.lastAppliedEffectiveShield = nil
                    self.lastInstalledScriptSignature = nil
                    self.syncContentBlockerForHostNavigation(self.activeRuleMatchHost)
                }
                return
            }
            self.recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: self.isShieldEnabled)
            if reloadIfChanged,
               self.navigationGeneration == startNavGen,
               !self.currentURLString.isEmpty,
               self.deferredRestoreURLString == nil {
                wv.reload()
            }
        }
    }

    /// Synchronizes `WKWebView.customUserAgent` after a fingerprint seed rotation or shield toggle
    /// so HTTP/Worker `User-Agent` headers stay paired with the injected JS persona.
    public func refreshCustomUserAgentForActivePersona() {
        guard let wv = backingWebView else { return }
        let effectiveProfile = resolvedUserAgentProfile(global: effectiveProfileUserAgent)
        if let activeSeed = effectiveFingerprintSeed {
            wv.customUserAgent = FingerprintShieldEngine.persona(forSeed: activeSeed, profile: effectiveProfile).userAgent
        } else {
            wv.customUserAgent = effectiveProfile.userAgentString
        }
    }

    public func toggleShield() {
        setShieldEnabled(!isShieldEnabled)
    }

    public func applyPageZoom(_ zoom: Double) {
        let clamped = SiteRuleRecord.clampedZoom(zoom)
        pageZoom = clamped
        backingWebView?.pageZoom = CGFloat(clamped)
    }

    public func markNeedsSettingsSyncOnActivate() {
        needsSettingsSyncOnActivate = true
    }

    public func syncDeferredSettingsIfNeeded(
        userAgentProfile: BrowserUserAgentProfile,
        autoWebPageDarkMode: Bool
    ) {
        guard needsSettingsSyncOnActivate else { return }
        needsSettingsSyncOnActivate = false
        // Dormant or hibernated tabs will pick up the latest settings automatically in `ensureWebView()`.
        guard backingWebView != nil else { return }

        let effectiveUA = resolvedUserAgentProfile(global: userAgentProfile)
        let effectiveDark = resolvedAutoDarkMode(global: autoWebPageDarkMode)
        let effectiveZoom = resolvedPageZoom()
        if abs(pageZoom - effectiveZoom) > 0.001 {
            applyPageZoom(effectiveZoom)
        }

        let effectiveShield = resolvedEffectiveShield(forHost: activeNavigationHost, globalEnabled: isShieldEnabled)
        let shieldChanged = (lastAppliedEffectiveShield != effectiveShield)

        // Compare against `lastAppliedUserAgentProfile` instead of raw `webView.customUserAgent`
        // so Fingerprint Shield persona UAs never trigger spurious `reloadFromOrigin()` on tab switches.
        let uaChanged = (lastAppliedUserAgentProfile != effectiveUA)
        let desiredDarkKey = Self.darkConfigKey(effectiveEnabled: effectiveDark)
        if shieldChanged {
            if uaChanged {
                applyUserAgentProfile(effectiveUA, reloadIfLoaded: false)
                lastAppliedAutoDarkMode = effectiveDark
                lastAppliedDarkConfigKey = desiredDarkKey
            } else if lastAppliedAutoDarkMode != effectiveDark || lastAppliedDarkConfigKey != desiredDarkKey {
                applyAutoWebPageDarkMode(effectiveDark)
            }
            syncShieldRulesForCurrentHost(reloadIfChanged: true)
        } else if uaChanged {
            applyUserAgentProfile(effectiveUA, reloadIfLoaded: true)
            lastAppliedAutoDarkMode = effectiveDark
            lastAppliedDarkConfigKey = desiredDarkKey
        } else if lastAppliedAutoDarkMode != effectiveDark || lastAppliedDarkConfigKey != desiredDarkKey {
            applyAutoWebPageDarkMode(effectiveDark)
        }
    }

    private static func darkConfigKey(effectiveEnabled: Bool) -> String {
        let dark = DarkReaderEngine.shared
        return "\(effectiveEnabled ? "1" : "0")|\(dark.modeBehavior.rawValue)|\(dark.themePreset.rawValue)"
    }

    public func applyUserAgentProfile(_ profile: BrowserUserAgentProfile, reloadIfLoaded: Bool = true) {
        let effectiveProfile = resolvedUserAgentProfile(global: profile)
        lastAppliedUserAgentProfile = effectiveProfile
        guard let wv = backingWebView else { return }

        wv.configuration.defaultWebpagePreferences.preferredContentMode = effectiveProfile.preferredContentMode
        let activeSeed = effectiveFingerprintSeed
        if let activeSeed {
            wv.customUserAgent = FingerprintShieldEngine.persona(forSeed: activeSeed, profile: effectiveProfile).userAgent
        } else {
            wv.customUserAgent = effectiveProfile.userAgentString
        }
        let siteHost = activeNavigationHost
        let ruleHost = activeRuleMatchHost ?? siteHost
        let effectiveShield = resolvedEffectiveShield(forHost: siteHost, globalEnabled: isShieldEnabled)
        recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: isShieldEnabled)
        contentBlocker.installUserScripts(
            on: wv.configuration.userContentController,
            shieldEnabled: effectiveShield,
            forHost: ruleHost,
            includeFingerprintShield: activeSeed != nil,
            fingerprintSeedOverride: activeSeed,
            userAgentProfileOverride: effectiveProfile
        )
        if reloadIfLoaded, !currentURLString.isEmpty, deferredRestoreURLString == nil {
            wv.reloadFromOrigin()
        }
    }

    /// Pure policy keeping `WKWebView`'s CSS `prefers-color-scheme` strictly decoupled from
    /// Dysprosium's window-level `App Appearance`:
    /// - `Web Dark Mode = On` (and not site-bypassed) forces `.dark` for dark themes or `.light` for `Paper`.
    /// - `Web Dark Mode = Auto`, `Off`, or site-bypassed NEVER inherits `App Appearance` (`.light`/`.dark`)
    ///   from `UIWindow.overrideUserInterfaceStyle`: when `App Appearance` is `.system`, `.unspecified` tracks
    ///   the OS directly; when `App Appearance` overrides the window, `WKWebView` is explicitly pinned to the
    ///   genuine OS system appearance (`systemInterfaceStyle`) so webpages follow OS Dark/Light Mode alone.
    public static func resolvedWebViewInterfaceStyle(
        effectiveDarkEnabled: Bool,
        modeBehavior: DarkReaderEngine.WebDarkModeBehavior,
        presetIsDarkScheme: Bool,
        appAppearance: DysprosiumAppAppearance,
        systemInterfaceStyle: UIUserInterfaceStyle
    ) -> UIUserInterfaceStyle {
        if effectiveDarkEnabled, modeBehavior == .on {
            return presetIsDarkScheme ? .dark : .light
        }
        if appAppearance == .system {
            return .unspecified
        }
        return systemInterfaceStyle == .dark ? .dark : .light
    }

    /// Re-synchronizes `WKWebView.overrideUserInterfaceStyle` whenever `App Appearance` or the
    /// OS system appearance changes while this tab holds a live `WKWebView`.
    public func syncWebViewInterfaceStyle() {
        guard let wv = backingWebView else { return }
        let effectiveEnabled = resolvedAutoDarkMode(global: CleanroomBrowserStore.persistedAutoWebPageDarkMode)
        applyWebViewInterfaceStyle(on: wv, effectiveDarkEnabled: effectiveEnabled)
    }

    private func applyWebViewInterfaceStyle(on wv: WKWebView, effectiveDarkEnabled: Bool) {
        let dark = DarkReaderEngine.shared
        let appearanceStore = DysprosiumAppAppearanceStore.shared
        let desiredStyle = Self.resolvedWebViewInterfaceStyle(
            effectiveDarkEnabled: effectiveDarkEnabled,
            modeBehavior: dark.modeBehavior,
            presetIsDarkScheme: dark.themePreset.isDarkScheme,
            appAppearance: appearanceStore.selection,
            systemInterfaceStyle: appearanceStore.systemUserInterfaceStyle(for: wv.window?.windowScene)
        )
        if wv.overrideUserInterfaceStyle != desiredStyle {
            wv.overrideUserInterfaceStyle = desiredStyle
        }
    }

    public func applyAutoWebPageDarkMode(_ enabled: Bool) {
        let effectiveEnabled = resolvedAutoDarkMode(global: enabled)
        lastAppliedAutoDarkMode = effectiveEnabled
        lastAppliedDarkConfigKey = Self.darkConfigKey(effectiveEnabled: effectiveEnabled)
        guard let wv = backingWebView else { return }
        applyWebViewInterfaceStyle(on: wv, effectiveDarkEnabled: effectiveEnabled)

        let host = activeNavigationHost
        let ruleHost = activeRuleMatchHost ?? host
        let effectiveShield = resolvedEffectiveShield(forHost: host, globalEnabled: isShieldEnabled)
        recordAppliedBlockerState(forHost: ruleHost, shieldEnabled: isShieldEnabled)
        let activeSeed = effectiveFingerprintSeed
        contentBlocker.installUserScripts(
            on: wv.configuration.userContentController,
            shieldEnabled: effectiveShield,
            forHost: ruleHost,
            includeFingerprintShield: activeSeed != nil,
            fingerprintSeedOverride: activeSeed,
            autoWebPageDarkModeOverride: effectiveEnabled
        )
        guard deferredRestoreURLString == nil, !currentURLString.isEmpty else { return }

        let dark = DarkReaderEngine.shared
        let behavior = dark.modeBehavior
        let preset = dark.themePreset
        let updateScript = dark.makeLiveConfigUpdateScript(
            forHost: host,
            enabled: effectiveEnabled,
            behavior: behavior,
            preset: preset
        )
        wv.evaluateJavaScript(updateScript) { [weak self] result, _ in
            Task { @MainActor [weak self] in
                guard let self, let liveWV = self.backingWebView, liveWV === wv else { return }
                if effectiveEnabled,
                   (result as? String) == "missing",
                   (!preset.isDarkScheme || !DarkReaderEngine.shared.isKnownNativeDarkHost(host)) {
                    // Inject the lightweight detector directly onto the already-loaded DOM (zero page reload).
                    if let detectorJS = DarkReaderEngine.shared.makeDetectorUserScriptSource(
                        forHost: host,
                        enabled: true,
                        behavior: behavior,
                        preset: preset
                    ) {
                        _ = try? await liveWV.evaluateJavaScript(detectorJS)
                    } else {
                        liveWV.reload()
                    }
                } else {
                    self.syncPageCanvasColor(from: liveWV)
                }
            }
        }
    }

    public func setMediaPlaybackSuspended(_ suspended: Bool) {
        backingWebView?.setAllMediaPlaybackSuspended(suspended)
        if suspended, lastKnownMediaPlaybackState == .playing {
            lastKnownMediaPlaybackState = .suspended
        }
    }

    /// Clears in-memory `sessionStorage` and `localStorage` on this tab if its `WKWebView` is currently live.
    public func clearLiveWebStorageIfLoaded() async {
        guard let wv = backingWebView else { return }
        _ = try? await wv.evaluateJavaScript(
            "try { sessionStorage.clear(); localStorage.clear(); } catch (_) {}"
        )
    }

    /// Returns true if this tab's current host matches any normalized domain in `normalizedDomains`.
    public func matchesDomainSet(_ normalizedDomains: Set<String>) -> Bool {
        guard let host = activeNavigationHost, !host.isEmpty else { return false }
        let cleanHost = LiveContainerEnvironment.HostNormalizer.normalize(host)
        return normalizedDomains.contains { target in
            cleanHost == target || cleanHost.hasSuffix(".\(target)") || target.hasSuffix(".\(cleanHost)")
        }
    }

    // MARK: - Tab Lifecycle, Hibernation & Navigation

    /// Stages a persisted or deferred background tab URL (and optional serialized `interactionState`)
    /// without allocating a `WKWebView` or spawning network/JS work until activated (`hydrateDeferredURLIfNeeded`).
    public func stageDeferredRestore(
        urlString: String,
        title: String,
        interactionStateData: Data? = nil
    ) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        currentURLString = trimmed
        if !title.isEmpty {
            pageTitle = title
        }
        deferredRestoreURLString = trimmed
        if let data = interactionStateData, !data.isEmpty {
            savedInteractionState = data
        }
    }

    /// Loads the deferred URL on first tab activation (true Lazy Tab Hydration) or restores a hibernated tab
    /// from its captured `interactionState` (falling back cleanly to URL load if `interactionState` is empty/stale).
    public func hydrateDeferredURLIfNeeded() {
        // Never overwrite an active native PDF tab with an underlying webpage reload.
        guard activePDF == nil else { return }
        resolveLazyInteractionStateIfNeeded()
        let hadSavedState = (savedInteractionState != nil)
        let pendingURL = deferredRestoreURLString
        if hadSavedState {
            deferredRestoreURLString = nil
            let wv = ensureWebView()
            if !isPendingAsyncInteractionStateRestore && wv.backForwardList.currentItem == nil && !wv.isLoading {
                let fallback = pendingURL ?? currentURLString
                if !fallback.isEmpty {
                    load(urlString: fallback, clearPreviousStreams: true)
                }
            }
            return
        }
        if let pendingURL {
            deferredRestoreURLString = nil
            load(urlString: pendingURL, clearPreviousStreams: true)
            return
        }
        if isHibernated {
            let wv = ensureWebView()
            if !isPendingAsyncInteractionStateRestore && wv.backForwardList.currentItem == nil && !wv.isLoading && !currentURLString.isEmpty {
                load(urlString: currentURLString, clearPreviousStreams: true)
            }
        }
    }

    /// Captures `WKWebView.interactionState`, detaches all delegates/KVO/script handlers cleanly,
    /// and releases the `WKWebView` to reclaim its `WebContent` process RAM.
    /// Restores seamlessly when `ensureWebView()` / `hydrateDeferredURLIfNeeded()` is called on re-activation.
    public func hibernateWebView() {
        cancelPendingDialogsAndChallenges()
        cancelElementPicker()
        lastBlockedPopupURL = nil
        guard let wv = backingWebView else { return }
        // Sniffed candidates, cached manifests, and frame handles belong to the live document; a woken tab
        // reloads and re-sniffs, so drop them instead of pinning per-tab media state while asleep.
        mediaCapture.clear()
        if activePDF != nil {
            // Reclaim any invisible underlying WebView behind a PDF tab without marking the PDF tab hibernated
            // or scheduling a webpage reload that would dismiss the open PDF on return.
            detachWebViewResources(wv)
            isHibernated = false
            return
        }
        let liveURLString = wv.url?.absoluteString ?? ""
        if !liveURLString.isEmpty {
            currentURLString = liveURLString
        }
        if let liveTitle = wv.title, !liveTitle.isEmpty {
            pageTitle = liveTitle
        }
        canGoBack = wv.canGoBack
        canGoForward = wv.canGoForward
        if !currentURLString.isEmpty {
            if !liveURLString.isEmpty {
                // Bound RAM held per hibernated tab: oversized back/forward stacks (beyond what SQLite would
                // persist anyway) fall back to a clean URL reload on wake instead of pinning megabytes.
                let liveState = wv.interactionState
                if ((liveState as? Data)?.count ?? 0) <= Self.maxRetainedInteractionStateBytes {
                    savedInteractionState = liveState
                } else {
                    savedInteractionState = nil
                    deferredRestoreURLString = currentURLString
                }
            } else {
                // Provisional load had not committed a document yet; fall back to clean deferred URL load on wake.
                savedInteractionState = nil
                deferredRestoreURLString = currentURLString
            }
        }
        detachWebViewResources(wv)
        isHibernated = !currentURLString.isEmpty
    }

    /// Releases cached preview bitmap under iOS memory pressure for inactive tabs.
    public func purgePreviewSnapshotForMemoryRelief() {
        previewSnapshot = nil
    }

    public func teardown() {
        cancelPendingDialogsAndChallenges()
        cancelActiveInlinePDFDownload()
        dismissActivePDF(restoreUnderlyingWebMetadata: false)
        cancelActiveWKDownloads()
        pdfBackStack.removeAll()
        pdfForwardStack.removeAll()
        pdfReturnAfterWebBackEntry = nil
        mediaCapture.clear()
        savedInteractionState = nil
        deferredRestoreURLString = nil
        previewSnapshot = nil
        lastLoadError = nil
        lastBlockedPopupURL = nil
        lastClickGestureAudit = nil
        cancelElementPicker()
        pageShieldStats = PageShieldStats()
        clearPopupQuarantine()
        pendingExplicitLoadURL = nil
        recentSanitizedNavigation = nil
        approvedLANTrustCertHashes.removeAll()
        isHibernated = false
        isSecureConnection = false
        if let wv = backingWebView {
            detachWebViewResources(wv)
        }
        onOpenLinkInTab = nil
        onNavigationCommitted = nil
        onEnqueueBrowserDownload = nil
        onWKDownloadFinished = nil
        onWKDownloadFailed = nil
        onPDFSavedToVault = nil
        onShareURL = nil
        onCreateChildWebViewTab = nil
        onRequestCloseSelf = nil
        onWebContentProcessTerminated = nil
        onRotateProfileFingerprintSeed = nil
        onUpdateSiteRule = nil
        lastDeactivatedAt = nil
        lastWebContentCrashRecoveryAt = nil
        wasLoadedInBackgroundWithoutActivation = false
        lastKnownHasAudibleMedia = false
    }

    private func cancelPendingDialogsAndChallenges() {
        if let dialog = activeJSDialog {
            activeJSDialog = nil
            dialog.cancel()
        }
        if let challenge = activeAuthChallenge {
            activeAuthChallenge = nil
            challenge.cancel()
        }
    }

    private func cancelActiveWKDownloads() {
        inlinePDFProgressObservation?.invalidate()
        inlinePDFProgressObservation = nil
        pendingInlinePDFCapture = nil
        for (_, capture) in inlinePDFDownloads {
            if let dest = capture.destinationURL {
                try? FileManager.default.removeItem(at: dest)
            }
        }
        inlinePDFDownloads.removeAll()
        activeInlinePDFDownloadKey = nil
        isLoadingInlinePDF = false

        let downloads = Array(activeWKDownloads.values)
        activeWKDownloads.removeAll()
        wkDownloadDestinations.removeAll()
        hasActiveWKDownload = false
        for download in downloads {
            download.cancel(nil)
        }
    }

    private func detachWebViewResources(_ wv: WKWebView) {
        interactionStateRestoreGeneration &+= 1
        isPendingAsyncInteractionStateRestore = false
        cancelPendingDialogsAndChallenges()
        mediaCapture.detachWebView()
        wv.setAllMediaPlaybackSuspended(true)
        wv.stopLoading()
        wv.removeFromSuperview()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        loadingObservation = nil
        progressObservation = nil
        titleObservation = nil
        urlObservation = nil
        backObservation = nil
        forwardObservation = nil
        underPageColorObservation = nil
        themeColorObservation = nil
        secureContentObservation = nil
        let controller = wv.configuration.userContentController
        shieldApplyToken &+= 1
        controller.removeAllUserScripts()
        controller.removeAllContentRuleLists()
        contentBlocker.noteControllerRuleListState(controller, enabled: false, generation: nil, tier: nil)
        controller.removeScriptMessageHandler(forName: BrowserInjectedScripts.snifferMessageHandlerName)
        controller.removeScriptMessageHandler(forName: DarkReaderEngine.fetchMessageHandlerName, contentWorld: .page)
        controller.removeScriptMessageHandler(forName: BrowserInjectedScripts.clientBridgeMessageHandlerName, contentWorld: .defaultClient)
        #if targetEnvironment(macCatalyst)
        if let interaction = macContextMenuInteraction, let hostView = macContextMenuHostView {
            hostView.removeInteraction(interaction)
        }
        macContextMenuInteraction = nil
        macContextMenuHostView = nil
        macContextMenuBridge = nil
        macHoverContextHit = nil
        #endif
        backingWebView = nil
        hasLiveWebView = false
        isLoading = false
        isSecureConnection = false
        estimatedProgress = 0
        isCapturingSnapshot = false
        lastInstalledScriptSignature = nil
        lastAppliedEffectiveShield = nil
        lastAppliedShieldTier = nil
        clearTrackedRuleLists()
        lastClickGestureAudit = nil
        activeElementPickerMode = nil
        elementPickerState = nil
        clearPopupQuarantine()
        pendingExplicitLoadURL = nil
        recentSanitizedNavigation = nil
        lastAppliedUserAgentProfile = nil
        lastAppliedAutoDarkMode = nil
        lastAppliedDarkConfigKey = nil
        darkFetchInFlightCount = 0
        darkFetchNavigationCount = 0
        darkFetchSessionGeneration &+= 1
        lastKnownMediaPlaybackState = .none
        lastKnownHasAudibleMedia = false
        wasLoadedInBackgroundWithoutActivation = false
    }

    nonisolated private static let nonTLDFileExtensions: Set<String> = [
        "js", "ts", "jsx", "tsx", "mjs", "cjs",
        "py", "rb", "swift", "kt", "kts", "java", "scala",
        "c", "h", "cpp", "hpp", "cc", "cxx", "cs", "go", "php",
        "html", "htm", "css", "scss", "sass", "less",
        "json", "yaml", "yml", "toml", "xml", "plist", "ini", "env",
        "txt", "csv", "tsv", "log", "pdf", "doc", "docx", "rtf",
        "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "ico",
        "mp4", "m4v", "mov", "mkv", "webm", "avi", "mp3", "m4a", "wav", "flac", "aac", "ogg",
        "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "ipa", "apk", "exe", "dll", "dylib", "so"
    ]

    /// Pure, deterministic omnibox URL vs search resolver:
    /// - Supports explicit `http://`, `https://`, `about:`, `blob:` URLs
    /// - Supports `localhost`, `localhost:8080`, IPv4 (`127.0.0.1:3000`), and bracketed IPv6 (`[::1]:8080`) over `http://`
    /// - Avoids false-positive navigations like `"Node.js"`, `"index.html"`, `"1.5"`, or `"v2.0"`
    /// - Encodes search queries cleanly via `URLComponents` with strict `+`, `&`, `=`, `#` percent-encoding.
    nonisolated public static func resolveNavigationURL(
        from rawInput: String,
        searchEngine: BrowserSearchEngine = BrowserSearchEngine.persistedCurrent,
        customSearchTemplate: String? = nil
    ) -> URL? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Explicit web scheme (`http://`, `https://`, `about:`, `blob:`)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("about:") || lower.hasPrefix("blob:") {
            if let direct = URL(string: trimmed) {
                return direct
            }
            if let escaped = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
               let fallback = URL(string: escaped) {
                return fallback
            }
        }

        // 2. Any whitespace is always a search query.
        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return searchEngine.searchURL(for: trimmed, customTemplate: customSearchTemplate)
        }

        // Split host[:port] prefix from optional /path?query#fragment
        let authorityEnd = trimmed.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? trimmed.endIndex
        let authority = String(trimmed[..<authorityEnd])
        let hasPathOrQuery = authorityEnd != trimmed.endIndex

        // 3. Bracketed IPv6 literal (`[::1]` or `[::1]:8080`)
        if authority.hasPrefix("["), let closeBracket = authority.firstIndex(of: "]") {
            let afterBracket = authority.index(after: closeBracket)
            if afterBracket == authority.endIndex || authority[afterBracket] == ":" {
                if let url = URL(string: "http://\(trimmed)") {
                    return url
                }
            }
        }

        // Parse optional :port from authority
        let hostPart: String
        let hasValidPort: Bool
        if let colonIdx = authority.lastIndex(of: ":"),
           !authority[..<colonIdx].contains(":") {
            let portStr = String(authority[authority.index(after: colonIdx)...])
            if let port = Int(portStr), (1...65535).contains(port) {
                hostPart = String(authority[..<colonIdx])
                hasValidPort = true
            } else {
                // Invalid port -> treat as search
                return searchEngine.searchURL(for: trimmed, customTemplate: customSearchTemplate)
            }
        } else {
            hostPart = authority
            hasValidPort = false
        }

        let hostLower = hostPart.lowercased()

        // 4. `localhost` or `*.localhost`
        if hostLower == "localhost" || hostLower.hasSuffix(".localhost") {
            if let url = URL(string: "http://\(trimmed)") {
                return url
            }
        }

        // 5. IPv4 literal (`127.0.0.1`, `192.168.1.1:8080`)
        if isIPv4Address(hostLower) {
            if let url = URL(string: "http://\(trimmed)") {
                return url
            }
        }

        // 6. Domain name heuristic (must contain a dot, valid DNS labels, non-numeric TLD, not a code/file extension)
        if hostPart.contains("."),
           !hostPart.hasPrefix("."),
           !hostPart.hasSuffix("."),
           !hostPart.contains("..") {
            let labels = hostPart.split(separator: ".", omittingEmptySubsequences: false)
            if labels.count >= 2,
               labels.allSatisfy({ isValidHostnameLabel(String($0)) }),
               let tld = labels.last.map({ String($0).lowercased() }),
               tld.count >= 2,
               !tld.allSatisfy(\.isNumber) {
                // Guard against framework/filename false positives like "Node.js", "Next.js", "config.json", "index.html"
                let isLikelyFilename = !hasPathOrQuery
                    && !hasValidPort
                    && labels.count == 2
                    && nonTLDFileExtensions.contains(tld)
                // Also reject obvious uppercase filename.ext like "README.md" when no path/port is given
                let isUppercaseFilename = !hasPathOrQuery
                    && !hasValidPort
                    && labels.count == 2
                    && String(labels[0]) == String(labels[0]).uppercased()
                    && String(labels[0]).rangeOfCharacter(from: .letters) != nil
                    && tld == "md"
                if !isLikelyFilename && !isUppercaseFilename,
                   let url = URL(string: "https://\(trimmed)") {
                    return url
                }
            }
        }

        // 7. Default to configured search engine
        return searchEngine.searchURL(for: trimmed, customTemplate: customSearchTemplate)
    }

    nonisolated private static func isIPv4Address(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber),
                  let octet = Int(part), (0...255).contains(octet) else {
                return false
            }
        }
        return true
    }

    nonisolated private static func isValidHostnameLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.count <= 63,
              !label.hasPrefix("-"), !label.hasSuffix("-") else {
            return false
        }
        for scalar in label.unicodeScalars {
            let isASCIIAlnum = (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
            let isHyphen = scalar.value == 45
            let isNonASCII = scalar.value > 127 && CharacterSet.alphanumerics.contains(scalar)
            if !isASCIIAlnum && !isHyphen && !isNonASCII {
                return false
            }
        }
        return true
    }

    public func load(
        urlString: String,
        clearPreviousStreams: Bool = true,
        preservePDFReturnEntry: Bool = false
    ) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Support restoring durable local Vault `file://` PDFs directly into the native PDFKit reader.
        if trimmed.lowercased().hasPrefix("file://"),
           let fileURL = URL(string: trimmed),
           fileURL.isFileURL,
           fileURL.pathExtension.lowercased() == "pdf",
           FileManager.default.fileExists(atPath: fileURL.path) {
            openLocalPDF(fileURL: fileURL)
            return
        }

        cancelActiveInlinePDFDownload()
        dismissActivePDF(restoreUnderlyingWebMetadata: false)
        if !preservePDFReturnEntry {
            pdfBackStack.removeAll()
            pdfForwardStack.removeAll()
            pdfReturnAfterWebBackEntry = nil
        }

        deferredRestoreURLString = nil
        savedInteractionState = nil
        interactionStateRestoreGeneration &+= 1
        isPendingAsyncInteractionStateRestore = false
        isHibernated = false
        lastLoadError = nil
        lastBlockedPopupURL = nil

        let searchConfig = profileSearchProvider?()
        guard let url = Self.resolveNavigationURL(
            from: trimmed,
            searchEngine: searchConfig?.0 ?? BrowserSearchEngine.persistedCurrent,
            customSearchTemplate: searchConfig?.1
        ) else { return }
        let targetHost = url.host()
        let wv = ensureWebView(initialHost: targetHost)

        if clearPreviousStreams, url.absoluteString != currentURLString {
            mediaCapture.resetForMainFrameNavigation(to: url)
            resetPageShieldStats(forHost: url.host())
        } else {
            mediaCapture.stageYouTubeURLIfApplicable(url)
        }
        cancelElementPicker()
        lastCommittedDocumentKey = Self.documentKey(for: url)
        currentURLString = url.absoluteString

        // Apply per-site UA & zoom before initiating load
        let effectiveUA = resolvedUserAgentProfile(
            global: effectiveProfileUserAgent,
            forHost: targetHost
        )
        if lastAppliedUserAgentProfile != effectiveUA {
            applyUserAgentProfile(effectiveUA, reloadIfLoaded: false)
        }
        applyPageZoom(resolvedPageZoom(forHost: targetHost))
        syncContentBlockerForHostNavigation(targetHost)

        let blocker = contentBlocker
        let effectiveShield = resolvedEffectiveShield(
            forHost: targetHost,
            globalEnabled: isShieldEnabled
        )
        pendingExplicitLoadURL = url
        navigationGeneration &+= 1
        if let recent = recentSanitizedNavigation,
           recent.original != url.absoluteString,
           recent.sanitized != url.absoluteString {
            recentSanitizedNavigation = nil
        }
        isLoading = true
        // Fast synchronous load path whenever content-blocker bytecode is already warm (or shield is off):
        // starts DNS/TLS immediately with zero Task hop. On cold start, await ONLY the ~5–15 ms cached
        // bytecode mmap (never a multi-second recompile or 12-file staleness probe).
        if !effectiveShield || hasCompiledRuleLists(blocker) {
            wv.load(URLRequest(url: url))
            return
        }

        Task { @MainActor [weak self] in
            guard let self, let liveWV = self.backingWebView, liveWV === wv else { return }
            _ = await self.contentBlocker.fastRestoreCachedListsIfAvailable()
            guard self.backingWebView === liveWV else { return }
            self.syncContentBlockerForHostNavigation(targetHost)
            self.pendingExplicitLoadURL = url
            self.isLoading = true
            liveWV.load(URLRequest(url: url))
        }
    }

    // MARK: - Media Capture Forwarding Methods

    public func clearCandidates() {
        mediaCapture.clear()
    }

    public func clearSniffedMedia() {
        mediaCapture.clear()
    }

    public func enrichPendingCandidatesIfNeeded() async {
        await mediaCapture.enrichPendingCandidatesIfNeeded(
            fallbackReferer: currentURLString,
            pageTitle: pageTitle
        )
    }

    public func selectVariant(groupID: String, variantID: String) {
        mediaCapture.selectVariant(groupID: groupID, variantID: variantID)
    }

    public func toggleGroupSelection(groupID: String) {
        mediaCapture.toggleGroupSelection(groupID: groupID)
    }

    nonisolated static func classifyStreamFormat(url: URL, hint: String?) -> SniffedStreamCandidate.StreamFormat? {
        MediaURLClassifier.classifyStreamFormat(url: url, hint: hint)
    }

    public static func autoSniffFirstStream(
        webpageURL: URL,
        timeoutSeconds: Double = 15.0
    ) async -> SniffedStreamCandidate? {
        let session = CleanroomWebKitSession()
        defer { session.teardown() }

        session.load(urlString: webpageURL.absoluteString)

        let deadline = ContinuousClock.now + .milliseconds(Int(timeoutSeconds * 1000))
        var didNudgePlay = false
        var firstCandidateTime: ContinuousClock.Instant?

        while ContinuousClock.now < deadline, !Task.isCancelled {
            if !session.candidates.isEmpty {
                if firstCandidateTime == nil {
                    firstCandidateTime = ContinuousClock.now
                }
                if let firstHit = firstCandidateTime, ContinuousClock.now - firstHit >= .milliseconds(700) {
                    return session.candidates.first
                }
            }
            if !session.isLoading, !didNudgePlay {
                didNudgePlay = true
                _ = try? await session.liveWebViewIfLoaded?.evaluateJavaScript(BrowserInjectedScripts.headlessAutoPlayNudge)
            }
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return nil
            }
        }
        return Task.isCancelled ? nil : session.candidates.first
    }

    // MARK: - Script Message Dispatch

    private static func effectivePort(for scheme: String, explicitPort: Int?) -> Int? {
        if let explicitPort, explicitPort > 0 { return explicitPort }
        switch scheme {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }

    private static func normalizedOriginHost(_ rawHost: String?) -> String {
        guard var host = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else {
            return ""
        }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    private static func urlMatchesSecurityOrigin(_ url: URL, origin: WKSecurityOrigin) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              origin.protocol.lowercased() == scheme,
              let urlHost = url.host(percentEncoded: false) else {
            return false
        }
        let normURLHost = normalizedOriginHost(urlHost)
        let normOriginHost = normalizedOriginHost(origin.host)
        guard !normURLHost.isEmpty, normURLHost == normOriginHost else {
            return false
        }
        let urlPort = effectivePort(for: scheme, explicitPort: url.port)
        let originPort = effectivePort(for: scheme, explicitPort: origin.port)
        return urlPort != nil && urlPort == originPort
    }

    private static func originURL(from origin: WKSecurityOrigin) -> URL? {
        let scheme = origin.protocol.lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        let host = normalizedOriginHost(origin.host)
        guard !host.isEmpty else { return nil }
        let defaultPort = (scheme == "http") ? 80 : 443
        if host.contains(":") {
            // IPv6 literal: construct directly to avoid URLComponents host-bracket inconsistencies across OS versions.
            let portSuffix = (origin.port > 0 && origin.port != defaultPort) ? ":\(origin.port)" : ""
            return URL(string: "\(scheme)://[\(host)]\(portSuffix)")
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if origin.port > 0 && origin.port != defaultPort {
            components.port = origin.port
        }
        return components.url
    }

    private func isAutoDarkActiveAndAllowedForCurrentPage() -> Bool {
        let host = activeNavigationHost
        let enabled = resolvedAutoDarkMode(
            global: CleanroomBrowserStore.persistedAutoWebPageDarkMode,
            forHost: host
        )
        guard enabled else { return false }
        if let host,
           !host.isEmpty,
           siteRuleProvider?(host)?.darkMode != 1,
           (profileID == nil || profileID == BrowserProfile.defaultID),
           DarkReaderEngine.shared.isHostBypassed(host) {
            return false
        }
        return true
    }

    fileprivate struct DarkFetchPermit: Sendable {
        let allowed: Bool
        let status: Int
        let isPrivate: Bool
        let sessionGeneration: UInt64
    }

    fileprivate func beginDarkStylesheetFetch() -> DarkFetchPermit {
        guard isAutoDarkActiveAndAllowedForCurrentPage() else {
            return DarkFetchPermit(
                allowed: false,
                status: 403,
                isPrivate: isPrivate,
                sessionGeneration: darkFetchSessionGeneration
            )
        }
        guard darkFetchInFlightCount < Self.maxConcurrentDarkFetches,
              darkFetchNavigationCount < Self.maxDarkFetchesPerNavigation else {
            return DarkFetchPermit(
                allowed: false,
                status: 429,
                isPrivate: isPrivate,
                sessionGeneration: darkFetchSessionGeneration
            )
        }
        darkFetchInFlightCount += 1
        darkFetchNavigationCount += 1
        return DarkFetchPermit(
            allowed: true,
            status: 200,
            isPrivate: isPrivate,
            sessionGeneration: darkFetchSessionGeneration
        )
    }

    fileprivate func endDarkStylesheetFetch(sessionGeneration: UInt64) {
        guard sessionGeneration == darkFetchSessionGeneration else { return }
        darkFetchInFlightCount = max(0, darkFetchInFlightCount - 1)
    }

    fileprivate func handleInterceptedPayload(_ body: [String: Any], frameInfo: WKFrameInfo? = nil) {
        if let frameInfo {
            mediaCapture.registerFrameInfo(frameInfo, reportedOrigin: body["origin"] as? String)
        }

        let hint = body["hint"] as? String
        if hint == "spa-nav" {
            guard let frameInfo,
                  frameInfo.isMainFrame,
                  let navStr = body["url"] as? String,
                  let navURL = URL(string: navStr),
                  Self.urlMatchesSecurityOrigin(navURL, origin: frameInfo.securityOrigin) else {
                return
            }
            currentURLString = navURL.absoluteString
            if activeElementPickerMode != nil || elementPickerState != nil {
                cancelElementPicker()
            }
            mediaCapture.stageYouTubeURLIfApplicable(navURL)
            return
        }

        if hint == "open-tab" {
            guard let targetStr = body["url"] as? String,
                  let targetURL = URL(string: targetStr),
                  let scheme = targetURL.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https") else {
                return
            }
            if let last = lastOpenTabTimestamp, ContinuousClock.now - last < .milliseconds(350) {
                return
            }
            let frameRequestURL: URL? = {
                guard let url = frameInfo?.request.url,
                      let refScheme = url.scheme?.lowercased(),
                      (refScheme == "http" || refScheme == "https") else {
                    return nil
                }
                return url
            }()
            let refURL: URL? = frameRequestURL
                ?? frameInfo.flatMap { Self.originURL(from: $0.securityOrigin) }
                ?? (frameInfo?.isMainFrame == true ? backingWebView?.url : nil)
            let effectiveShield = resolvedEffectiveShield(
                forHost: activeNavigationHost,
                globalEnabled: isShieldEnabled
            )
            let isSameSite = Self.sharesBaseDomain(targetURL, with: refURL)
            let isSubframe = (frameInfo?.isMainFrame == false)
            if effectiveShield {
                let popupDecision = contentBlocker.evaluatePopup(
                    targetURL: targetURL,
                    sourceURL: refURL,
                    isThirdParty: !isSameSite
                )
                if popupDecision == .block {
                    recordBlockedPopup(url: targetURL, showBanner: false)
                    return
                }
                if isSubframe || !isSameSite {
                    guard let audit = freshClickGestureAudit(),
                          audit.isTrusted,
                          !audit.isInvisibleOverlay else {
                        recordBlockedPopup(url: targetURL, showBanner: true)
                        return
                    }
                }
                if popupDecision == .allow {
                    lastOpenTabTimestamp = .now
                    if isSubframe || !isSameSite {
                        lastClickGestureAudit = nil
                    }
                    if let onOpenLinkInTab {
                        onOpenLinkInTab(targetURL, isPrivate, true)
                    } else {
                        load(urlString: targetURL.absoluteString)
                    }
                    return
                }
            }
            if !effectiveShield || isSameSite {
                lastOpenTabTimestamp = .now
                if effectiveShield && (isSubframe || !isSameSite) {
                    lastClickGestureAudit = nil
                }
                // Do not eagerly snapshot on link taps; previews are captured lazily on tab deactivation or tab switcher open.
                if let onOpenLinkInTab {
                    onOpenLinkInTab(targetURL, isPrivate, true)
                } else {
                    load(urlString: targetURL.absoluteString)
                }
            } else {
                recordBlockedPopup(url: targetURL, showBanner: true)
            }
            return
        }

        if (body["kind"] as? String) == "dark-activate" {
            guard isAutoDarkActiveAndAllowedForCurrentPage() else { return }
            let targetHost = frameInfo?.request.url?.host ?? activeNavigationHost
            let expectedTopHost = activeNavigationHost
            let targetFrame = frameInfo
            Task.detached(priority: .userInitiated) { [weak self] in
                let bootstrapJS = DarkReaderEngine.shared.staticRuntimeBootstrapScript
                guard !bootstrapJS.isEmpty else { return }
                let applyJS = DarkReaderEngine.shared.makeApplyDarkThemeScript(forHost: targetHost)
                await MainActor.run {
                    guard let self,
                          let liveWV = self.backingWebView,
                          self.activeNavigationHost == expectedTopHost,
                          self.isAutoDarkActiveAndAllowedForCurrentPage() else {
                        return
                    }
                    if let targetFrame {
                        liveWV.evaluateJavaScript(bootstrapJS, in: targetFrame, in: .page, completionHandler: nil)
                        liveWV.evaluateJavaScript(applyJS, in: targetFrame, in: .page, completionHandler: nil)
                    } else {
                        liveWV.evaluateJavaScript(bootstrapJS, completionHandler: nil)
                        liveWV.evaluateJavaScript(applyJS, completionHandler: nil)
                    }
                }
            }
            return
        }

        if (body["kind"] as? String) == "dark-state" {
            guard let liveWV = backingWebView else { return }
            let active = (body["active"] as? Bool) ?? false
            if active {
                isSyntheticDarkActive = true
                let canvas = DarkReaderEngine.shared.themePreset.canvasUIColor
                liveWV.underPageBackgroundColor = canvas
                liveWV.scrollView.backgroundColor = canvas
                if pageCanvasColor != canvas {
                    pageCanvasColor = canvas
                }
            } else if isSyntheticDarkActive {
                isSyntheticDarkActive = false
                liveWV.underPageBackgroundColor = nil
                liveWV.scrollView.backgroundColor = .systemBackground
                syncPageCanvasColor(from: liveWV)
            }
            return
        }

        mediaCapture.ingestSniffedCandidate(
            payload: body,
            pageTitle: pageTitle,
            currentURLString: currentURLString,
            frameInfo: frameInfo
        )
    }
}

extension CleanroomWebKitSession: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        lastLoadError = nil
        if isPasswordFieldFocused {
            isPasswordFieldFocused = false
        }
        if !matchingSavedPasswords.isEmpty {
            matchingSavedPasswords = []
        }
        #if targetEnvironment(macCatalyst)
        macHoverContextHit = nil
        #endif
        if activePDF == nil {
            updateSecureConnectionState(for: webView)
        }
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        lastLoadError = nil
        lastBlockedPopupURL = nil
        if activePDF != nil {
            dismissActivePDF(restoreUnderlyingWebMetadata: false)
        }
        if activeElementPickerMode != nil || elementPickerState != nil {
            cancelElementPicker()
        }
        updateSecureConnectionState(for: webView)

        guard let committedURL = webView.url else { return }
        let committedDocKey = Self.documentKey(for: committedURL)
        if let lastKey = lastCommittedDocumentKey, lastKey != committedDocKey {
            mediaCapture.resetForMainFrameNavigation(to: committedURL)
            resetPageShieldStats(forHost: committedURL.host())
        } else if pageShieldStats == PageShieldStats() {
            resetPageShieldStats(forHost: committedURL.host())
        }
        lastCommittedDocumentKey = committedDocKey
        darkFetchNavigationCount = 0

        if let offer = pendingPasswordSaveOffer {
            let newHost = PasswordVaultUtilities.normalizedHost(from: committedURL.absoluteString)
            if newHost != offer.siteHost {
                pendingPasswordSaveOffer = nil
            }
        }

        pendingExplicitLoadURL = nil
        lastClickGestureAudit = nil
        let rawCommittedHost = committedURL.host()
        let committedSiteHost = contentBlocker.normalizeSiteRuleHost(rawCommittedHost)
        let effectiveZoom = resolvedPageZoom(forHost: committedSiteHost)
        if abs(Double(webView.pageZoom) - effectiveZoom) > 0.001 || abs(pageZoom - effectiveZoom) > 0.001 {
            pageZoom = effectiveZoom
            webView.pageZoom = CGFloat(effectiveZoom)
        }

        syncContentBlockerForHostNavigation(rawCommittedHost)
        syncEffectiveNavigationState()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !isLoadingInlinePDF {
            isLoading = false
        }
        lastLoadError = nil
        guard activePDF == nil else {
            syncEffectiveNavigationState()
            return
        }
        if let url = webView.url, PasswordVaultUtilities.isSecureCredentialOrigin(url) {
            refreshMatchingSavedPasswords(for: url)
        } else {
            if !matchingSavedPasswords.isEmpty {
                matchingSavedPasswords = []
            }
        }
        updateSecureConnectionState(for: webView)
        syncPageCanvasColor(from: webView)
        syncEffectiveNavigationState()
        if !isPrivate,
           let url = webView.url,
           let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme) {
            let title = (webView.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            onNavigationCommitted?(url, title.isEmpty ? (url.host() ?? url.absoluteString) : title)
            if SiteIconStore.shared.cachedIcon(for: url.absoluteString) == nil {
                discoverSiteIcon(from: webView, pageURL: url)
            }
        }
    }

    public func capturePreviewSnapshot() {
        if let pdf = activePDF {
            let pageIdx = pdf.currentPageIndex
            let docBox = PDFTransferBox(pdf.document)
            let tabDocID = pdf.id
            Task { @MainActor [weak self] in
                let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    let doc = docBox.value
                    return doc.renderThemedThumbnail(pageIndex: pageIdx, maxDimension: 340)
                        ?? doc.renderThemedThumbnail(pageIndex: 0, maxDimension: 340)
                }.value
                guard let self, self.activePDF?.id == tabDocID, let img else { return }
                self.previewSnapshot = img
            }
            return
        }
        guard !currentURLString.isEmpty else {
            previewSnapshot = nil
            return
        }
        guard !isCapturingSnapshot, let liveWV = backingWebView else { return }
        let bounds = liveWV.bounds
        guard bounds.width > 40, bounds.height > 40 else { return }
        isCapturingSnapshot = true
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, bounds.width * 0.95))
        config.snapshotWidth = 220
        liveWV.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isCapturingSnapshot = false
                guard let image, !self.currentURLString.isEmpty else { return }
                self.previewSnapshot = image
            }
        }
    }

    internal static func sharesBaseDomain(_ a: URL, with b: URL?) -> Bool {
        guard let hostA = a.host(), let hostB = b?.host() else {
            return false
        }
        return DomainNormalizer.sharesRegistrableDomain(hostA, hostB)
    }

    nonisolated private static let trustedAuthPopupBaseDomains: Set<String> = [
        "accounts.google.com",
        "appleid.apple.com",
        "login.microsoftonline.com",
        "login.live.com",
        "github.com",
        "gitlab.com",
        "discord.com",
        "auth0.com",
        "okta.com",
        "onelogin.com",
        "duosecurity.com",
        "cognito.amazonaws.com",
        "cloudflareaccess.com",
        "checkout.stripe.com",
        "js.stripe.com",
        "paypal.com",
        "oauth.reddit.com",
        "accounts.spotify.com",
        "id.twitch.tv",
        "facebook.com",
        "api.twitter.com",
        "x.com",
        "accounts.kakao.com",
        "open.weixin.qq.com",
        "passport.weibo.com",
        "oauth.yandex.ru",
        "login.yahoo.com"
    ]

    nonisolated private static func isTrustedAuthPopupHost(_ rawHost: String?) -> Bool {
        guard let rawHost else { return false }
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return false }
        for allowed in trustedAuthPopupBaseDomains {
            if host == allowed || host.hasSuffix(".\(allowed)") {
                return true
            }
        }
        return false
    }

    private func discoverSiteIcon(from webView: WKWebView, pageURL: URL) {
        let js = """
        (() => {
            const links = Array.from(document.querySelectorAll('link[rel*="apple-touch-icon"], link[rel~="icon"]'));
            if (!links.length) return '';
            const score = (el) => {
                const rel = (el.getAttribute('rel') || '').toLowerCase();
                const sz = parseInt((el.getAttribute('sizes') || '').split('x')[0], 10) || 0;
                return (rel.includes('apple-touch-icon') ? 1000 : 0) + sz;
            };
            links.sort((a, b) => score(b) - score(a));
            return links[0].href || '';
        })();
        """
        webView.evaluateJavaScript(js) { result, _ in
            guard let href = result as? String, !href.isEmpty, let iconURL = URL(string: href) else { return }
            Task { @MainActor in
                SiteIconStore.shared.recordDiscoveredIconURL(iconURL, forPageURL: pageURL)
            }
        }
    }

    private func syncPageCanvasColor(from webView: WKWebView) {
        if isSyntheticDarkActive {
            let canvas = DarkReaderEngine.shared.themePreset.canvasUIColor
            pageCanvasColor = canvas
            webView.underPageBackgroundColor = canvas
            webView.scrollView.backgroundColor = canvas
            return
        }
        if let metaTheme = webView.themeColor {
            pageCanvasColor = metaTheme
            webView.underPageBackgroundColor = metaTheme
            webView.scrollView.backgroundColor = metaTheme
            return
        }
        webView.underPageBackgroundColor = nil
        webView.evaluateJavaScript(BrowserInjectedScripts.pageCanvasColorProbe) { [weak self] result, _ in
            guard let csv = result as? String else { return }
            let parts = csv.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 3 else { return }
            let sampled = UIColor(red: parts[0] / 255.0, green: parts[1] / 255.0, blue: parts[2] / 255.0, alpha: 1.0)
            Task { @MainActor [weak self] in
                guard let self, let liveWV = self.backingWebView, liveWV.themeColor == nil, !self.isSyntheticDarkActive else { return }
                self.pageCanvasColor = sampled
                liveWV.underPageBackgroundColor = sampled
                liveWV.scrollView.backgroundColor = sampled
            }
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if !isLoadingInlinePDF {
            isLoading = false
        }
        recordLoadErrorIfApplicable(error, webView: webView)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        let isPolicyHandoff = (nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 204))
        if !(isLoadingInlinePDF && isPolicyHandoff) {
            isLoading = false
        }
        recordLoadErrorIfApplicable(error, webView: webView)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === backingWebView else { return }
        if activePDF != nil {
            // Underlying invisible WebView died while user views an open PDF: detach cleanly without
            // setting hibernated/deferred reload flags that would wipe the PDF on return.
            detachWebViewResources(webView)
            isHibernated = false
            return
        }
        let isActiveTab = onWebContentProcessTerminated?() ?? (webView.window != nil)
        if !isActiveTab {
            // Inactive background WebContent process terminated (Jetsam or crash): release the dead WebView
            // cleanly and mark hibernated so activating the tab reloads cleanly instead of showing a blank pane.
            if let liveURL = webView.url?.absoluteString, !liveURL.isEmpty {
                currentURLString = liveURL
            }
            if let liveTitle = webView.title, !liveTitle.isEmpty {
                pageTitle = liveTitle
            }
            detachWebViewResources(webView)
            if !currentURLString.isEmpty {
                if savedInteractionState == nil {
                    deferredRestoreURLString = currentURLString
                }
                isHibernated = true
            }
            return
        }

        let now = Date()
        if let lastRecovery = lastWebContentCrashRecoveryAt, now.timeIntervalSince(lastRecovery) < 15 {
            isLoading = false
            lastLoadError = WebLoadError(
                urlString: webView.url?.absoluteString ?? currentURLString,
                domain: WKError.errorDomain,
                code: WKError.webContentProcessTerminated.rawValue,
                localizedDescription: L("The web page process terminated unexpectedly. Reload to try again."),
                isTLSFailure: false
            )
            return
        }
        lastWebContentCrashRecoveryAt = now
        lastLoadError = nil
        if webView.url != nil {
            webView.reload()
        } else if !currentURLString.isEmpty {
            load(urlString: currentURLString)
        }
    }

    private func recordLoadErrorIfApplicable(_ error: Error, webView: WKWebView) {
        let nsError = error as NSError
        // Ignore navigation cancellations (`-999`) and WebKit FrameLoadInterrupted (`102`, download handoff) / plug-in (`204`).
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 204) {
            return
        }
        let failingURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString
            ?? (nsError.userInfo["NSErrorFailingURLStringKey"] as? String)
            ?? webView.url?.absoluteString
            ?? currentURLString
        lastLoadError = WebLoadError(
            urlString: failingURL,
            domain: nsError.domain,
            code: nsError.code,
            localizedDescription: nsError.localizedDescription,
            isTLSFailure: Self.isTLSError(nsError)
        )
    }

    nonisolated private static func isTLSError(_ error: NSError) -> Bool {
        if error.domain == NSURLErrorDomain, (-1206 ... -1200).contains(error.code) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            if underlying.domain == NSURLErrorDomain, (-1206 ... -1200).contains(underlying.code) {
                return true
            }
            if underlying.domain == NSOSStatusErrorDomain, (-9899 ... -9800).contains(underlying.code) {
                return true
            }
        }
        return false
    }

    private func freshClickGestureAudit(maxAge: Duration = .milliseconds(800)) -> ClickGestureAudit? {
        guard let audit = lastClickGestureAudit else { return nil }
        guard ContinuousClock.now - audit.recordedAt <= maxAge else {
            lastClickGestureAudit = nil
            return nil
        }
        return audit
    }

    private func neutralizeLastHijackOverlay(in webView: WKWebView, frame: WKFrameInfo?) {
        let js = "typeof window.__dysNeutralizeLastHijackOverlay === 'function' ? window.__dysNeutralizeLastHijackOverlay() : false;"
        webView.evaluateJavaScript(js, in: frame, in: .defaultClient, completionHandler: nil)
    }

    private func openPermittedPopupTab(
        configuration: WKWebViewConfiguration,
        targetURL: URL,
        navigationAction: WKNavigationAction,
        isCommandOrMiddleClick: Bool
    ) -> WKWebView? {
        if isCommandOrMiddleClick, let onOpenLinkInTab {
            let activateNewTab = navigationAction.modifierFlags.contains(.shift)
            onOpenLinkInTab(targetURL, isPrivate, activateNewTab)
            return nil
        }
        if let childWebView = onCreateChildWebViewTab?(configuration, targetURL) {
            return childWebView
        }
        if let onOpenLinkInTab {
            onOpenLinkInTab(targetURL, isPrivate, true)
        } else {
            load(urlString: targetURL.absoluteString)
        }
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let shieldTier = resolvedEffectiveShieldTier(
            forHost: activeNavigationHost,
            globalEnabled: isShieldEnabled
        )
        let effectiveShield = shieldTier.isEnabled
        let isAggressive = shieldTier.isAggressive
        let isExplicitGesture = navigationAction.navigationType == .linkActivated
            || navigationAction.navigationType == .formSubmitted
        let sourceURL = webView.url ?? currentURL
        let isFromSubframe = !navigationAction.sourceFrame.isMainFrame
        let sourceFrameURL = navigationAction.sourceFrame.request.url
        let audit = freshClickGestureAudit()
        let overlayFrame: WKFrameInfo? = isFromSubframe ? navigationAction.sourceFrame : nil

        if let targetURL = navigationAction.request.url,
           let scheme = targetURL.scheme?.lowercased(),
           (scheme == "http" || scheme == "https") {
            let isSameSite = Self.sharesBaseDomain(targetURL, with: sourceURL)
            let isThirdParty = !isSameSite
            let isKnownAuth = Self.isTrustedAuthPopupHost(targetURL.host())
            let isCommandOrMiddleClick = navigationAction.navigationType == .linkActivated
                && (navigationAction.modifierFlags.contains(.command) || navigationAction.buttonNumber.contains(.button(3)))

            if effectiveShield {
                // Layer 1: Explicit `$popup` rule evaluation runs FIRST (before `isExplicitGesture` & `isSameSite`).
                let popupDecision = contentBlocker.evaluatePopup(
                    targetURL: targetURL,
                    sourceURL: sourceURL,
                    isThirdParty: isThirdParty
                )
                if popupDecision == .block {
                    recordBlockedPopup(url: targetURL, showBanner: false)
                    if isAggressive || audit?.isInvisibleOverlay == true {
                        neutralizeLastHijackOverlay(in: webView, frame: overlayFrame)
                        lastClickGestureAudit = nil
                    }
                    return nil
                }
                if popupDecision == .allow {
                    return openPermittedPopupTab(
                        configuration: configuration,
                        targetURL: targetURL,
                        navigationAction: navigationAction,
                        isCommandOrMiddleClick: isCommandOrMiddleClick
                    )
                }

                // Layer 2: Block invisible/transparent click-hijack overlays or untrusted synthetic clicks
                // even when WebKit classifies the action as `.linkActivated`, and neutralize ONLY the
                // confirmed hijacking overlay after blocking. Surface the recovery banner so any rare
                // heuristic false positive remains 1-tap recoverable.
                if isThirdParty && !isKnownAuth && !isCommandOrMiddleClick,
                   let audit {
                    let isMismatchedLargeOverlay: Bool = {
                        guard audit.areaRatio >= 0.35 else { return false }
                        guard let hrefStr = audit.anchorHref,
                              let anchorURL = URL(string: hrefStr) else {
                            return true
                        }
                        return !Self.sharesBaseDomain(anchorURL, with: targetURL)
                    }()
                    if audit.isInvisibleOverlay || !audit.isTrusted || isMismatchedLargeOverlay {
                        recordBlockedPopup(url: targetURL, showBanner: true)
                        if isAggressive || audit.isInvisibleOverlay || isMismatchedLargeOverlay {
                            neutralizeLastHijackOverlay(in: webView, frame: overlayFrame)
                        }
                        lastClickGestureAudit = nil
                        return nil
                    }
                }

                // Aggressive Mode: block cross-origin `target="_blank"` clicks whose clicked element lacks
                // a matching visible anchor `href` pointing to the same registrable domain as `targetURL`.
                if isAggressive && isThirdParty && !isKnownAuth && !isCommandOrMiddleClick {
                    let hasMatchingVisibleAnchor: Bool = {
                        guard let audit,
                              !audit.isInvisibleOverlay,
                              audit.isTrusted,
                              let hrefStr = audit.anchorHref,
                              let anchorURL = URL(string: hrefStr) else {
                            return false
                        }
                        return Self.sharesBaseDomain(anchorURL, with: targetURL)
                    }()
                    if !hasMatchingVisibleAnchor {
                        recordBlockedPopup(url: targetURL, showBanner: true)
                        neutralizeLastHijackOverlay(in: webView, frame: overlayFrame)
                        lastClickGestureAudit = nil
                        return nil
                    }
                }

                // Layer 3a: Block third-party subframe cross-origin popups unless trusted OAuth/SSO or Cmd/middle-click.
                if isFromSubframe && isThirdParty && !isKnownAuth && !isCommandOrMiddleClick {
                    let isThirdPartySubframe = sourceFrameURL.map { !Self.sharesBaseDomain($0, with: sourceURL) } ?? true
                    if isThirdPartySubframe {
                        recordBlockedPopup(url: targetURL, showBanner: true)
                        return nil
                    }
                }
            }

            if !effectiveShield || isExplicitGesture || isSameSite || isKnownAuth || isCommandOrMiddleClick {
                return openPermittedPopupTab(
                    configuration: configuration,
                    targetURL: targetURL,
                    navigationAction: navigationAction,
                    isCommandOrMiddleClick: isCommandOrMiddleClick
                )
            }

            recordBlockedPopup(url: targetURL, showBanner: true)
            if effectiveShield && isThirdParty {
                // Safe no-op unless `.defaultClient` confirmed an invisible blanket overlay on this gesture;
                // guards against WebKit sync `createNewPage` IPC arriving ahead of async `gestureAudit`.
                neutralizeLastHijackOverlay(in: webView, frame: overlayFrame)
                lastClickGestureAudit = nil
            }
            return nil
        }

        // Layer 3b: `window.open('about:blank')` / deferred OAuth popup:
        // - In Aggressive mode: block `about:blank` popups immediately instead of quarantining.
        // - In Standard mode: permit when user-initiated without invisible overlay / third-party subframe,
        //   and quarantine the child tab's first real `http(s)` redirect against `$popup` rules & popunders.
        let isBlankPopup = navigationAction.request.url == nil
            || navigationAction.request.url?.absoluteString.lowercased() == "about:blank"
        if isBlankPopup {
            if isAggressive {
                neutralizeLastHijackOverlay(in: webView, frame: overlayFrame)
                lastClickGestureAudit = nil
                recordBlockedPopup(url: nil, showBanner: false)
                return nil
            }
            let blockedByOverlay = effectiveShield && (audit?.isInvisibleOverlay == true || audit?.isTrusted == false)
            let blockedByThirdPartySubframe: Bool = {
                guard effectiveShield, isFromSubframe else { return false }
                return sourceFrameURL.map { !Self.sharesBaseDomain($0, with: sourceURL) } ?? true
            }()
            // WebKit (`javaScriptCanOpenWindowsAutomatically == false`) already enforces real user activation
            // before invoking `createWebViewWith`, so `<button>`-triggered `window.open('about:blank')` flows
            // (where `navigationType == .other`) enter child-tab quarantine cleanly in Standard mode.
            if !effectiveShield || (!blockedByOverlay && !blockedByThirdPartySubframe) {
                if let childWebView = onCreateChildWebViewTab?(configuration, nil) {
                    if effectiveShield, let childSession = childWebView.navigationDelegate as? CleanroomWebKitSession {
                        childSession.markAsPopupQuarantine(openerURL: sourceURL, openerSession: self)
                    }
                    return childWebView
                }
            }
            if blockedByOverlay && audit?.isInvisibleOverlay == true {
                neutralizeLastHijackOverlay(in: webView, frame: overlayFrame)
                lastClickGestureAudit = nil
            }
        }

        recordBlockedPopup(url: nil, showBanner: false)
        return nil
    }

    public func webViewDidClose(_ webView: WKWebView) {
        guard webView === backingWebView else { return }
        onRequestCloseSelf?()
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        let requestID = UUID()
        let request = WebJSDialogRequest(
            id: requestID,
            kind: .alert,
            message: message,
            handler: .alert(completionHandler),
            onResolved: { [weak self] in
                guard let self, self.activeJSDialog?.id == requestID else { return }
                self.activeJSDialog = nil
            }
        )
        activeJSDialog = request
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let requestID = UUID()
        let request = WebJSDialogRequest(
            id: requestID,
            kind: .confirm,
            message: message,
            handler: .confirm(completionHandler),
            onResolved: { [weak self] in
                guard let self, self.activeJSDialog?.id == requestID else { return }
                self.activeJSDialog = nil
            }
        )
        activeJSDialog = request
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        let requestID = UUID()
        let request = WebJSDialogRequest(
            id: requestID,
            kind: .prompt(defaultText: defaultText),
            message: prompt,
            handler: .prompt(completionHandler),
            onResolved: { [weak self] in
                guard let self, self.activeJSDialog?.id == requestID else { return }
                self.activeJSDialog = nil
            }
        )
        activeJSDialog = request
    }

    public func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        let method = space.authenticationMethod

        if method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest {
            let requestID = UUID()
            let request = WebAuthChallengeRequest(
                id: requestID,
                host: space.host,
                kind: .httpCredentials(realm: space.realm),
                handler: .httpCredentials(completionHandler),
                onResolved: { [weak self] in
                    guard let self, self.activeAuthChallenge?.id == requestID else { return }
                    self.activeAuthChallenge = nil
                }
            )
            activeAuthChallenge = request
            return
        }

        if method == NSURLAuthenticationMethodServerTrust {
            // Strictly enforce default TLS verification on all public internet hosts.
            guard Self.isPrivateOrLANHost(space.host),
                  let trust = space.serverTrust else {
                completionHandler(.performDefaultHandling, nil)
                return
            }

            var cfError: CFError?
            if SecTrustEvaluateWithError(trust, &cfError) {
                completionHandler(.performDefaultHandling, nil)
                return
            }

            let certFingerprint = Self.leafCertificateFingerprint(for: trust, host: space.host)
            if let certFingerprint, approvedLANTrustCertHashes.contains(certFingerprint) {
                completionHandler(.useCredential, URLCredential(trust: trust))
                return
            }

            let reason: String = {
                if let cfError {
                    return (cfError as Error).localizedDescription
                }
                return L("The certificate for \(space.host) is self-signed or not trusted.")
            }()

            let requestID = UUID()
            let request = WebAuthChallengeRequest(
                id: requestID,
                host: space.host,
                kind: .lanSelfSignedTrust(reason: reason),
                handler: .lanSelfSignedTrust(
                    trust: trust,
                    onTrustApproved: { [weak self] in
                        if let certFingerprint {
                            self?.approvedLANTrustCertHashes.insert(certFingerprint)
                        }
                    },
                    completion: completionHandler
                ),
                onResolved: { [weak self] in
                    guard let self, self.activeAuthChallenge?.id == requestID else { return }
                    self.activeAuthChallenge = nil
                }
            )
            activeAuthChallenge = request
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }

    private func sanitizedNavigationResultIfApplicable(
        for targetURL: URL,
        sourceURL: URL?,
        navigationAction: WKNavigationAction
    ) -> CleanroomContentBlocker.URLSanitizationResult? {
        guard navigationAction.navigationType != .backForward,
              navigationAction.navigationType != .formSubmitted,
              navigationAction.navigationType != .formResubmitted else {
            return nil
        }
        let method = (navigationAction.request.httpMethod ?? "GET").uppercased()
        guard method == "GET" else { return nil }
        guard resolvedEffectiveShield(forHost: targetURL.host(), globalEnabled: isShieldEnabled) else {
            return nil
        }

        let now = ContinuousClock.now
        let incomingAbsolute = targetURL.absoluteString
        var activeHopCount = 0
        if let recent = recentSanitizedNavigation {
            if now - recent.recordedAt <= .seconds(2) {
                if incomingAbsolute == recent.sanitized
                    || incomingAbsolute == recent.original
                    || recent.hopCount >= 2 {
                    return nil
                }
                activeHopCount = recent.hopCount
            } else {
                recentSanitizedNavigation = nil
            }
        }

        guard let result = contentBlocker.sanitizeNavigationURL(targetURL, sourceURL: sourceURL),
              result.sanitizedURL != targetURL,
              let sanitizedScheme = result.sanitizedURL.scheme?.lowercased(),
              (sanitizedScheme == "http" || sanitizedScheme == "https") else {
            return nil
        }

        recentSanitizedNavigation = RecentSanitizedNavigation(
            original: incomingAbsolute,
            sanitized: result.sanitizedURL.absoluteString,
            hopCount: activeHopCount + 1,
            recordedAt: now
        )
        return result
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        let targetHostForUA = navigationAction.targetFrame?.isMainFrame == true
            ? navigationAction.request.url?.host()
            : activeNavigationHost
        let effectiveUA = resolvedUserAgentProfile(
            global: effectiveProfileUserAgent,
            forHost: targetHostForUA
        )
        preferences.preferredContentMode = effectiveUA.preferredContentMode

        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel, preferences)
            return
        }

        if navigationAction.shouldPerformDownload,
           ["http", "https", "blob", "data"].contains(scheme) {
            decisionHandler(.download, preferences)
            return
        }

        if ["mailto", "tel", "sms", "facetime", "facetime-audio"].contains(scheme) {
            if navigationAction.navigationType == .linkActivated {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel, preferences)
            if navigationAction.targetFrame?.isMainFrame == true && !webView.isLoading && !isLoadingInlinePDF {
                isLoading = false
            }
            return
        }

        if !["http", "https", "about", "blob"].contains(scheme) {
            recordBlockedPopup(url: nil, showBanner: false)
            decisionHandler(.cancel, preferences)
            if navigationAction.targetFrame?.isMainFrame == true && !webView.isLoading && !isLoadingInlinePDF {
                isLoading = false
            }
            return
        }

        if navigationAction.navigationType == .linkActivated,
           ["http", "https"].contains(scheme),
           let onOpenLinkInTab {
            let isCommandClick = navigationAction.modifierFlags.contains(.command)
            let isMiddleClick = navigationAction.buttonNumber.contains(.button(3))
            if isCommandClick || isMiddleClick {
                let activateNewTab = navigationAction.modifierFlags.contains(.shift)
                onOpenLinkInTab(url, isPrivate, activateNewTab)
                decisionHandler(.cancel, preferences)
                return
            }
        }

        if navigationAction.targetFrame?.isMainFrame == true,
           (scheme == "http" || scheme == "https") {
            let isExplicitOmniboxLoad = (pendingExplicitLoadURL != nil && pendingExplicitLoadURL == url)
            if isExplicitOmniboxLoad {
                pendingExplicitLoadURL = nil
            }

            // Layer 3b: Deferred `about:blank` child popup quarantine enforcement on first real `http(s)` navigation.
            if isPendingPopupQuarantine {
                let withinTTL = popupQuarantineDeadline.map { ContinuousClock.now <= $0 } ?? false
                let openerURL = popupQuarantineOpenerURL
                let openerSession = popupQuarantineOpenerSession
                clearPopupQuarantine()
                if withinTTL && !isExplicitOmniboxLoad {
                    let effectiveForOpener = resolvedEffectiveShield(
                        forHost: openerURL?.host(),
                        globalEnabled: openerSession?.isShieldEnabled ?? isShieldEnabled
                    )
                    if effectiveForOpener {
                        let isSameSite = Self.sharesBaseDomain(url, with: openerURL)
                        let isThirdParty = !isSameSite
                        let isKnownAuth = Self.isTrustedAuthPopupHost(url.host())
                        let decision = contentBlocker.evaluatePopup(
                            targetURL: url,
                            sourceURL: openerURL,
                            isThirdParty: isThirdParty
                        )
                        let shouldKill = (decision == .block)
                            || (decision == .noMatch && isThirdParty && !isKnownAuth && navigationAction.navigationType == .other)
                        if shouldKill {
                            if let openerSession {
                                openerSession.recordBlockedPopup(url: url, showBanner: decision != .block)
                            } else {
                                recordBlockedPopup(url: url, showBanner: false)
                            }
                            decisionHandler(.cancel, preferences)
                            onRequestCloseSelf?()
                            return
                        }
                    }
                }
            }

            // Layer 4: Tab-under guard cancelling programmatic `.other` cross-origin main-frame redirects
            // that match an explicit `$popup` block rule (never blocks user omnibox loads, normal link clicks,
            // or trusted OAuth/payment redirects), always surfacing the recovery banner so legitimate
            // same-site -> 302 external redirects are never silently eaten without 1-tap recovery.
            let currentPageURL = webView.url ?? currentURL
            if !isExplicitOmniboxLoad,
               navigationAction.navigationType == .other,
               let currentPageURL,
               let currentScheme = currentPageURL.scheme?.lowercased(),
               (currentScheme == "http" || currentScheme == "https"),
               !Self.sharesBaseDomain(url, with: currentPageURL),
               !Self.isTrustedAuthPopupHost(url.host()),
               resolvedEffectiveShield(forHost: currentPageURL.host(), globalEnabled: isShieldEnabled) {
                let decision = contentBlocker.evaluatePopup(
                    targetURL: url,
                    sourceURL: currentPageURL,
                    isThirdParty: true
                )
                if decision == .block {
                    recordBlockedPopup(url: url, showBanner: true)
                    decisionHandler(.cancel, preferences)
                    if !webView.isLoading && !isLoadingInlinePDF {
                        isLoading = false
                    }
                    return
                }
            }

            // Main-frame URL hygiene (`$urlskip` + `$removeparam`): runs strictly on main-frame
            // HTTP(S) GET navigations when Shield is enabled for the target host — never on POST,
            // form submissions, subframes, or `.backForward` history restores — with a 2-second /
            // max-2-hop loop guard so server 302 bounces never loop.
            let hygieneSourceURL = webView.url ?? (isExplicitOmniboxLoad ? nil : currentURL)
            if let sanitization = sanitizedNavigationResultIfApplicable(
                for: url,
                sourceURL: hygieneSourceURL,
                navigationAction: navigationAction
            ) {
                if isExplicitOmniboxLoad {
                    pendingExplicitLoadURL = sanitization.sanitizedURL
                    if currentURLString == url.absoluteString {
                        currentURLString = sanitization.sanitizedURL.absoluteString
                    }
                }
                var cleanRequest = URLRequest(
                    url: sanitization.sanitizedURL,
                    cachePolicy: navigationAction.request.cachePolicy,
                    timeoutInterval: navigationAction.request.timeoutInterval
                )
                cleanRequest.httpShouldHandleCookies = navigationAction.request.httpShouldHandleCookies
                cleanRequest.allowsCellularAccess = navigationAction.request.allowsCellularAccess
                cleanRequest.attribution = navigationAction.request.attribution
                decisionHandler(.cancel, preferences)
                isLoading = true
                webView.load(cleanRequest)
                return
            }
        }

        if navigationAction.targetFrame?.isMainFrame == true,
           let targetHost = url.host(),
           !targetHost.isEmpty {
            if lastAppliedUserAgentProfile != effectiveUA {
                applyUserAgentProfile(effectiveUA, reloadIfLoaded: false)
            }
            syncContentBlockerForHostNavigation(targetHost)
        } else if navigationAction.targetFrame?.isMainFrame == false,
                  let subframeHost = url.host(),
                  !subframeHost.isEmpty {
            let mainHost = currentURL?.host()
            contentBlocker.ensureSubframeShieldInjections(
                forHost: subframeHost,
                on: webView.configuration.userContentController,
                shieldEnabled: resolvedEffectiveShield(forHost: mainHost, globalEnabled: isShieldEnabled)
            )
        }

        if (scheme == "http" || scheme == "https"),
           MediaURLClassifier.classifyStreamFormat(url: url, hint: "nav") != nil {
            handleInterceptedPayload([
                "url": url.absoluteString,
                "hint": "nav",
                "referer": webView.url?.absoluteString ?? "",
                "origin": "",
                "title": webView.title ?? "",
                "ua": webView.customUserAgent ?? HLSStreamEngine.safariUserAgent
            ])
        }

        if navigationAction.targetFrame?.isMainFrame == true {
            navigationGeneration &+= 1
        }
        decisionHandler(.allow, preferences)
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        let response = navigationResponse.response
        let httpResponse = response as? HTTPURLResponse

        if let statusCode = httpResponse?.statusCode,
           (statusCode == 204 || statusCode == 304 || statusCode >= 400) {
            decisionHandler(.allow)
            return
        }

        let dispositionHeader = httpResponse?.value(forHTTPHeaderField: "Content-Disposition")
        let isAttachment = Self.isAttachmentContentDisposition(dispositionHeader)
        let mimeType = (response.mimeType ?? "").lowercased()
        let isPDF = (mimeType == "application/pdf" || mimeType == "application/x-pdf")

        // Main-frame inline PDFs (`!isAttachment`): stream the already-authenticated WebKit response
        // directly into a temporary preview file via `WKDownload` (zero second HTTP request, works for
        // GET, POST, cookies, proxy, Private tabs, `blob:`, and `data:`) and open in our native `PDFKit` reader.
        if isPDF && !isAttachment && navigationResponse.isForMainFrame {
            let parsedFilename = Self.parseContentDispositionFilename(dispositionHeader)
            let responseFilename = response.suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceURL = response.url ?? URL(string: currentURLString) ?? URL(string: "about:blank")!
            let rawFilename: String = {
                if let parsedFilename, !parsedFilename.isEmpty { return parsedFilename }
                if let responseFilename, !responseFilename.isEmpty, responseFilename != "Unknown" {
                    return responseFilename
                }
                let last = sourceURL.lastPathComponent
                return (!last.isEmpty && last != "/") ? last : "Document.pdf"
            }()
            let sanitized = PDFTabDocument.sanitizePDFFilename(rawFilename)

            cancelActiveInlinePDFDownload()
            inlinePDFGeneration &+= 1
            pendingInlinePDFCapture = PendingInlinePDFCapture(
                generation: inlinePDFGeneration,
                sourceURL: sourceURL,
                suggestedFilename: sanitized,
                resolvedFilename: sanitized,
                destinationURL: nil
            )
            isLoadingInlinePDF = true
            isLoading = true
            estimatedProgress = max(estimatedProgress, 0.15)
            decisionHandler(.download)
            return
        }

        let shouldDownload: Bool
        if isAttachment {
            shouldDownload = true
        } else if isPDF {
            // Subframe embedded PDFs remain inline inside their parent page.
            shouldDownload = false
        } else if !navigationResponse.canShowMIMEType {
            shouldDownload = navigationResponse.isForMainFrame || response.expectedContentLength > 0
        } else {
            shouldDownload = false
        }

        guard shouldDownload else {
            decisionHandler(.allow)
            return
        }

        guard let url = response.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.download)
            return
        }

        if scheme == "blob" || scheme == "data" {
            decisionHandler(.download)
            return
        }

        if scheme == "http" || scheme == "https" {
            if onEnqueueBrowserDownload != nil {
                let parsedFilename = Self.parseContentDispositionFilename(dispositionHeader)
                let responseFilename = response.suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
                let suggestedFilename: String? = {
                    if let parsedFilename, !parsedFilename.isEmpty { return parsedFilename }
                    if let responseFilename, !responseFilename.isEmpty, responseFilename != "Unknown" {
                        return responseFilename
                    }
                    let last = url.lastPathComponent
                    return (!last.isEmpty && last != "/") ? last : nil
                }()
                let expectedBytes: Int64? = response.expectedContentLength > 0 ? response.expectedContentLength : nil
                let normalizedDomain = url.host().map { LiveContainerEnvironment.HostNormalizer.normalize($0) }
                let sourceDomain = (normalizedDomain?.isEmpty == false) ? normalizedDomain : nil

                decisionHandler(.cancel)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let headers = await self.buildHostScopedDownloadHeaders(for: url)
                    let request = BrowserDownloadRequest(
                        url: url,
                        suggestedFilename: suggestedFilename,
                        expectedBytes: expectedBytes,
                        headers: headers,
                        sourceDomain: sourceDomain,
                        sourceProfileID: self.transferSourceProfileID
                    )
                    self.onEnqueueBrowserDownload?(request)
                }
                return
            }
            decisionHandler(.download)
            return
        }

        decisionHandler(.allow)
    }

    public func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        attachWKDownload(download)
    }

    public func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        if let capture = pendingInlinePDFCapture {
            pendingInlinePDFCapture = nil
            let key = ObjectIdentifier(download)
            inlinePDFDownloads[key] = capture
            activeInlinePDFDownloadKey = key
            inlinePDFProgressObservation?.invalidate()
            inlinePDFProgressObservation = download.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                MainActor.assumeIsolated {
                    guard let self, self.activeInlinePDFDownloadKey == key else { return }
                    let mapped = min(0.95, max(0.15, 0.15 + progress.fractionCompleted * 0.80))
                    if abs(mapped - self.estimatedProgress) >= 0.02 || mapped >= 0.94 {
                        self.estimatedProgress = mapped
                    }
                }
            }
        }
        attachWKDownload(download)
    }

    private func attachWKDownload(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        activeWKDownloads[key] = download
        hasActiveWKDownload = !activeWKDownloads.isEmpty
        download.delegate = self
    }

    public func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let key = ObjectIdentifier(download)
        if var capture = inlinePDFDownloads[key] {
            let trimmedSuggested = suggestedFilename.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosenRaw: String = {
                if !capture.suggestedFilename.isEmpty, capture.suggestedFilename != "Document.pdf" {
                    return capture.suggestedFilename
                }
                if !trimmedSuggested.isEmpty, trimmedSuggested != "Unknown" {
                    return trimmedSuggested
                }
                if let respName = response.suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !respName.isEmpty, respName != "Unknown" {
                    return respName
                }
                return "Document.pdf"
            }()
            let cleanName = PDFTabDocument.sanitizePDFFilename(chosenRaw)
            let destination = PDFTabDocument.makeTemporaryPreviewFileURL(tabID: id, suggestedFilename: cleanName)
            capture.resolvedFilename = cleanName
            capture.destinationURL = destination
            inlinePDFDownloads[key] = capture
            wkDownloadDestinations[key] = destination
            completionHandler(destination)
            return
        }

        let rawName: String = {
            let trimmed = suggestedFilename.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != "Unknown" { return trimmed }
            if let respName = response.suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
               !respName.isEmpty, respName != "Unknown" {
                return respName
            }
            return "download"
        }()
        // Always stage regular `WKDownload` into a local temporary folder first because out-of-process
        // `com.apple.WebKit.Networking` lacks sandbox extensions for external FileProvider/iCloud folders.
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dys-wkdl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let cleanName = Self.sanitizeFilenameComponent(rawName, fallback: "download", maxLength: 160)
        let stagedDestination = stagingDir.appendingPathComponent(cleanName, isDirectory: false)
        wkDownloadDestinations[key] = stagedDestination
        completionHandler(stagedDestination)
    }

    public func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        activeWKDownloads.removeValue(forKey: key)
        let savedURL = wkDownloadDestinations.removeValue(forKey: key)
        hasActiveWKDownload = !activeWKDownloads.isEmpty

        if let capture = inlinePDFDownloads.removeValue(forKey: key) {
            if activeInlinePDFDownloadKey == key {
                inlinePDFProgressObservation?.invalidate()
                inlinePDFProgressObservation = nil
                activeInlinePDFDownloadKey = nil
                isLoadingInlinePDF = false
            }
            guard let tempURL = savedURL ?? capture.destinationURL else {
                isLoading = false
                return
            }
            guard capture.generation == inlinePDFGeneration else {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }

            // Remember previous active PDF on back stack if transitioning PDF -> PDF directly.
            if let previous = activePDF {
                pdfBackStack.append(
                    PDFHistoryEntry(
                        sourceURL: previous.sourceURL,
                        title: previous.displayTitle,
                        localFileURL: previous.isTemporaryPreviewFile ? nil : previous.localFileURL,
                        isTemporaryPreviewFile: previous.isTemporaryPreviewFile,
                        pageIndex: previous.currentPageIndex
                    )
                )
            }
            openLocalPDF(
                fileURL: tempURL,
                displayTitle: capture.resolvedFilename,
                isTemporaryPreviewFile: true,
                sourceURLOverride: capture.sourceURL,
                preserveNavigationHistory: !pdfForwardStack.isEmpty
            )
            return
        }

        if let stagedURL = savedURL {
            let desiredName = stagedURL.lastPathComponent
            let stagingFolder = stagedURL.deletingLastPathComponent()
            let targetDir = LiveContainerEnvironment.downloadsDirectory
            Task { @MainActor [weak self] in
                let committed = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                    defer { try? FileManager.default.removeItem(at: stagingFolder) }
                    return Result {
                        try LiveContainerEnvironment.commitStagedFile(
                            from: stagedURL,
                            toDirectory: targetDir,
                            preferredFilename: desiredName,
                            removeSource: true
                        )
                    }
                }.value
                guard let self else { return }
                switch committed {
                case .success(let finalURL):
                    self.onWKDownloadFinished?(finalURL)
                case .failure(let err):
                    self.onWKDownloadFailed?(err.localizedDescription)
                }
            }
        }
    }

    public func download(
        _ download: WKDownload,
        didFailWithError error: Error,
        resumeData: Data?
    ) {
        let key = ObjectIdentifier(download)
        activeWKDownloads.removeValue(forKey: key)
        let destURL = wkDownloadDestinations.removeValue(forKey: key)
        hasActiveWKDownload = !activeWKDownloads.isEmpty

        if let capture = inlinePDFDownloads.removeValue(forKey: key) {
            if activeInlinePDFDownloadKey == key {
                inlinePDFProgressObservation?.invalidate()
                inlinePDFProgressObservation = nil
                activeInlinePDFDownloadKey = nil
                isLoadingInlinePDF = false
                isLoading = false
                estimatedProgress = 0
            }
            if let tempFile = destURL ?? capture.destinationURL {
                try? FileManager.default.removeItem(at: tempFile)
            }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            lastLoadError = WebLoadError(
                urlString: capture.sourceURL.absoluteString,
                domain: nsError.domain,
                code: nsError.code,
                localizedDescription: error.localizedDescription,
                isTLSFailure: Self.isTLSError(nsError)
            )
            syncEffectiveNavigationState()
            return
        }

        if let staged = destURL {
            let folder = staged.deletingLastPathComponent()
            if folder.lastPathComponent.hasPrefix("dys-wkdl-") {
                try? FileManager.default.removeItem(at: folder)
            } else {
                try? FileManager.default.removeItem(at: staged)
            }
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        onWKDownloadFailed?(error.localizedDescription)
    }

    public func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void
    ) {
        // When there is no HTTP(S) link, return `nil` so WebKit presents its native image/text menu intact.
        let linkURL = Self.validatedHTTPURL(elementInfo.linkURL)
        guard let linkURL else {
            completionHandler(nil)
            return
        }
        let config = makeLinkContextMenuConfiguration(
            linkURL: linkURL,
            imageURL: nil,
            includeSuggestedActions: true
        )
        completionHandler(config)
    }

    private static func validatedHTTPURL(_ url: URL?) -> URL? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    /// Shared context menu builder used by iOS `WKUIDelegate.contextMenuConfigurationForElement`
    /// and Mac Catalyst's `UIContextMenuInteraction` bridge.
    public func makeLinkContextMenuConfiguration(
        linkURL: URL?,
        imageURL: URL?,
        includeSuggestedActions: Bool = false
    ) -> UIContextMenuConfiguration? {
        let validLink = Self.validatedHTTPURL(linkURL)
        let validImage = Self.validatedHTTPURL(imageURL)
        guard validLink != nil || validImage != nil else { return nil }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggestedActions in
            var children: [UIMenuElement] = []

            if let validLink {
                let openBG = UIAction(
                    title: L("Open in Background Tab"),
                    image: UIImage(systemName: "plus.square.on.square")
                ) { _ in
                    guard let self else { return }
                    self.onOpenLinkInTab?(validLink, self.isPrivate, false)
                }
                let openFG = UIAction(
                    title: L("Open in New Tab"),
                    image: UIImage(systemName: "arrow.up.right.square")
                ) { _ in
                    guard let self else { return }
                    self.onOpenLinkInTab?(validLink, self.isPrivate, true)
                }
                let openPriv = UIAction(
                    title: L("Open in Private Tab"),
                    image: UIImage(systemName: "hand.raised")
                ) { _ in
                    self?.onOpenLinkInTab?(validLink, true, true)
                }
                let downloadAct = UIAction(
                    title: L("Download Linked File"),
                    image: UIImage(systemName: "arrow.down.circle")
                ) { _ in
                    guard let self else { return }
                    self.enqueueDirectBrowserDownload(for: validLink)
                }
                let copyAct = UIAction(
                    title: L("Copy Link"),
                    image: UIImage(systemName: "doc.on.doc")
                ) { _ in
                    UIPasteboard.general.string = validLink.absoluteString
                }
                let shareAct = UIAction(
                    title: L("Share Link"),
                    image: UIImage(systemName: "square.and.arrow.up")
                ) { _ in
                    self?.onShareURL?(validLink)
                }
                children.append(contentsOf: [openBG, openFG, openPriv, downloadAct, copyAct, shareAct])
            }

            if let validImage {
                let openImg = UIAction(
                    title: L("Open Image in New Tab"),
                    image: UIImage(systemName: "photo")
                ) { _ in
                    guard let self else { return }
                    self.onOpenLinkInTab?(validImage, self.isPrivate, true)
                }
                let downloadImg = UIAction(
                    title: L("Download Image"),
                    image: UIImage(systemName: "arrow.down.circle")
                ) { _ in
                    guard let self else { return }
                    self.enqueueDirectBrowserDownload(for: validImage)
                }
                let copyImg = UIAction(
                    title: L("Copy Image Address"),
                    image: UIImage(systemName: "doc.on.doc")
                ) { _ in
                    UIPasteboard.general.string = validImage.absoluteString
                }
                if children.isEmpty {
                    children.append(contentsOf: [openImg, downloadImg, copyImg])
                } else {
                    children.append(UIMenu(title: "", options: .displayInline, children: [openImg, downloadImg, copyImg]))
                }
            }

            if includeSuggestedActions {
                let preserved = Self.filterNonDuplicateSuggestedActions(suggestedActions)
                if !preserved.isEmpty {
                    children.append(UIMenu(title: "", options: .displayInline, children: preserved))
                }
            }

            let menuTitle = (validLink ?? validImage)?.host() ?? (validLink ?? validImage)?.absoluteString ?? ""
            return UIMenu(title: menuTitle, children: children)
        }
    }

    private func enqueueDirectBrowserDownload(for targetURL: URL) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let headers = await self.buildHostScopedDownloadHeaders(for: targetURL)
            let last = targetURL.lastPathComponent
            let suggestedName = (!last.isEmpty && last != "/") ? last : nil
            let normalizedDomain = targetURL.host().map { LiveContainerEnvironment.HostNormalizer.normalize($0) }
            let request = BrowserDownloadRequest(
                url: targetURL,
                suggestedFilename: suggestedName,
                expectedBytes: nil,
                headers: headers,
                sourceDomain: (normalizedDomain?.isEmpty == false) ? normalizedDomain : nil,
                sourceProfileID: self.transferSourceProfileID
            )
            self.onEnqueueBrowserDownload?(request)
        }
    }

    fileprivate func handleClientBridgePayload(_ body: [String: Any], frameInfo: WKFrameInfo? = nil) {
        guard let type = body["type"] as? String else { return }
        switch type {
        #if targetEnvironment(macCatalyst)
        case "macContextHover":
            guard let frameInfo, frameInfo.isMainFrame else { return }
            let rawHref = (body["href"] as? String) ?? ""
            let rawImg = (body["imgSrc"] as? String) ?? ""
            let linkURL = rawHref.isEmpty ? nil : Self.validatedHTTPURL(URL(string: rawHref))
            let imageURL = rawImg.isEmpty ? nil : Self.validatedHTTPURL(URL(string: rawImg))
            guard linkURL != nil || imageURL != nil else {
                macHoverContextHit = nil
                return
            }
            var cssRect: CGRect?
            if (body["hasRect"] as? Bool) == true,
               let left = (body["left"] as? NSNumber)?.doubleValue,
               let top = (body["top"] as? NSNumber)?.doubleValue,
               let right = (body["right"] as? NSNumber)?.doubleValue,
               let bottom = (body["bottom"] as? NSNumber)?.doubleValue,
               right > left, bottom > top {
                cssRect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
            macHoverContextHit = MacHoverContextHit(
                linkURL: linkURL,
                imageURL: imageURL,
                cssRect: cssRect,
                updatedAt: Date.timeIntervalSinceReferenceDate
            )
        #endif
        case "gestureAudit":
            let rawHref = (body["anchorHref"] as? String) ?? ""
            let trimmedHref = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
            lastClickGestureAudit = ClickGestureAudit(
                isTrusted: (body["isTrusted"] as? Bool) ?? true,
                isInvisibleOverlay: (body["isInvisibleOverlay"] as? Bool) ?? false,
                overMedia: (body["overMedia"] as? Bool) ?? false,
                areaRatio: (body["areaRatio"] as? NSNumber)?.doubleValue ?? 0,
                anchorHref: trimmedHref.isEmpty ? nil : trimmedHref,
                anchorTargetBlank: (body["anchorTargetBlank"] as? Bool) ?? false,
                isMainFrame: frameInfo?.isMainFrame == true,
                recordedAt: .now
            )
        case "shieldStatsDelta":
            var updated = pageShieldStats
            if let cosmeticDelta = (body["cosmeticHiddenCount"] as? NSNumber)?.intValue, cosmeticDelta > 0 {
                updated.hiddenCosmeticCount += cosmeticDelta
            }
            if let rawHosts = body["resourceHosts"] as? [String: Any], !rawHosts.isEmpty {
                for (rawHost, rawVal) in rawHosts {
                    guard let count = (rawVal as? NSNumber)?.intValue, count > 0 else { continue }
                    let cleanHost = contentBlocker.normalizeRuleMatchHost(rawHost) ?? rawHost.lowercased()
                    guard !cleanHost.isEmpty else { continue }
                    updated.blockedResourceCount += count
                    if updated.blockedResourceHosts[cleanHost] != nil || updated.blockedResourceHosts.count < 64 {
                        updated.blockedResourceHosts[cleanHost, default: 0] += count
                    }
                }
            }
            if updated != pageShieldStats {
                pageShieldStats = updated
            }
        case "pickerState":
            let rawMode = (body["mode"] as? String) ?? ""
            guard rawMode != "none", let parsedMode = ElementPickerMode(rawValue: rawMode) else {
                activeElementPickerMode = nil
                elementPickerState = nil
                return
            }
            activeElementPickerMode = parsedMode
            elementPickerState = ElementPickerState(
                mode: parsedMode,
                selector: (body["selector"] as? String) ?? "",
                matchCount: (body["matchCount"] as? NSNumber)?.intValue ?? 0,
                canStepParent: (body["canStepParent"] as? Bool) ?? false,
                canStepChild: (body["canStepChild"] as? Bool) ?? false,
                zappedCount: (body["zappedCount"] as? NSNumber)?.intValue ?? 0
            )
        case "pickerCommit":
            guard let frameInfo, frameInfo.isMainFrame else { return }
            let committedMatchCount = max(1, elementPickerState?.matchCount ?? 1)
            activeElementPickerMode = nil
            elementPickerState = nil
            let rawSelector = ((body["selector"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let originHost = Self.normalizedOriginHost(frameInfo.securityOrigin.host)
            let rawHost = originHost.isEmpty ? activeRuleMatchHost : originHost
            guard !rawSelector.isEmpty,
                  let normalizedHost = contentBlocker.normalizeRuleMatchHost(rawHost),
                  !normalizedHost.isEmpty else {
                return
            }
            let ruleLine = "\(normalizedHost)##\(rawSelector)"
            var updated = pageShieldStats
            updated.hiddenCosmeticCount += committedMatchCount
            pageShieldStats = updated
            let blocker = contentBlocker
            Task { @MainActor in
                _ = await blocker.appendUserRule(ruleLine)
            }
        case "pwFieldFocus":
            guard let frameInfo, frameInfo.isMainFrame else { return }
            let focused = (body["focused"] as? Bool) ?? false
            isPasswordFieldFocused = focused
            if focused, let url = backingWebView?.url, PasswordVaultUtilities.isSecureCredentialOrigin(url) {
                refreshMatchingSavedPasswords(for: url)
            }
        case "pwSubmitted":
            guard !isPrivate else { return }
            guard let frameInfo, frameInfo.isMainFrame else { return }
            guard let originURL = Self.originURL(from: frameInfo.securityOrigin),
                  PasswordVaultUtilities.isSecureCredentialOrigin(originURL),
                  let password = body["password"] as? String,
                  !password.isEmpty else {
                return
            }
            let username = (body["username"] as? String) ?? ""
            let title = (body["title"] as? String) ?? pageTitle
            let targetProfile = passwordVaultProfileID
            Task { @MainActor [weak self] in
                let offer = await PasswordVaultStore.shared.evaluateSubmittedLogin(
                    profileID: targetProfile,
                    originURL: originURL,
                    pageTitle: title,
                    username: username,
                    password: password
                )
                guard let self, let offer else { return }
                self.pendingPasswordSaveOffer = offer
            }
        default:
            break
        }
    }

    public func refreshMatchingSavedPasswords(for url: URL? = nil, vault: PasswordVaultStore = .shared) {
        let targetURL = url ?? backingWebView?.url
        guard let targetURL, PasswordVaultUtilities.isSecureCredentialOrigin(targetURL) else {
            if !matchingSavedPasswords.isEmpty {
                matchingSavedPasswords = []
            }
            return
        }
        let targetProfile = passwordVaultProfileID
        let expectedHost = targetURL.host()?.lowercased()
        Task { @MainActor [weak self] in
            let matches = await vault.matchingEntries(forURL: targetURL, profileID: targetProfile)
            guard let self else { return }
            if let liveHost = self.backingWebView?.url?.host()?.lowercased(),
               let expectedHost, liveHost != expectedHost {
                return
            }
            if self.matchingSavedPasswords != matches {
                self.matchingSavedPasswords = matches
            }
        }
    }

    @discardableResult
    public func autofillPassword(entry: SavedPasswordEntry, vault: PasswordVaultStore = .shared) async -> Bool {
        guard let wv = backingWebView,
              let currentURL = wv.url,
              PasswordVaultUtilities.isSecureCredentialOrigin(currentURL) else {
            return false
        }
        let validMatches = await vault.matchingEntries(forURL: currentURL, profileID: entry.profileID)
        guard validMatches.contains(where: { $0.id == entry.id }) else {
            return false
        }
        guard let plaintext = await vault.decryptPassword(entryID: entry.id, profileID: entry.profileID),
              !plaintext.isEmpty else {
            return false
        }
        let script = "return window.__dysprosiumFillCredentials ? window.__dysprosiumFillCredentials(u, p) : null;"
        do {
            let rawResult = try await wv.callAsyncJavaScript(
                script,
                arguments: ["u": entry.username, "p": plaintext],
                in: nil,
                contentWorld: .defaultClient
            ) as? [String: Any]
            let filled = (rawResult?["filledPassword"] as? Bool == true) || (rawResult?["filledUsername"] as? Bool == true)
            if filled {
                vault.touchLastUsed(entryID: entry.id, profileID: entry.profileID)
                isPasswordFieldFocused = false
            }
            return filled
        } catch {
            return false
        }
    }

    public func acceptPendingPasswordSave(vault: PasswordVaultStore = .shared) async {
        guard let offer = pendingPasswordSaveOffer else { return }
        pendingPasswordSaveOffer = nil
        _ = await vault.saveCredential(
            id: offer.existingEntryID,
            profileID: offer.profileID,
            siteHost: offer.siteHost,
            originURL: offer.originURL,
            title: offer.pageTitle,
            username: offer.username,
            password: offer.password
        )
        refreshMatchingSavedPasswords(vault: vault)
    }

    public func neverSavePendingPasswordHost(vault: PasswordVaultStore = .shared) async {
        guard let offer = pendingPasswordSaveOffer else { return }
        pendingPasswordSaveOffer = nil
        await vault.markHostNeverSave(offer.siteHost, profileID: offer.profileID)
    }

    public func dismissPendingPasswordSave() {
        pendingPasswordSaveOffer = nil
    }

    #if targetEnvironment(macCatalyst)
    private func installMacContextMenuInteraction(on wv: WKWebView) {
        let targetView: UIView = wv.scrollView.subviews.first(where: {
            String(describing: type(of: $0)).contains("WKContentView")
        }) ?? wv
        let bridge = MacWebViewContextMenuBridge(session: self)
        let interaction = UIContextMenuInteraction(delegate: bridge)
        targetView.addInteraction(interaction)
        self.macContextMenuBridge = bridge
        self.macContextMenuInteraction = interaction
        self.macContextMenuHostView = targetView
    }
    #endif

    // MARK: - Private Security, Download & Context-Menu Helpers

    private static func filterNonDuplicateSuggestedActions(_ actions: [UIMenuElement]) -> [UIMenuElement] {
        let duplicateIdentifierSubstrings = [
            "WKElementActionTypeOpen",
            "WKElementActionTypeCopy",
            "WKElementActionTypeShare",
            "WKElementActionTypeDownload"
        ]
        let duplicateTitles: Set<String> = [
            "open",
            "open link",
            "open in new tab",
            "open in background",
            "copy",
            "copy link",
            "copy link url",
            "share",
            "share...",
            "share…",
            "share link",
            "download linked file"
        ]

        var kept: [UIMenuElement] = []
        for element in actions {
            if let action = element as? UIAction {
                let idRaw = action.identifier.rawValue
                let isDupIdentifier = duplicateIdentifierSubstrings.contains { idRaw.contains($0) }
                let lowerTitle = action.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if isDupIdentifier || duplicateTitles.contains(lowerTitle) {
                    continue
                }
                kept.append(action)
            } else if let submenu = element as? UIMenu {
                let filteredChildren = filterNonDuplicateSuggestedActions(submenu.children)
                if !filteredChildren.isEmpty {
                    kept.append(submenu.replacingChildren(filteredChildren))
                }
            } else {
                kept.append(element)
            }
        }
        return kept
    }

    nonisolated private static func isPrivateOrLANHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if host == "::1" {
            return true
        }
        if host.contains(":"),
           (host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")) {
            return true
        }

        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber),
                  let val = Int(part), (0...255).contains(val) else {
                return false
            }
            octets.append(val)
        }
        let a = octets[0], b = octets[1]
        if a == 127 || a == 10 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        if a == 169 && b == 254 { return true }
        return false
    }

    nonisolated private static func leafCertificateFingerprint(for trust: SecTrust, host: String) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            return nil
        }
        let data = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(host.lowercased()):\(hex)"
    }

    nonisolated private static func isAttachmentContentDisposition(_ header: String?) -> Bool {
        guard let header else { return false }
        return header.lowercased().contains("attachment")
    }

    nonisolated private static func parseContentDispositionFilename(_ header: String?) -> String? {
        guard let header, !header.isEmpty else { return nil }
        let segments = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        // Prefer RFC 5987 `filename*=UTF-8''...` over plain `filename=...`
        for segment in segments {
            let lower = segment.lowercased()
            if lower.hasPrefix("filename*=") {
                var value = String(segment.dropFirst("filename*=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if let quoteRange = value.range(of: "''") {
                    value = String(value[quoteRange.upperBound...])
                }
                let decoded = value.removingPercentEncoding ?? value
                let sanitized = sanitizeFilenameComponent(decoded, fallback: "", maxLength: 160)
                if !sanitized.isEmpty { return sanitized }
            }
        }
        for segment in segments {
            let lower = segment.lowercased()
            if lower.hasPrefix("filename=") {
                let raw = String(segment.dropFirst("filename=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                let decoded = raw.removingPercentEncoding ?? raw
                let sanitized = sanitizeFilenameComponent(decoded, fallback: "", maxLength: 160)
                if !sanitized.isEmpty { return sanitized }
            }
        }
        return nil
    }

    nonisolated private static func sanitizeFilenameComponent(
        _ raw: String,
        fallback: String,
        maxLength: Int
    ) -> String {
        let leaf = (raw as NSString).lastPathComponent
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(min(leaf.unicodeScalars.count, maxLength))
        for scalar in leaf.unicodeScalars {
            if scalar.value < 32 || scalar.value == 127 { continue }
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                scalars.append("-")
            } else {
                scalars.append(scalar)
            }
        }
        var cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count > maxLength {
            cleaned = String(cleaned.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? fallback : cleaned
    }

    private func uniqueDownloadDestinationURL(suggestedFilename: String) -> URL {
        let dir = LiveContainerEnvironment.downloadsDirectory
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let cleanName = Self.sanitizeFilenameComponent(suggestedFilename, fallback: "download", maxLength: 160)
        let nsName = cleanName as NSString
        let rawExt = nsName.pathExtension
        let hasExt = !rawExt.isEmpty && rawExt.count <= 12 && nsName.deletingPathExtension != ""
        let stem = hasExt ? nsName.deletingPathExtension : cleanName
        let ext = hasExt ? rawExt : ""

        let reservedPaths = Set(wkDownloadDestinations.values.map { $0.standardizedFileURL.path })
        let baseCandidate = dir.appendingPathComponent(cleanName, isDirectory: false)
        if !fm.fileExists(atPath: baseCandidate.path),
           !reservedPaths.contains(baseCandidate.standardizedFileURL.path) {
            return baseCandidate
        }

        for index in 2...9999 {
            let nextName = hasExt ? "\(stem) (\(index)).\(ext)" : "\(stem) (\(index))"
            let candidate = dir.appendingPathComponent(nextName, isDirectory: false)
            if !fm.fileExists(atPath: candidate.path),
               !reservedPaths.contains(candidate.standardizedFileURL.path) {
                return candidate
            }
        }

        let uniqueSuffix = UUID().uuidString.prefix(8)
        let fallbackName = hasExt ? "\(stem)-\(uniqueSuffix).\(ext)" : "\(stem)-\(uniqueSuffix)"
        return dir.appendingPathComponent(fallbackName, isDirectory: false)
    }
}

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: CleanroomWebKitSession?

    init(target: CleanroomWebKitSession) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any] else { return }
        let frameInfo = message.frameInfo
        target?.handleInterceptedPayload(dict, frameInfo: frameInfo)
    }
}

private final class WeakClientBridgeMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: CleanroomWebKitSession?

    init(target: CleanroomWebKitSession) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any] else { return }
        let frameInfo = message.frameInfo
        target?.handleClientBridgePayload(dict, frameInfo: frameInfo)
    }
}

#if targetEnvironment(macCatalyst)
@MainActor
private final class MacWebViewContextMenuBridge: NSObject, UIContextMenuInteractionDelegate {
    weak var session: CleanroomWebKitSession?

    init(session: CleanroomWebKitSession) {
        self.session = session
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let session,
              let wv = session.liveWebViewIfLoaded,
              let hit = session.macHoverContextHit,
              (Date.timeIntervalSinceReferenceDate - hit.updatedAt) < 15.0 else {
            return nil
        }
        if let rect = hit.cssRect, let interactionView = interaction.view {
            let ptInWV = interactionView.convert(location, to: wv)
            let zoom = max(0.25, wv.pageZoom)
            let cssPt = CGPoint(
                x: (ptInWV.x - wv.scrollView.adjustedContentInset.left) / zoom,
                y: (ptInWV.y - wv.scrollView.adjustedContentInset.top) / zoom
            )
            if !rect.insetBy(dx: -18, dy: -18).contains(cssPt) {
                return nil
            }
        }
        return session.makeLinkContextMenuConfiguration(
            linkURL: hit.linkURL,
            imageURL: hit.imageURL,
            includeSuggestedActions: false
        )
    }
}
#endif

@MainActor
private final class WeakDarkFetchMessageProxy: NSObject, WKScriptMessageHandlerWithReply {
    weak var target: CleanroomWebKitSession?

    init(target: CleanroomWebKitSession) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let dict = message.body as? [String: Any],
              let urlString = dict["url"] as? String else {
            return (["ok": false, "status": 400], nil)
        }
        guard let permit = target?.beginDarkStylesheetFetch() else {
            return (["ok": false, "status": 403], nil)
        }
        guard permit.allowed else {
            return (["ok": false, "status": permit.status], nil)
        }
        defer {
            target?.endDarkStylesheetFetch(sessionGeneration: permit.sessionGeneration)
        }
        let reply = await DarkReaderEngine.shared.handleCrossOriginStylesheetFetch(
            urlString: urlString,
            isPrivate: permit.isPrivate
        )
        return (reply, nil)
    }
}
