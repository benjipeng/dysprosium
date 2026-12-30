#if targetEnvironment(macCatalyst)
import Observation
import SwiftUI
import UIKit

extension Notification.Name {
    static let dysprosiumMacCloseTab = Notification.Name("com.appautomaton.dysprosium.mac.closeTab")
    static let dysprosiumMacNewTab = Notification.Name("com.appautomaton.dysprosium.mac.newTab")
    static let dysprosiumMacNewPrivateTab = Notification.Name("com.appautomaton.dysprosium.mac.newPrivateTab")
    static let dysprosiumMacReopenClosedTab = Notification.Name("com.appautomaton.dysprosium.mac.reopenClosedTab")
}

/// Exposed directly on `UIApplication` (which is always in the Mac Catalyst responder chain)
/// so menu bar `UIKeyCommand`s (`⌘T`, `⌘W`, `⇧⌘N`, `⇧⌘T`) remain enabled regardless of whether
/// focus is inside `WKWebView`, a text field, Downloads, or Engine.
extension UIApplication {
    @objc func dysprosiumHandleCloseTabCommand(_ sender: Any?) {
        if let scene = dysprosiumActiveWindowScene(),
           let keyWindow = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
           let presented = keyWindow.rootViewController?.presentedViewController {
            presented.dismiss(animated: true)
            return
        }
        NotificationCenter.default.post(name: .dysprosiumMacCloseTab, object: dysprosiumActiveWindowScene())
    }

    @objc func dysprosiumHandleNewTabCommand(_ sender: Any?) {
        NotificationCenter.default.post(name: .dysprosiumMacNewTab, object: dysprosiumActiveWindowScene())
    }

    @objc func dysprosiumHandleNewPrivateTabCommand(_ sender: Any?) {
        NotificationCenter.default.post(name: .dysprosiumMacNewPrivateTab, object: dysprosiumActiveWindowScene())
    }

    @objc func dysprosiumHandleReopenClosedTabCommand(_ sender: Any?) {
        NotificationCenter.default.post(name: .dysprosiumMacReopenClosedTab, object: dysprosiumActiveWindowScene())
    }

    private func dysprosiumActiveWindowScene() -> UIWindowScene? {
        connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
    }
}

/// Mac Catalyst application delegate overriding the system File -> Close (`⌘W`) menu bar item
/// so `⌘W` closes the active browser tab instead of closing the entire window (`⇧⌘W` closes window).
final class MacDesktopAppDelegate: UIResponder, UIApplicationDelegate {
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }

        let closeTabCommand = UIKeyCommand(
            title: L("Close Tab"),
            action: #selector(UIApplication.dysprosiumHandleCloseTabCommand(_:)),
            input: "w",
            modifierFlags: .command
        )
        let closeWindowCommand = UIKeyCommand(
            title: L("Close Window"),
            action: NSSelectorFromString("performClose:"),
            input: "w",
            modifierFlags: [.command, .shift]
        )
        let replacementCloseMenu = UIMenu(
            title: "",
            image: nil,
            identifier: .close,
            options: .displayInline,
            children: [closeTabCommand, closeWindowCommand]
        )
        builder.replace(menu: .close, with: replacementCloseMenu)

        let newTabCommand = UIKeyCommand(
            title: L("New Tab"),
            action: #selector(UIApplication.dysprosiumHandleNewTabCommand(_:)),
            input: "t",
            modifierFlags: .command
        )
        let newPrivateTabCommand = UIKeyCommand(
            title: L("New Private Tab"),
            action: #selector(UIApplication.dysprosiumHandleNewPrivateTabCommand(_:)),
            input: "n",
            modifierFlags: [.command, .shift]
        )
        let reopenClosedTabCommand = UIKeyCommand(
            title: L("Reopen Closed Tab"),
            action: #selector(UIApplication.dysprosiumHandleReopenClosedTabCommand(_:)),
            input: "t",
            modifierFlags: [.command, .shift]
        )
        let tabFileCommandsMenu = UIMenu(
            title: "",
            image: nil,
            identifier: UIMenu.Identifier("com.appautomaton.dysprosium.mac.file-tab-commands"),
            options: .displayInline,
            children: [newTabCommand, newPrivateTabCommand, reopenClosedTabCommand]
        )
        builder.insertChild(tabFileCommandsMenu, atStartOfMenu: .file)
    }
}

/// Dedicated macOS Catalyst desktop shell (Option A: native titlebar-integrated horizontal tab strip +
/// single-row browser toolbar + floating bottom 3-pill Liquid Glass workspace switcher).
/// Completely isolated inside `#if targetEnvironment(macCatalyst)` so iOS and iPhone Duo remain untouched.
struct MacDesktopWorkspaceView: View {
    @Environment(\.dysprosiumTokens) private var tokens
    @Environment(\.locale) private var locale

    @Bindable var scheduler: TransferScheduler
    @Bindable var browserStore: CleanroomBrowserStore
    @Binding var activeTab: RootWorkspaceView.WorkspaceTab
    @Binding var downloadsSelection: DownloadsSelection?

    @State private var appearanceStore = DysprosiumAppAppearanceStore.shared
    @State private var attachedWindowSceneID: ObjectIdentifier?
    @State private var isShowingTabsOverview: Bool = false
    @State private var isShowingNewProfileSheet: Bool = false
    @State private var isShowingProfilesSheet: Bool = false

    private var activeSession: CleanroomWebKitSession {
        browserStore.activeSession
    }

    private var effectiveInterfaceStyle: UIUserInterfaceStyle {
        appearanceStore.userInterfaceStyle
    }

