import SwiftUI

/// Pure 3-Tab Root Workspace built against iOS 27.2 SDK (`iphone_duo_27_2` / `iPhone19,4`):
/// 1. `Browser`: Edge-to-edge Cleanroom Ad-Shielded Browser & Live Media Radar
/// 2. `Downloads`: Unified Multi-Lane Active Transfers + In-App File Manager (`42.5% / 57.5%` fold-aware split)
/// 3. `Engine`: Lanthanide Design Token Studio, Filter Subscriptions & Runtime Diagnostics
public struct RootWorkspaceView: View {
    public enum WorkspaceTab: Hashable {
        case browser
        case downloads
        case engine
    }

    @Environment(\.dysprosiumTokens) private var tokens
    @Environment(\.usesPadBottomWorkspaceDock) private var usesPadBottomWorkspaceDock

    @Bindable var scheduler: TransferScheduler
    @Binding var incomingLocalPDFURL: URL?

    @State private var activeTab: WorkspaceTab = .browser
    @State private var browserStore = CleanroomBrowserStore()
    @State private var downloadsSelection: DownloadsSelection?
    @State private var isBrowserImmersiveHidden: Bool = false

    public init(
        scheduler: TransferScheduler,
        incomingLocalPDFURL: Binding<URL?> = .constant(nil)
    ) {
        self.scheduler = scheduler
        self._incomingLocalPDFURL = incomingLocalPDFURL
    }

