import Foundation

/// Explicit, single-source-of-truth lifecycle state for a browser tab.
public enum TabLifecycleState: String, Equatable, Sendable {
    /// Start page or blank tab with no allocated `WKWebView` or pending URL.
    case empty
    /// Deferred URL (and optional persisted `interactionState`) staged with zero `WKWebView` allocated yet.
    case deferred
    /// Live `WKWebView` (or live `PDFTabDocument`) currently allocated in memory.
    /// Inactive live tabs are detached from the window hierarchy so WebKit auto-throttles JS/GPU.
    case active
    /// Previously live tab whose `WKWebView` was released after capturing `interactionState`.
    case hibernated

    /// True whenever switching to this tab will allocate a `WKWebView` and restore/load its page.
    public var isSleeping: Bool {
        self == .hibernated || self == .deferred
    }
}

/// User-selectable tab memory and caching policy persisted across launches and sibling LiveContainer hosts.
public enum TabMemoryMode: String, CaseIterable, Identifiable, Sendable {
    /// Platform-aware default: generous live pool + background link preloading on macOS Catalyst;
    /// compact Jetsam-safe pool on iOS/iPadOS.
    case balanced
    /// Aggressive memory reclamation with lower caps, shorter idle sleep timeouts, and deferred background opens.
    case saver
    /// High live cap with automatic idle-time hibernation disabled (OS memory warnings are still respected).
    case performance

    public var id: String { rawValue }

    public static let defaultsKey = "dysprosium.tabMemoryMode"

    public static var persistedCurrent: TabMemoryMode {
        guard let raw = LiveContainerEnvironment.sharedDefaults.string(forKey: defaultsKey),
              let mode = TabMemoryMode(rawValue: raw) else {
            return .balanced
        }
        return mode
    }

    public var title: String {
        switch self {
        case .balanced:
            return L("Balanced")
        case .saver:
            return L("Memory Saver")
        case .performance:
            return L("Keep Live")
        }
    }
}

/// Resolved numeric tab-caching budget derived deterministically from platform, physical RAM, and `TabMemoryMode`.
public struct TabCachingBudget: Equatable, Sendable {
    /// Maximum simultaneous live `WKWebView` instances across all profiles + Private combined.
    public let maxLiveWebViews: Int
    /// Maximum live `WKWebView` instances retained in profiles other than the currently active bucket.
    public let maxInactiveProfileLiveWebViews: Int
    /// Live `WKWebView` cap enforced under an OS memory pressure warning.
    public let aggressiveMemoryWarningCap: Int
    /// Idle background duration after which an unpinned, non-exempt tab automatically hibernates (`nil` = disabled).
    public let idleHibernationInterval: TimeInterval?
    /// When true and `liveWebViewCount < maxLiveWebViews`, background-opened tabs (`⌘+Click`/middle-click)
    /// allocate a muted, throttled `WKWebView` and preload immediately instead of deferring until clicked.
    public let preloadBackgroundTabs: Bool
    /// Maximum duration a `window.open` / `target="_blank"` opener tab stays protected from LRU eviction
    /// so OAuth popups complete reliably without permanently locking parent tabs.
    public let maxProtectedOpenerAge: TimeInterval
    /// Per-tab byte ceiling when persisting serialized `WKWebView.interactionState` into SQLite.
    public let maxPersistedInteractionStateBytes: Int

    public static let defaultMaxProtectedOpenerAge: TimeInterval = 120
    public static let defaultMaxPersistedInteractionStateBytes: Int = 512 * 1024