    private var effectiveColorScheme: ColorScheme? {
        appearanceStore.preferredColorScheme
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Keep CleanroomBrowserWorkspaceView persistently mounted across workspace tab switches
            // (matching iOS UITabBarController) so WKWebView, video/WebGL, scroll position, and
            // omnibox state survive switching to Downloads or Engine.
            ZStack {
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
                    onImmersiveHiddenChange: { _ in },
                    isWorkspaceVisible: activeTab == .browser,
                    onRequestActivateBrowser: {
                        activeTab = .browser
                    }
                )
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: 54)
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
                        .navigationBarTitleDisplayMode(.inline)
                        .safeAreaInset(edge: .bottom) {
                            Color.clear.frame(height: 54)
                        }
                    }
                    .background(Color(.systemGroupedBackground))
                } else if activeTab == .engine {
                    NavigationStack {
                        EngineStatusView(scheduler: scheduler, browserStore: browserStore)
                            .navigationTitle(L("Engine & Host"))
                            .navigationBarTitleDisplayMode(.inline)
                            .safeAreaInset(edge: .bottom) {
                                Color.clear.frame(height: 54)
                            }
                    }
                    .background(Color(.systemGroupedBackground))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Floating centered 3-pill Liquid Glass mode switcher (Browser · Downloads · Engine).
            FloatingWorkspaceModeDock(
                activeWorkspaceTab: $activeTab,
                activeTransferCount: scheduler.activeTransferCount,
                accent: tokens.accent,
                sizing: .desktopCompact
            )
            .padding(.bottom, 14)
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .preferredColorScheme(effectiveColorScheme)
        .background {
            // Installs the native 3-item macOS titlebar toolbar (`[tabStrip, .flexibleSpace, tabOverview]`)
            // so tabs drag-to-reorder cleanly while `.flexibleSpace` provides genuine AppKit window dragging
            // and double-click zoom, with synchronized window appearance and unrestricted window resizing.
            MacTitlebarTabStripBridge(
                browserStore: browserStore,
                activeTab: $activeTab,
                tokens: tokens,
                locale: locale,
                interfaceStyle: effectiveInterfaceStyle,
                colorScheme: effectiveColorScheme,
                onWindowSceneAttached: { sceneID in
                    if attachedWindowSceneID != sceneID {
                        attachedWindowSceneID = sceneID
                    }
                },
                onOpenTabOverview: {
                    activeSession.capturePreviewSnapshot()
                    isShowingTabsOverview = true
                },
                onNewProfile: { isShowingNewProfileSheet = true },
                onManageProfiles: { isShowingProfilesSheet = true }
            )
            .frame(width: 0, height: 0)

            macGlobalShortcutsLayer
        }
        .onReceive(NotificationCenter.default.publisher(for: .dysprosiumMacCloseTab)) { note in
            guard matchesTargetWindowScene(note.object) else { return }
            if activeTab != .browser {
                activeTab = .browser
                return
            }
            browserStore.closeTab(id: activeSession.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: .dysprosiumMacNewTab)) { note in
            guard matchesTargetWindowScene(note.object) else { return }
            browserStore.openNewTab(isPrivate: activeSession.isPrivate, activate: true)
            activeTab = .browser
        }
        .onReceive(NotificationCenter.default.publisher(for: .dysprosiumMacNewPrivateTab)) { note in
            guard matchesTargetWindowScene(note.object) else { return }
            browserStore.openNewTab(isPrivate: true, activate: true)
            activeTab = .browser
        }
        .onReceive(NotificationCenter.default.publisher(for: .dysprosiumMacReopenClosedTab)) { note in
            guard matchesTargetWindowScene(note.object) else { return }
            _ = browserStore.reopenLastClosedTab()
            activeTab = .browser
        }
        .sheet(isPresented: $isShowingTabsOverview) {
            BrowserTabsSheet(browserStore: browserStore)
                .preferredColorScheme(effectiveColorScheme)
        }
        .sheet(isPresented: $isShowingNewProfileSheet) {
            ProfileCreationSheet(browserStore: browserStore)
                .preferredColorScheme(effectiveColorScheme)
        }
        .sheet(isPresented: $isShowingProfilesSheet) {
            ProfileManagementSheet(browserStore: browserStore)
                .preferredColorScheme(effectiveColorScheme)
        }
    }

    private func matchesTargetWindowScene(_ sender: Any?) -> Bool {
        guard let targetScene = sender as? UIWindowScene,
              let attachedWindowSceneID else {
            return true
        }
        return ObjectIdentifier(targetScene) == attachedWindowSceneID
    }

    /// Mac-only Tab Overview toggle shortcut (`⇧⌘\`); shared tab & workspace shortcuts
    /// (`⌘1..9`, `⇧⌘[`/`]`, `⌥⌘L`, `⌘,`) live once in `RootWorkspaceView` for iOS, iPadOS, and Mac parity.
    @ViewBuilder
    private var macGlobalShortcutsLayer: some View {
        Button(L("Tab Overview")) {
            activeSession.capturePreviewSnapshot()
            isShowingTabsOverview.toggle()
        }
        .keyboardShortcut("\\", modifiers: [.command, .shift])
        .labelsHidden()
        .frame(width: 0, height: 0)
        .opacity(0.001)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Titlebar-Hosted Horizontal Browser Tab Strip (`NSToolbar` + `NSUIViewToolbarItem`)

// MARK: - Persistent Observable Model for Titlebar `UIHostingController`

/// Stable observable bridge held by `MacTitlebarTabStripBridge.Coordinator` so `UIHostingController.rootView`
/// is installed once per window scene and never replaced across tab switches, drags, or resizes.
@MainActor
@Observable
final class MacTitlebarHostModel {
    let browserStore: CleanroomBrowserStore
    var activeWorkspaceTab: RootWorkspaceView.WorkspaceTab
    var tokens: DysprosiumTokens
    var locale: Locale
    var colorScheme: ColorScheme?
    var maxTabStripWidth: CGFloat

    @ObservationIgnored var onSelectWorkspaceTab: (RootWorkspaceView.WorkspaceTab) -> Void
    @ObservationIgnored var onOpenTabOverview: () -> Void
    @ObservationIgnored var onNewProfile: () -> Void
    @ObservationIgnored var onManageProfiles: () -> Void
    @ObservationIgnored var onStripLayoutChanged: ((CGFloat, Bool) -> Void)?

    init(
        browserStore: CleanroomBrowserStore,
        activeWorkspaceTab: RootWorkspaceView.WorkspaceTab,
        tokens: DysprosiumTokens,
        locale: Locale,
        colorScheme: ColorScheme?,
        maxTabStripWidth: CGFloat,
        onSelectWorkspaceTab: @escaping (RootWorkspaceView.WorkspaceTab) -> Void,
        onOpenTabOverview: @escaping () -> Void,
        onNewProfile: @escaping () -> Void,
        onManageProfiles: @escaping () -> Void
    ) {
        self.browserStore = browserStore
        self.activeWorkspaceTab = activeWorkspaceTab
        self.tokens = tokens
        self.locale = locale
        self.colorScheme = colorScheme
        self.maxTabStripWidth = maxTabStripWidth
        self.onSelectWorkspaceTab = onSelectWorkspaceTab
        self.onOpenTabOverview = onOpenTabOverview
        self.onNewProfile = onNewProfile
        self.onManageProfiles = onManageProfiles
    }

    static func maxStripWidth(forWindowWidth windowWidth: CGFloat) -> CGFloat {
        let reservedForChromeAndDrag = min(240, max(168, windowWidth * 0.22))
        return max(180, floor(windowWidth - reservedForChromeAndDrag))
    }
}

// MARK: - Titlebar-Hosted Horizontal Browser Tab Strip (`NSToolbar` + `NSUIViewToolbarItem`)

struct MacTitlebarTabStripContent: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var model: MacTitlebarHostModel

    @State private var measuredLeadingPillWidth: CGFloat = 0
    @State private var draggingTabID: UUID?
    @State private var dragStartMinX: CGFloat = 0
    @State private var dragPointerDeltaX: CGFloat = 0
    @GestureState private var activeDragGestureTabID: UUID? = nil

    private var effectiveDraggingTabID: UUID? {
        activeDragGestureTabID != nil ? draggingTabID : nil
    }

    private let tabSpacing: CGFloat = 5
    private let maxTabWidth: CGFloat = 172
    private let minTabWidth: CGFloat = 84
    private let plusButtonWidth: CGFloat = 28

    private var browserStore: CleanroomBrowserStore {
        model.browserStore
    }

    private var tokens: DysprosiumTokens {
        model.tokens
    }

    private var activeSession: CleanroomWebKitSession {
        browserStore.activeSession
    }

    private func scopedTabs(for active: CleanroomWebKitSession) -> [CleanroomWebKitSession] {
        if active.isPrivate { return browserStore.privateTabs }
        let matching = browserStore.tabs(forProfileID: active.profileID ?? browserStore.activeProfileID)
        return matching.isEmpty ? browserStore.tabs : matching
    }

    private struct StripGeometry: Equatable {
        let tabWidth: CGFloat
        let tabsTotalWidth: CGFloat
        let visibleTabsWidth: CGFloat
        let needsScroll: Bool
        let desiredStripWidth: CGFloat
    }

    private func stripGeometry(tabCount: Int, showsLeadingScopePill: Bool) -> StripGeometry {
        let count = max(1, tabCount)
        let leadingReserve: CGFloat = showsLeadingScopePill
            ? (measuredLeadingPillWidth > 10 ? measuredLeadingPillWidth + 6 : 86)
            : 0
        // Leading pad (6) + trailing pad (4) + gap before `+` (6) + `+` button (28)
        let chromeOverhead = leadingReserve + plusButtonWidth + 16
        let availableForTabs = max(minTabWidth, model.maxTabStripWidth - chromeOverhead)
        let totalSpacing = CGFloat(count - 1) * tabSpacing
        let fittedWidth = (availableForTabs - totalSpacing) / CGFloat(count)
        let tabWidth = min(maxTabWidth, max(minTabWidth, floor(fittedWidth)))
        let tabsTotalWidth = CGFloat(count) * tabWidth + totalSpacing
        let needsScroll = tabsTotalWidth > availableForTabs + 1
        let visibleTabsWidth = min(tabsTotalWidth, availableForTabs)
        let desired = min(model.maxTabStripWidth, ceil(leadingReserve + visibleTabsWidth + plusButtonWidth + 16))
        return StripGeometry(
            tabWidth: tabWidth,
            tabsTotalWidth: tabsTotalWidth,
            visibleTabsWidth: visibleTabsWidth,
            needsScroll: needsScroll,
            desiredStripWidth: max(140, desired)
        )
    }

    private func dragPartitionBounds(
        for tab: CleanroomWebKitSession,
        in currentTabs: [CleanroomWebKitSession],
        stride: CGFloat
    ) -> (minX: CGFloat, maxX: CGFloat) {
        let pinned = tab.isPinned
        let minIdx = currentTabs.firstIndex { $0.isPinned == pinned } ?? 0
        let maxIdx = currentTabs.lastIndex { $0.isPinned == pinned } ?? max(0, currentTabs.count - 1)
        return (CGFloat(minIdx) * stride, CGFloat(maxIdx) * stride)
    }

    private func activeDragOffset(for tabID: UUID, in currentTabs: [CleanroomWebKitSession], tabWidth: CGFloat) -> CGFloat {
        guard effectiveDraggingTabID == tabID,
              let currentIndex = currentTabs.firstIndex(where: { $0.id == tabID }) else {
            return 0
        }
        let stride = tabWidth + tabSpacing
        let bounds = dragPartitionBounds(for: currentTabs[currentIndex], in: currentTabs, stride: stride)
        let desiredMinX = min(max(bounds.minX, dragStartMinX + dragPointerDeltaX), bounds.maxX)
        return desiredMinX - CGFloat(currentIndex) * stride
    }

    private func handleTabDragChanged(tabID: UUID, value: DragGesture.Value, tabWidth: CGFloat) {
        let currentTabs = scopedTabs(for: activeSession)
        guard currentTabs.count > 1,
              let currentIndex = currentTabs.firstIndex(where: { $0.id == tabID }) else {
            return
        }
        let stride = tabWidth + tabSpacing

        if draggingTabID != tabID {
            draggingTabID = tabID
            dragStartMinX = CGFloat(currentIndex) * stride
            dragPointerDeltaX = value.location.x - value.startLocation.x
            if activeSession.id != tabID {
                browserStore.switchToTab(id: tabID)
            }
            model.onSelectWorkspaceTab(.browser)
        } else {
            dragPointerDeltaX = value.location.x - value.startLocation.x
        }

        let bounds = dragPartitionBounds(for: currentTabs[currentIndex], in: currentTabs, stride: stride)
        let visualMinX = min(max(bounds.minX, dragStartMinX + dragPointerDeltaX), bounds.maxX)
        let visualMidX = visualMinX + tabWidth * 0.5

        if currentIndex + 1 < currentTabs.count {
            let rightSlotMinX = CGFloat(currentIndex + 1) * stride
            if visualMidX > rightSlotMinX + tabWidth * 0.55 {
                let rightTab = currentTabs[currentIndex + 1]
                withAnimation(.interactiveSpring(response: 0.20, dampingFraction: 0.86)) {
                    _ = browserStore.moveTab(id: tabID, toSlotOf: rightTab.id)
                }
                return
            }
        }

        if currentIndex > 0 {
            let leftSlotMinX = CGFloat(currentIndex - 1) * stride
            if visualMidX < leftSlotMinX + tabWidth * 0.45 {
                let leftTab = currentTabs[currentIndex - 1]
                withAnimation(.interactiveSpring(response: 0.20, dampingFraction: 0.86)) {
                    _ = browserStore.moveTab(id: tabID, toSlotOf: leftTab.id)
                }
                return
            }
        }
    }

    private func resetTabDragState(animated: Bool) {
        guard draggingTabID != nil || dragPointerDeltaX != 0 || dragStartMinX != 0 else { return }
        if animated {
            withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.88)) {
                draggingTabID = nil
                dragPointerDeltaX = 0
                dragStartMinX = 0
            }
        } else {
            draggingTabID = nil
            dragPointerDeltaX = 0
            dragStartMinX = 0
        }
    }

    @ViewBuilder
    private func tabPills(_ tabs: [CleanroomWebKitSession], activeID: UUID, tabWidth: CGFloat) -> some View {
        let tabCount = tabs.count
        let unpinnedCount = tabs.reduce(0) { $0 + ($1.isPinned ? 0 : 1) }
        ForEach(tabs) { tab in
            let isDragging = (effectiveDraggingTabID == tab.id)
            MacDesktopTabPill(
                tab: tab,
                pillWidth: tabWidth,
                isSelected: model.activeWorkspaceTab == .browser && tab.id == activeID,
                isActiveTab: tab.id == activeID,
                tabCount: tabCount,
                canCloseOthers: unpinnedCount > (tab.isPinned ? 0 : 1),
                accent: tab.isPrivate ? tokens.privateAccent : tokens.accent,
                onSelect: {
                    if browserStore.activeTabID != tab.id {
                        browserStore.switchToTab(id: tab.id)
                    }
                    model.onSelectWorkspaceTab(.browser)
                },
                onClose: {
                    browserStore.closeTab(id: tab.id)
                },
                onNewTab: {
                    browserStore.openNewTab(isPrivate: activeSession.isPrivate, activate: true)
                    model.onSelectWorkspaceTab(.browser)
                },
                onDuplicate: {
                    browserStore.duplicateTab(id: tab.id)
                    model.onSelectWorkspaceTab(.browser)
                },
                onTogglePin: {
                    browserStore.setTabPinned(id: tab.id, pinned: !tab.isPinned)
                },
                onSleep: {
                    browserStore.hibernateTab(id: tab.id)
                },
                onWake: {
                    browserStore.wakeTab(id: tab.id, activate: false)
                },
                onCloseOthers: {
                    browserStore.closeOtherTabs(keeping: tab.id)
                }
            )
            .scaleEffect(isDragging ? 1.03 : 1.0)
            .shadow(
                color: isDragging ? Color.black.opacity(0.18) : .clear,
                radius: isDragging ? 6 : 0,
                y: isDragging ? 2 : 0
            )
            .offset(x: isDragging ? activeDragOffset(for: tab.id, in: tabs, tabWidth: tabWidth) : 0)
            .zIndex(isDragging ? 20 : 0)
            .highPriorityGesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .named("macTabStrip"))
                    .updating($activeDragGestureTabID) { _, state, _ in
                        state = tab.id
                    }
                    .onChanged { value in
                        handleTabDragChanged(tabID: tab.id, value: value, tabWidth: tabWidth)
                    }
                    .onEnded { _ in
                        resetTabDragState(animated: true)
                    },
                isEnabled: tabCount > 1
            )
            .id(tab.id)
        }
    }

    var body: some View {
        // Filter the profile and look up the active tab once per layout, never once per pill.
        let active = activeSession
        let tabs = scopedTabs(for: active)
        let geom = stripGeometry(
            tabCount: tabs.count,
            showsLeadingScopePill: active.isPrivate || browserStore.isMultiProfileEnabled
        )

        HStack(spacing: 6) {
            // Optional Private or multi-Profile scope pill.
            if active.isPrivate {
                Button {
                    if let firstRegular = browserStore.tabs(forProfileID: browserStore.activeProfileID).first {
                        browserStore.switchToTab(id: firstRegular.id)
                    } else {
                        browserStore.openNewTab(isPrivate: false, activate: true)
                    }
                    model.onSelectWorkspaceTab(.browser)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L("Private"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(tokens.privateAccent)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(tokens.privateAccent.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(L("Return to Regular Tabs"))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredLeadingPillWidth = $0 }
            } else if browserStore.isMultiProfileEnabled {
                Menu {
                    ProfileSwitcherMenuContent(
                        browserStore: browserStore,
                        selectedProfileID: browserStore.activeProfileID,
                        onNewProfile: model.onNewProfile,
                        onManageProfiles: model.onManageProfiles
                    )
                    Divider()
                    Button {
                        browserStore.openNewTab(isPrivate: true, activate: true)
                        model.onSelectWorkspaceTab(.browser)
                    } label: {
                        Label(L("New Private Tab"), systemImage: "hand.raised")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: browserStore.activeProfile.symbolName)
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(browserStore.activeProfile.localizedDisplayName)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(tokens.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(tokens.accentSubtleFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredLeadingPillWidth = $0 }
            }

            // Responsive tab strip: rendered directly without UIScrollView when all tabs fit
            // (zero gesture interference), and wrapped in a trackpad-scrollable container only
            // when tabs exceed `minTabWidth`.
            if geom.needsScroll {
                ScrollViewReader { scrollProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: tabSpacing) {
                            tabPills(tabs, activeID: active.id, tabWidth: geom.tabWidth)
                        }
                        .coordinateSpace(name: "macTabStrip")
                        .padding(.vertical, 2)
                        .frame(width: geom.tabsTotalWidth, alignment: .leading)
                    }
                    .scrollDisabled(effectiveDraggingTabID != nil)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .frame(width: geom.visibleTabsWidth, height: 30, alignment: .leading)
                    .onChange(of: active.id, initial: true) { oldID, newID in
                        guard effectiveDraggingTabID == nil else { return }
                        withAnimation(oldID == newID ? nil : .easeOut(duration: 0.18)) {
                            scrollProxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            } else {
                HStack(spacing: tabSpacing) {
                    tabPills(tabs, activeID: active.id, tabWidth: geom.tabWidth)
                }
                .coordinateSpace(name: "macTabStrip")
                .padding(.vertical, 2)
                .frame(width: geom.visibleTabsWidth, height: 30, alignment: .leading)
            }

            // Always-accessible `+` button pinned immediately after the tab strip.
            Button {
                browserStore.openNewTab(isPrivate: activeSession.isPrivate, activate: true)
                model.onSelectWorkspaceTab(.browser)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: plusButtonWidth, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(MacTopBarIconButtonStyle())
            .accessibilityLabel(L("New Tab"))
            .help(L("New Tab (⌘T)"))
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(width: geom.desiredStripWidth, height: 30, alignment: .leading)
        .tint(tokens.accent)
        .environment(\.dysprosiumTokens, tokens)
        .environment(\.locale, model.locale)
        .preferredColorScheme(model.colorScheme)
        .onChange(of: geom, initial: true) { _, layout in
            model.onStripLayoutChanged?(layout.desiredStripWidth, layout.needsScroll)
        }
        .onChange(of: tabs.map(\.id)) { _, validIDs in
            if validIDs.count <= 1 || (draggingTabID.map { !validIDs.contains($0) } ?? false) {
                resetTabDragState(animated: false)
            }
        }
        .onChange(of: activeDragGestureTabID) { _, activeID in
            if activeID == nil && draggingTabID != nil {
                resetTabDragState(animated: true)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                resetTabDragState(animated: false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            resetTabDragState(animated: false)
        }
        .onDisappear {
            resetTabDragState(animated: false)
        }
    }
}

private struct MacTitlebarOverviewButtonContent: View {
    @Bindable var model: MacTitlebarHostModel

    var body: some View {
        Button {
            model.onOpenTabOverview()
        } label: {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(MacTopBarIconButtonStyle())
        .accessibilityLabel(L("Tabs"))
        .help(L("Tab Overview (⇧⌘\\)"))
        .frame(width: 30, height: 30)
        .tint(model.tokens.accent)
        .environment(\.dysprosiumTokens, model.tokens)
        .environment(\.locale, model.locale)
        .preferredColorScheme(model.colorScheme)
    }
}

// MARK: - Native Mac Catalyst `NSToolbar` + `UISceneSizeRestrictions` + Window Appearance Bridge

struct MacTitlebarTabStripBridge: UIViewRepresentable {
    let browserStore: CleanroomBrowserStore
    @Binding var activeTab: RootWorkspaceView.WorkspaceTab
    let tokens: DysprosiumTokens
    let locale: Locale
    let interfaceStyle: UIUserInterfaceStyle
    let colorScheme: ColorScheme?
    let onWindowSceneAttached: (ObjectIdentifier) -> Void
    let onOpenTabOverview: () -> Void
    let onNewProfile: () -> Void
    let onManageProfiles: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WindowAttachObserverView {
        let view = WindowAttachObserverView()
        bindAttachHandler(on: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: WindowAttachObserverView, context: Context) {
        bindAttachHandler(on: uiView, coordinator: context.coordinator)
        let measuredWindowWidth = uiView.window.flatMap { $0.bounds.width > 100 ? $0.bounds.width : nil } ?? 720
        let model = context.coordinator.ensureHostModel(
            browserStore: browserStore,
            activeTab: activeTab,
            tokens: tokens,
            locale: locale,
            colorScheme: colorScheme,
            windowWidth: measuredWindowWidth,
            onSelectWorkspaceTab: { newTab in
                if activeTab != newTab {
                    activeTab = newTab
                }
            },
            onOpenTabOverview: onOpenTabOverview,
            onNewProfile: onNewProfile,
            onManageProfiles: onManageProfiles
        )
        context.coordinator.update(windowWidth: measuredWindowWidth, interfaceStyle: interfaceStyle)
        if let window = uiView.window {
            context.coordinator.attachIfNeeded(
                to: window,
                hostModel: model,
                windowWidth: measuredWindowWidth,
                interfaceStyle: interfaceStyle
            )
        }
    }

    private func bindAttachHandler(on view: WindowAttachObserverView, coordinator: Coordinator) {
        let style = interfaceStyle
        let onAttachScene = onWindowSceneAttached
        let store = browserStore
        let currentTab = activeTab
        let currentTokens = tokens
        let currentLocale = locale
        let currentScheme = colorScheme
        let openOverview = onOpenTabOverview
        let newProfile = onNewProfile
        let manageProfiles = onManageProfiles
        let selectTab: (RootWorkspaceView.WorkspaceTab) -> Void = { newTab in
            if activeTab != newTab {
                activeTab = newTab
            }
        }
        view.onAttach = { [weak coordinator] window in
            guard let coordinator else { return }
            if let scene = window.windowScene {
                onAttachScene(ObjectIdentifier(scene))
            }
            let measuredWidth = window.bounds.width > 100 ? window.bounds.width : 720
            let model = coordinator.ensureHostModel(
                browserStore: store,
                activeTab: currentTab,
                tokens: currentTokens,
                locale: currentLocale,
                colorScheme: currentScheme,
                windowWidth: measuredWidth,
                onSelectWorkspaceTab: selectTab,
                onOpenTabOverview: openOverview,
                onNewProfile: newProfile,
                onManageProfiles: manageProfiles
            )
            coordinator.attachIfNeeded(
                to: window,
                hostModel: model,
                windowWidth: measuredWidth,
                interfaceStyle: style
            )
        }
        view.onWindowWidthChanged = { [weak coordinator] width in
            coordinator?.updatePreferredWidth(forWindowWidth: width)
        }
    }

    final class WindowAttachObserverView: UIView {
        var onAttach: ((UIWindow) -> Void)?
        var onWindowWidthChanged: ((CGFloat) -> Void)?
        private var lastReportedWidth: CGFloat = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window {
                onAttach?(window)
                reportWidthIfNeeded(from: window)
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window else { return }
                    self.onAttach?(window)
                    self.reportWidthIfNeeded(from: window)
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let window {
                reportWidthIfNeeded(from: window)
            }
        }

        private func reportWidthIfNeeded(from window: UIWindow) {
            let width = window.bounds.width
            guard width > 100, abs(width - lastReportedWidth) > 1 else { return }
            lastReportedWidth = width
            onWindowWidthChanged?(width)
        }
    }

    /// Tightly fitted `UIView` wrapper for `NSUIViewToolbarItem`:
    /// - Sizes to the exact tab strip width (capped below window width so `NSToolbar`'s native
    ///   `.flexibleSpace` always preserves genuine AppKit titlebar window-dragging and double-click zoom).
    /// - Disables `UIScrollView.panGestureRecognizer` on descendant horizontal scroll views so left-mouse
    ///   drags on tab pills always trigger tab reordering while trackpad/wheel scrolling stays intact.
    final class ToolbarTabStripHostView: UIView {
        let hostingController: UIHostingController<AnyView>
        private var dynamicWidthConstraint: NSLayoutConstraint?
        private weak var overflowScrollView: UIScrollView?
        var hasOverflow = false {
            didSet {
                guard oldValue != hasOverflow else { return }
                overflowScrollView = nil
                setNeedsLayout()
            }
        }

        init(rootView: AnyView, initialWidth: CGFloat) {
            let hc = UIHostingController(rootView: rootView)
            hc.view.backgroundColor = .clear
            hc.view.translatesAutoresizingMaskIntoConstraints = false
            hc.view.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
            hc.view.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
            self.hostingController = hc
            super.init(frame: .zero)

            let initialTarget = max(140, initialWidth)

            backgroundColor = .clear
            translatesAutoresizingMaskIntoConstraints = false
            setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
            setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)

            addSubview(hc.view)

            let dynamicWidth = widthAnchor.constraint(equalToConstant: initialTarget)
            dynamicWidth.priority = UILayoutPriority(249)
            self.dynamicWidthConstraint = dynamicWidth

            NSLayoutConstraint.activate([
                hc.view.leadingAnchor.constraint(equalTo: leadingAnchor),
                hc.view.trailingAnchor.constraint(equalTo: trailingAnchor),
                hc.view.topAnchor.constraint(equalTo: topAnchor),
                hc.view.bottomAnchor.constraint(equalTo: bottomAnchor),
                heightAnchor.constraint(equalToConstant: 30),
                widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
                dynamicWidth
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard hasOverflow else { return }
            // The strip has exactly one scroll container, and only when the tabs overflow.
            // SwiftUI may replace it when toggling between the two layouts.
            if overflowScrollView?.isDescendant(of: hostingController.view) != true {
                overflowScrollView = Self.findScrollView(in: hostingController.view)
            }
            if let pan = overflowScrollView?.panGestureRecognizer, pan.isEnabled {
                pan.isEnabled = false
            }
        }

        private static func findScrollView(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScrollView(in: child) { return scroll }
            }
            return nil
        }

        func updateTargetWidth(_ width: CGFloat) {
            guard width >= 140, let dynamicWidthConstraint else { return }
            if abs(dynamicWidthConstraint.constant - width) > 1 {
                dynamicWidthConstraint.constant = width
                invalidateIntrinsicContentSize()
                setNeedsLayout()
            }
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: dynamicWidthConstraint?.constant ?? UIView.noIntrinsicMetric, height: 30)
        }
    }

    /// Fixed-size `UIView` wrapper for the trailing Tab Overview `NSUIViewToolbarItem`.
    final class ToolbarFixedButtonHostView: UIView {
        let hostingController: UIHostingController<AnyView>

        init(rootView: AnyView, width: CGFloat = 30, height: CGFloat = 30) {
            let hc = UIHostingController(rootView: rootView)
            hc.view.backgroundColor = .clear
            hc.view.translatesAutoresizingMaskIntoConstraints = false
            self.hostingController = hc
            super.init(frame: CGRect(x: 0, y: 0, width: width, height: height))

            backgroundColor = .clear
            translatesAutoresizingMaskIntoConstraints = false
            addSubview(hc.view)

            NSLayoutConstraint.activate([
                hc.view.leadingAnchor.constraint(equalTo: leadingAnchor),
                hc.view.trailingAnchor.constraint(equalTo: trailingAnchor),
                hc.view.topAnchor.constraint(equalTo: topAnchor),
                hc.view.bottomAnchor.constraint(equalTo: bottomAnchor),
                widthAnchor.constraint(equalToConstant: width),
                heightAnchor.constraint(equalToConstant: height)
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: 30, height: 30)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSToolbarDelegate {
        private nonisolated static let toolbarID = NSToolbar.Identifier("com.appautomaton.dysprosium.mac.titlebar-tabs-v2")
        nonisolated static let tabStripItemID = NSToolbarItem.Identifier("com.appautomaton.dysprosium.mac.tab-strip")
        nonisolated static let tabOverviewItemID = NSToolbarItem.Identifier("com.appautomaton.dysprosium.mac.tab-overview")

        private weak var configuredScene: UIWindowScene?
        private var toolbar: NSToolbar?
        private var hostModel: MacTitlebarHostModel?
        private var tabStripHostView: ToolbarTabStripHostView?
        private var overviewButtonHostView: ToolbarFixedButtonHostView?
        private var windowBoundsObservation: NSKeyValueObservation?
        private var lastDesiredStripWidth: CGFloat = 240

        func ensureHostModel(
            browserStore: CleanroomBrowserStore,
            activeTab: RootWorkspaceView.WorkspaceTab,
            tokens: DysprosiumTokens,
            locale: Locale,
            colorScheme: ColorScheme?,
            windowWidth: CGFloat,
            onSelectWorkspaceTab: @escaping (RootWorkspaceView.WorkspaceTab) -> Void,
            onOpenTabOverview: @escaping () -> Void,
            onNewProfile: @escaping () -> Void,
            onManageProfiles: @escaping () -> Void
        ) -> MacTitlebarHostModel {
            let maxStrip = MacTitlebarHostModel.maxStripWidth(forWindowWidth: windowWidth)
            if let existing = hostModel, existing.browserStore === browserStore {
                if existing.activeWorkspaceTab != activeTab { existing.activeWorkspaceTab = activeTab }
                if existing.tokens.preset != tokens.preset { existing.tokens = tokens }
                if existing.locale != locale { existing.locale = locale }
                if existing.colorScheme != colorScheme { existing.colorScheme = colorScheme }
                if abs(existing.maxTabStripWidth - maxStrip) > 1 { existing.maxTabStripWidth = maxStrip }
                existing.onSelectWorkspaceTab = onSelectWorkspaceTab
                existing.onOpenTabOverview = onOpenTabOverview
                existing.onNewProfile = onNewProfile
                existing.onManageProfiles = onManageProfiles
                return existing
            }
            let created = MacTitlebarHostModel(
                browserStore: browserStore,
                activeWorkspaceTab: activeTab,
                tokens: tokens,
                locale: locale,
                colorScheme: colorScheme,
                maxTabStripWidth: maxStrip,
                onSelectWorkspaceTab: onSelectWorkspaceTab,
                onOpenTabOverview: onOpenTabOverview,
                onNewProfile: onNewProfile,
                onManageProfiles: onManageProfiles
            )
            created.onStripLayoutChanged = { [weak self] desiredWidth, needsScroll in
                guard let self else { return }
                self.lastDesiredStripWidth = desiredWidth
                let clamped = min(desiredWidth, self.hostModel?.maxTabStripWidth ?? desiredWidth)
                self.tabStripHostView?.hasOverflow = needsScroll
                self.tabStripHostView?.updateTargetWidth(clamped)
            }
            self.hostModel = created
            return created
        }

        func attachIfNeeded(
            to window: UIWindow,
            hostModel: MacTitlebarHostModel,
            windowWidth: CGFloat,
            interfaceStyle: UIUserInterfaceStyle
        ) {
            guard let scene = window.windowScene else { return }
            applyWindowSizeRestrictions(for: window)
            applyWindowAppearance(interfaceStyle, to: window)

            if configuredScene === scene, scene.titlebar?.toolbar === toolbar {
                update(windowWidth: windowWidth, interfaceStyle: interfaceStyle)
                return
            }

            let maxStrip = MacTitlebarHostModel.maxStripWidth(forWindowWidth: windowWidth)
            hostModel.maxTabStripWidth = maxStrip
            self.hostModel = hostModel

            let stripHost = tabStripHostView ?? ToolbarTabStripHostView(
                rootView: AnyView(MacTitlebarTabStripContent(model: hostModel)),
                initialWidth: min(lastDesiredStripWidth, maxStrip)
            )
            stripHost.overrideUserInterfaceStyle = interfaceStyle
            self.tabStripHostView = stripHost

            let overviewHost = overviewButtonHostView ?? ToolbarFixedButtonHostView(
                rootView: AnyView(MacTitlebarOverviewButtonContent(model: hostModel))
            )
            overviewHost.overrideUserInterfaceStyle = interfaceStyle
            self.overviewButtonHostView = overviewHost

            windowBoundsObservation?.invalidate()
            windowBoundsObservation = window.observe(\.bounds, options: [.new]) { [weak self] win, _ in
                Task { @MainActor [weak self] in
                    self?.updatePreferredWidth(forWindowWidth: win.bounds.width)
                }
            }

            let tb = NSToolbar(identifier: Self.toolbarID)
            tb.delegate = self
            tb.displayMode = .iconOnly
            tb.allowsUserCustomization = false
            tb.autosavesConfiguration = false
            self.toolbar = tb
            self.configuredScene = scene

            if let titlebar = scene.titlebar {
                titlebar.titleVisibility = .hidden
                titlebar.toolbarStyle = .unifiedCompact
                titlebar.separatorStyle = .line
                titlebar.toolbar = tb
            }
        }

        func update(
            windowWidth: CGFloat,
            interfaceStyle: UIUserInterfaceStyle
        ) {
            tabStripHostView?.overrideUserInterfaceStyle = interfaceStyle
            overviewButtonHostView?.overrideUserInterfaceStyle = interfaceStyle
            updatePreferredWidth(forWindowWidth: windowWidth)
        }

        func updatePreferredWidth(forWindowWidth windowWidth: CGFloat) {
            guard windowWidth > 100 else { return }
            let maxStrip = MacTitlebarHostModel.maxStripWidth(forWindowWidth: windowWidth)
            if let hostModel, abs(hostModel.maxTabStripWidth - maxStrip) > 1 {
                hostModel.maxTabStripWidth = maxStrip
            }
            tabStripHostView?.updateTargetWidth(min(lastDesiredStripWidth, maxStrip))
        }

        func applyWindowAppearance(_ style: UIUserInterfaceStyle, to window: UIWindow) {
            if window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
            if let scene = window.windowScene {
                for sceneWindow in scene.windows where sceneWindow.overrideUserInterfaceStyle != style {
                    sceneWindow.overrideUserInterfaceStyle = style
                }
            }
        }

        func applyWindowSizeRestrictions(for window: UIWindow) {
            guard let restrictions = window.windowScene?.sizeRestrictions else { return }
            let targetMin = CGSize(width: 480, height: 360)
            let targetMax = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            if restrictions.minimumSize != targetMin {
                restrictions.minimumSize = targetMin
            }
            if restrictions.maximumSize != targetMax {
                restrictions.maximumSize = targetMax
            }
            if !restrictions.allowsFullScreen {
                restrictions.allowsFullScreen = true
            }
        }

        nonisolated func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [Self.tabStripItemID, .flexibleSpace, Self.tabOverviewItemID]
        }

        nonisolated func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [Self.tabStripItemID, .flexibleSpace, Self.tabOverviewItemID]
        }

        nonisolated func toolbar(
            _ toolbar: NSToolbar,
            itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
            willBeInsertedIntoToolbar flag: Bool
        ) -> NSToolbarItem? {
            if itemIdentifier == Self.tabStripItemID {
                return MainActor.assumeIsolated {
                    guard let tabStripHostView else { return nil }
                    let item = NSUIViewToolbarItem(itemIdentifier: itemIdentifier, uiView: tabStripHostView)
                    item.isBordered = false
                    item.visibilityPriority = .high
                    return item
                }
            }
            if itemIdentifier == Self.tabOverviewItemID {
                return MainActor.assumeIsolated {
                    guard let overviewButtonHostView else { return nil }
                    let item = NSUIViewToolbarItem(itemIdentifier: itemIdentifier, uiView: overviewButtonHostView)
                    item.isBordered = false
                    item.visibilityPriority = .high
                    return item
                }
            }
            return nil
        }
    }
}

// MARK: - Single Horizontal Browser Tab Pill

private struct MacDesktopTabPill: View {
    let tab: CleanroomWebKitSession
    let pillWidth: CGFloat
    let isSelected: Bool
    let isActiveTab: Bool
    let tabCount: Int
    let canCloseOthers: Bool
    let accent: Color

    let onSelect: () -> Void
    let onClose: () -> Void
    let onNewTab: () -> Void
    let onDuplicate: () -> Void
    let onTogglePin: () -> Void
    let onSleep: () -> Void
    let onWake: () -> Void
    let onCloseOthers: () -> Void

    @State private var isHovered: Bool = false

    private var canClose: Bool {
        tabCount > 1 || !tab.currentURLString.isEmpty || tab.activePDF != nil || tab.isPrivate
    }

    private var isSleeping: Bool {
        !isActiveTab && tab.lifecycleState.isSleeping
    }

    private var canSleep: Bool {
        !isActiveTab && tab.canBePutToSleep
    }

    private var tabTitle: String {
        if let pdf = tab.activePDF {
            return pdf.displayTitle
        }
        let pageTitle = tab.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pageTitle.isEmpty {
            return pageTitle
        }
        let host = tab.displayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty {
            return host
        }
        return tab.isPrivate ? L("Private Start Page") : L("Start Page")
    }

    var body: some View {
        HStack(spacing: 5) {
            if tab.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isSelected ? accent : .secondary)
                    .rotationEffect(.degrees(35))
            }

            tabLeadingIcon
                .frame(width: 15, height: 15)
                .opacity(isSleeping ? 0.45 : 1.0)

            Text(tabTitle)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(
                    isSelected
                        ? Color.primary
                        : (isSleeping ? Color.secondary.opacity(0.72) : Color.secondary)
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if canClose && (isSelected || isHovered) {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .background(
                            Color.primary.opacity(isHovered ? 0.08 : 0.0),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Close Tab"))
            } else if isSleeping {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.65))
                    .accessibilityLabel(L("Sleeping"))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .frame(width: pillWidth, height: 26)
        .background {
            Capsule(style: .continuous)
                .fill(
                    isSelected
                        ? Color(.systemBackground)
                        : (isHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(isSleeping ? 0.025 : 0.04))
                )
        }
        .overlay {
            if isSelected {
                Capsule(style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.55), lineWidth: 0.5)
            } else if tab.isPinned {
                Capsule(style: .continuous)
                    .strokeBorder(accent.opacity(0.28), lineWidth: 0.5)
            }
        }
        .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 1.5, y: 0.5)
        .contentShape(Capsule(style: .continuous))
        .help(isSleeping ? L("Sleeping · Click to restore") : tabTitle)
        .onTapGesture {
            onSelect()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button {
                onTogglePin()
            } label: {
                Label(
                    tab.isPinned ? L("Unpin Tab") : L("Pin Tab"),
                    systemImage: tab.isPinned ? "pin.slash" : "pin"
                )
            }

            if canSleep {
                Button {
                    onSleep()
                } label: {
                    Label(L("Put Tab to Sleep"), systemImage: "moon.zzz")
                }
            } else if isSleeping {
                Button {
                    onWake()
                } label: {
                    Label(L("Wake Tab"), systemImage: "sun.max")
                }
            }

            Divider()

            Button {
                onNewTab()
            } label: {
                Label(L("New Tab"), systemImage: "plus")
            }

            Button {
                onDuplicate()
            } label: {
                Label(L("Duplicate Tab"), systemImage: "plus.square.on.square")
            }

            if canClose || canCloseOthers {
                Divider()

                if canClose {
                    Button {
                        onClose()
                    } label: {
                        Label(L("Close Tab"), systemImage: "xmark")
                    }
                }

                if canCloseOthers {
                    Button {
                        onCloseOthers()
                    } label: {
                        Label(L("Close Other Tabs"), systemImage: "xmark.circle")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tabLeadingIcon: some View {
        if tab.isLoading {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.75)
        } else if tab.activePDF != nil {
            Image(systemName: "doc.richtext.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(accent)
        } else if !tab.currentURLString.isEmpty {
            SiteIconView(urlString: tab.currentURLString, title: tabTitle, size: 15)
        } else {
            Image(systemName: tab.isPrivate ? "hand.raised.fill" : "safari")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tab.isPrivate ? accent : .secondary)
        }
    }
}

private struct MacTopBarIconButtonStyle: ButtonStyle {
    @State private var isHovered: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle()
                    .fill(
                        configuration.isPressed
                            ? Color.primary.opacity(0.12)
                            : (isHovered ? Color.primary.opacity(0.07) : Color.clear)
                    )
            }
            .onHover { isHovered = $0 }
    }
}
#endif