    public var body: some View {
        platformRootWorkspace
            .background {
                sharedWorkspaceKeyboardShortcuts
            }
            .onChange(of: incomingLocalPDFURL) { _, incoming in
            guard let incoming else { return }
            incomingLocalPDFURL = nil
            browserStore.openLocalPDFTab(fileURL: incoming, copyIfExternalSecurityScoped: true)
            activeTab = .browser
        }
        .onAppear {
            if let incoming = incomingLocalPDFURL {
                incomingLocalPDFURL = nil
                browserStore.openLocalPDFTab(fileURL: incoming, copyIfExternalSecurityScoped: true)
                activeTab = .browser
            }
            let targetScheduler = scheduler
            browserStore.onScrubTransferAuthData = { [weak targetScheduler] profileID in
                targetScheduler?.scrubPersistedAuthDataAndOrphanedStaging(matchingProfileID: profileID)
            }
            browserStore.activeTransferIDsProvider = { [weak targetScheduler] in
                Set(
                    (targetScheduler?.jobs ?? [])
                        .filter {
                            $0.lifecycle == .downloading
                                || $0.lifecycle == .queued
                                || $0.lifecycle == .resolving
                                || $0.lifecycle == .muxing
                                || $0.lifecycle == .paused
                        }
                        .map(\.id)
                )
            }
            #if DEBUG
            if let initialTab = ProcessInfo.processInfo.environment["DYSPROSIUM_INITIAL_TAB"] {
                switch initialTab {
                case "transfers", "downloads": activeTab = .downloads
                case "engine": activeTab = .engine
                default: activeTab = .browser
                }
            }
            if let localPDFPath = ProcessInfo.processInfo.environment["DYSPROSIUM_OPEN_LOCAL_PDF"],
               !localPDFPath.isEmpty {
                let pdfURL = URL(fileURLWithPath: localPDFPath)
                if FileManager.default.fileExists(atPath: pdfURL.path) {
                    browserStore.openLocalPDFTab(fileURL: pdfURL, displayTitle: pdfURL.lastPathComponent)
                    activeTab = .browser
                }
            }
            if let browserTarget = ProcessInfo.processInfo.environment["DYSPROSIUM_OPEN_BROWSER_URL"],
               !browserTarget.isEmpty {
                browserStore.activeSession.load(urlString: browserTarget)
                activeTab = .browser
                if ProcessInfo.processInfo.environment["DYSPROSIUM_AUTO_DOWNLOAD_SNIFFED"] == "1" {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(7))
                        let sess = browserStore.activeSession
                        if let grp = sess.mediaGroups.first, let chosen = grp.selectedVariant {
                            let job = scheduler.enqueue(
                                url: chosen.url,
                                pairedAudioURL: chosen.pairedAudioURL,
                                pairedAudioBytes: chosen.pairedAudioBytes,
                                expectedTotalBytes: chosen.exactOrEstimatedBytes,
                                siteDomainOverride: grp.sourceDomain,
                                lanes: scheduler.defaultLanesPerTransfer,
                                headers: chosen.headers,
                                suggestedTitle: grp.outputFilename(),
                                preloadedManifestText: chosen.preloadedManifestText
                            )
                            downloadsSelection = .activeTransfer(job.id)
                        }
                    }
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private var platformRootWorkspace: some View {
        #if targetEnvironment(macCatalyst)
        MacDesktopWorkspaceView(
            scheduler: scheduler,
            browserStore: browserStore,
            activeTab: $activeTab,
            downloadsSelection: $downloadsSelection
        )
        #else
        if usesPadBottomWorkspaceDock {
            padBottomDockWorkspace
        } else {
            phoneTabViewWorkspace
        }
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    @ViewBuilder
    private var phoneTabViewWorkspace: some View {
        TabView(selection: $activeTab) {
            Tab(L("Browser"), systemImage: "safari", value: .browser) {
                NavigationStack {
                    CleanroomBrowserWorkspaceView(
                        browserStore: browserStore,
                        scheduler: scheduler,
                        defaultLanes: scheduler.defaultLanesPerTransfer,
                        onJumpToTransfer: { maybeID in
                            if let maybeID {
                                downloadsSelection = .activeTransfer(maybeID)
                            }
                            activeTab = .downloads
                        },
                        onOpenDownloadsTab: {
                            activeTab = .downloads
                        },
                        onImmersiveHiddenChange: { hidden in
                            withAnimation(.easeInOut(duration: 0.22)) {
                                isBrowserImmersiveHidden = hidden
                            }
                        }
                    )
                    .navigationBarTitleDisplayMode(.inline)
                }
            }

            Tab(L("Downloads"), systemImage: "arrow.down.circle", value: .downloads) {
                NavigationStack {
                    LibraryVaultView(
                        scheduler: scheduler,
                        selection: $downloadsSelection,
                        selectedLanes: $scheduler.defaultLanesPerTransfer,
                        onOpenWebURLInBrowser: { webURL in
                            browserStore.activeSession.load(urlString: webURL.absoluteString)
                            activeTab = .browser
                        },
                        onOpenLocalPDFInBrowser: { pdfURL, title in
                            browserStore.openLocalPDFTab(fileURL: pdfURL, displayTitle: title)
                            activeTab = .browser
                        }
                    )
                    .navigationTitle(L("Downloads"))
                    .toolbarTitleDisplayMode(.inlineLarge)
                }
            }
            .badge(scheduler.activeTransferCount)

            Tab(L("Engine"), systemImage: "cpu", value: .engine) {
                NavigationStack {
                    EngineStatusView(scheduler: scheduler, browserStore: browserStore)
                        .navigationTitle(L("Engine & Host"))
                        .toolbarTitleDisplayMode(.inlineLarge)
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .statusBarHidden(activeTab == .browser && isBrowserImmersiveHidden)
        .animation(.easeInOut(duration: 0.22), value: activeTab == .browser && isBrowserImmersiveHidden)
    }

    /// iPadOS bottom-dock shell keeping `Browser · Downloads · Engine` anchored at the bottom edge
    /// instead of iPadOS 18+/27's top-floating `TabView` pill, leaving the top edge clear for the
    /// floating omnibox while keeping `WKWebView` persistently mounted across workspace switches.
    @ViewBuilder
    private var padBottomDockWorkspace: some View {
        let shouldHideDock = (activeTab == .browser && isBrowserImmersiveHidden)
        ZStack(alignment: .bottom) {
            ZStack {
                NavigationStack {
                    CleanroomBrowserWorkspaceView(
                        browserStore: browserStore,
                        scheduler: scheduler,
                        defaultLanes: scheduler.defaultLanesPerTransfer,
                        onJumpToTransfer: { maybeID in
                            if let maybeID {
                                downloadsSelection = .activeTransfer(maybeID)
                            }
                            activeTab = .downloads
                        },
                        onOpenDownloadsTab: {
                            activeTab = .downloads
                        },
                        onImmersiveHiddenChange: { hidden in
                            withAnimation(.easeInOut(duration: 0.22)) {
                                isBrowserImmersiveHidden = hidden
                            }
                        },
                        isWorkspaceVisible: activeTab == .browser,
                        onRequestActivateBrowser: {
                            activeTab = .browser
                        }
                    )
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge: .bottom) {
                        Color.clear.frame(height: 58)
                    }
                }
                .opacity(activeTab == .browser ? 1 : 0)
                .allowsHitTesting(activeTab == .browser)
                .accessibilityHidden(activeTab != .browser)

                if activeTab == .downloads {
                    NavigationStack {
                        LibraryVaultView(
                            scheduler: scheduler,
                            selection: $downloadsSelection,
                            selectedLanes: $scheduler.defaultLanesPerTransfer,
                            onOpenWebURLInBrowser: { webURL in
                                browserStore.activeSession.load(urlString: webURL.absoluteString)
                                activeTab = .browser
                            },
                            onOpenLocalPDFInBrowser: { pdfURL, title in
                                browserStore.openLocalPDFTab(fileURL: pdfURL, displayTitle: title)
                                activeTab = .browser
                            }
                        )
                        .navigationTitle(L("Downloads"))
                        .toolbarTitleDisplayMode(.inlineLarge)
                        .safeAreaInset(edge: .bottom) {
                            Color.clear.frame(height: 62)
                        }
                    }
                    .background(Color(.systemGroupedBackground))
                } else if activeTab == .engine {
                    NavigationStack {
                        EngineStatusView(scheduler: scheduler, browserStore: browserStore)
                            .navigationTitle(L("Engine & Host"))
                            .toolbarTitleDisplayMode(.inlineLarge)
                            .safeAreaInset(edge: .bottom) {
                                Color.clear.frame(height: 62)
                            }
                    }
                    .background(Color(.systemGroupedBackground))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            FloatingWorkspaceModeDock(
                activeWorkspaceTab: $activeTab,
                activeTransferCount: scheduler.activeTransferCount,
                accent: tokens.accent,
                sizing: .padTouch
            )
            .padding(.bottom, 6)
            .offset(y: shouldHideDock ? 88 : 0)
            .opacity(shouldHideDock ? 0 : 1)
            .allowsHitTesting(!shouldHideDock)
            .accessibilityHidden(shouldHideDock)
            .animation(.easeInOut(duration: 0.22), value: shouldHideDock)
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    #endif

    /// Hardware-keyboard shortcuts shared across Mac Catalyst, iPadOS Magic Keyboard, and iOS.
    @ViewBuilder
    private var sharedWorkspaceKeyboardShortcuts: some View {
        Group {
            #if !targetEnvironment(macCatalyst)
            Button(L("New Tab")) {
                browserStore.openNewTab(isPrivate: browserStore.activeSession.isPrivate, activate: true)
                activeTab = .browser
            }
            .keyboardShortcut("t", modifiers: .command)

            Button(L("New Private Tab")) {
                browserStore.openNewTab(isPrivate: true, activate: true)
                activeTab = .browser
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button(L("Reopen Closed Tab")) {
                _ = browserStore.reopenLastClosedTab()
                activeTab = .browser
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            #endif

            Button(L("Previous Tab")) {
                browserStore.switchToAdjacentTab(delta: -1)
                activeTab = .browser
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])

            Button(L("Next Tab")) {
                browserStore.switchToAdjacentTab(delta: 1)
                activeTab = .browser
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])

            Button(L("Downloads")) {
                activeTab = (activeTab == .downloads) ? .browser : .downloads
            }
            .keyboardShortcut("l", modifiers: [.command, .option])

            Button(L("Engine & Host")) {
                activeTab = (activeTab == .engine) ? .browser : .engine
            }
            .keyboardShortcut(",", modifiers: .command)

            ForEach(1...9, id: \.self) { digit in
                Button("Tab \(digit)") {
                    selectTabByOneBasedIndex(digit)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(digit)")), modifiers: .command)
            }
        }
        .labelsHidden()
        .frame(width: 0, height: 0)
        .opacity(0.001)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func selectTabByOneBasedIndex(_ index: Int) {
        let active = browserStore.activeSession
        let tabs: [CleanroomWebKitSession]
        if active.isPrivate {
            tabs = browserStore.privateTabs
        } else {
            let pid = active.profileID ?? browserStore.activeProfileID
            let matching = browserStore.tabs(forProfileID: pid)
            tabs = matching.isEmpty ? browserStore.tabs : matching
        }
        guard !tabs.isEmpty else { return }
        let target: CleanroomWebKitSession
        if index == 9 {
            target = tabs[tabs.count - 1]
        } else {
            let clamped = index - 1
            guard tabs.indices.contains(clamped) else { return }
            target = tabs[clamped]
        }
        browserStore.switchToTab(id: target.id)
        activeTab = .browser
    }
}

// MARK: - Shared Floating Bottom 3-Pill Liquid Glass Dock (iPadOS & macOS Catalyst)

struct FloatingWorkspaceModeDock: View {
    enum Sizing {
        case desktopCompact
        case padTouch

        var pillHeight: CGFloat {
            switch self {
            case .desktopCompact: return 34
            case .padTouch: return 44
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .desktopCompact: return 14
            case .padTouch: return 16
            }
        }

        var iconSize: CGFloat {
            switch self {
            case .desktopCompact: return 12.5
            case .padTouch: return 14.5
            }
        }

        var labelSize: CGFloat {
            switch self {
            case .desktopCompact: return 12
            case .padTouch: return 13.5
            }
        }

        var pillSpacing: CGFloat { 8 }
    }

    @Binding var activeWorkspaceTab: RootWorkspaceView.WorkspaceTab
    let activeTransferCount: Int
    let accent: Color
    let sizing: Sizing

    var body: some View {
        GlassEffectContainer(spacing: sizing.pillSpacing) {
            HStack(spacing: sizing.pillSpacing) {
                FloatingWorkspaceModePill(
                    title: L("Browser"),
                    systemImage: "safari",
                    isSelected: activeWorkspaceTab == .browser,
                    badgeCount: 0,
                    accent: accent,
                    sizing: sizing,
                    accessibilityID: "workspace-dock-browser"
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        activeWorkspaceTab = .browser
                    }
                }

                FloatingWorkspaceModePill(
                    title: L("Downloads"),
                    systemImage: "arrow.down.circle",
                    isSelected: activeWorkspaceTab == .downloads,
                    badgeCount: activeTransferCount,
                    accent: accent,
                    sizing: sizing,
                    accessibilityID: "workspace-dock-downloads"
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        activeWorkspaceTab = .downloads
                    }
                }
                .help(L("Downloads (⌥⌘L)"))

                FloatingWorkspaceModePill(
                    title: L("Engine"),
                    systemImage: "cpu",
                    isSelected: activeWorkspaceTab == .engine,
                    badgeCount: 0,
                    accent: accent,
                    sizing: sizing,
                    accessibilityID: "workspace-dock-engine"
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        activeWorkspaceTab = .engine
                    }
                }
                .help(L("Engine & Host (⌘,)"))
            }
        }
    }
}

private struct FloatingWorkspaceModePill: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let badgeCount: Int
    let accent: Color
    let sizing: FloatingWorkspaceModeDock.Sizing
    let accessibilityID: String
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: sizing.iconSize, weight: isSelected ? .semibold : .medium))
                Text(title)
                    .font(.system(size: sizing.labelSize, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                if badgeCount > 0 {
                    Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(accent, in: Capsule())
                }
            }
            .foregroundStyle(isSelected ? accent : Color.primary.opacity(isHovered ? 0.95 : 0.72))
            .padding(.horizontal, sizing.horizontalPadding)
            .frame(height: sizing.pillHeight)
            .glassEffect(
                isSelected ? .regular.tint(accent.opacity(0.16)).interactive() : .regular.interactive(),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityIdentifier(accessibilityID)
    }
}