    public init(
        maxLiveWebViews: Int,
        maxInactiveProfileLiveWebViews: Int,
        aggressiveMemoryWarningCap: Int,
        idleHibernationInterval: TimeInterval?,
        preloadBackgroundTabs: Bool,
        maxProtectedOpenerAge: TimeInterval = TabCachingBudget.defaultMaxProtectedOpenerAge,
        maxPersistedInteractionStateBytes: Int = TabCachingBudget.defaultMaxPersistedInteractionStateBytes
    ) {
        self.maxLiveWebViews = max(1, maxLiveWebViews)
        self.maxInactiveProfileLiveWebViews = max(0, maxInactiveProfileLiveWebViews)
        self.aggressiveMemoryWarningCap = max(1, aggressiveMemoryWarningCap)
        self.idleHibernationInterval = idleHibernationInterval
        self.preloadBackgroundTabs = preloadBackgroundTabs
        self.maxProtectedOpenerAge = max(0, maxProtectedOpenerAge)
        self.maxPersistedInteractionStateBytes = max(0, maxPersistedInteractionStateBytes)
    }

    public static func resolve(
        mode: TabMemoryMode,
        isMacCatalyst: Bool,
        physicalMemoryBytes: UInt64
    ) -> TabCachingBudget {
        // Round to nearest GiB so iOS/iPadOS devices with ~7.5–7.8 GiB usable RAM after kernel/GPU
        // carveouts classify accurately into the 8 GB tier instead of truncating down to 7.
        let gib = (physicalMemoryBytes + 512 * 1024 * 1024) / (1024 * 1024 * 1024)
        if isMacCatalyst {
            switch mode {
            case .saver:
                return TabCachingBudget(
                    maxLiveWebViews: 8,
                    maxInactiveProfileLiveWebViews: 2,
                    aggressiveMemoryWarningCap: 2,
                    idleHibernationInterval: 10 * 60,
                    preloadBackgroundTabs: false
                )
            case .balanced:
                let liveCap = gib >= 32 ? 28 : (gib >= 16 ? 20 : 14)
                let inactiveCap = gib >= 32 ? 8 : (gib >= 16 ? 6 : 4)
                return TabCachingBudget(
                    maxLiveWebViews: liveCap,
                    maxInactiveProfileLiveWebViews: inactiveCap,
                    aggressiveMemoryWarningCap: 4,
                    idleHibernationInterval: 30 * 60,
                    preloadBackgroundTabs: true
                )
            case .performance:
                let liveCap = gib >= 32 ? 48 : (gib >= 16 ? 36 : 24)
                let inactiveCap = gib >= 32 ? 16 : 10
                return TabCachingBudget(
                    maxLiveWebViews: liveCap,
                    maxInactiveProfileLiveWebViews: inactiveCap,
                    aggressiveMemoryWarningCap: 6,
                    idleHibernationInterval: nil,
                    preloadBackgroundTabs: true
                )
            }
        } else {
            switch mode {
            case .saver:
                return TabCachingBudget(
                    maxLiveWebViews: 3,
                    maxInactiveProfileLiveWebViews: 0,
                    aggressiveMemoryWarningCap: 1,
                    idleHibernationInterval: 5 * 60,
                    preloadBackgroundTabs: false
                )
            case .balanced:
                let liveCap = gib >= 8 ? 6 : 4
                return TabCachingBudget(
                    maxLiveWebViews: liveCap,
                    maxInactiveProfileLiveWebViews: 1,
                    aggressiveMemoryWarningCap: 1,
                    idleHibernationInterval: 15 * 60,
                    preloadBackgroundTabs: false
                )
            case .performance:
                let liveCap = gib >= 8 ? 10 : 6
                return TabCachingBudget(
                    maxLiveWebViews: liveCap,
                    maxInactiveProfileLiveWebViews: 2,
                    aggressiveMemoryWarningCap: 2,
                    idleHibernationInterval: nil,
                    preloadBackgroundTabs: false
                )
            }
        }
    }

    public static func current(mode: TabMemoryMode) -> TabCachingBudget {
        #if targetEnvironment(macCatalyst)
        let isMac = true
        #else
        let isMac = false
        #endif
        return resolve(
            mode: mode,
            isMacCatalyst: isMac,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory
        )
    }
}
