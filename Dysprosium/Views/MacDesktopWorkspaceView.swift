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

    private var scopedTabs: [CleanroomWebKitSession] {
        if activeSession.isPrivate {
            return browserStore.privateTabs
        }
        let targetProfileID = activeSession.profileID ?? browserStore.activeProfileID
        let matching = browserStore.tabs(forProfileID: targetProfileID)
        return matching.isEmpty ? browserStore.tabs : matching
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
            // Installs the horizontal tab strip directly into the native macOS titlebar row
            // spanning full width past the traffic lights to the right edge, with synchronized
            // window appearance and unrestricted window resizing.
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

struct MacTitlebarTabStripContent: View {
    @Environment(\.dysprosiumTokens) private var tokens
    @Bindable var browserStore: CleanroomBrowserStore
    @Binding var activeWorkspaceTab: RootWorkspaceView.WorkspaceTab

    let onOpenTabOverview: () -> Void
    let onNewProfile: () -> Void
    let onManageProfiles: () -> Void

    private var activeSession: CleanroomWebKitSession {
        browserStore.activeSession
    }

    private var scopedTabs: [CleanroomWebKitSession] {
        if activeSession.isPrivate {
            return browserStore.privateTabs
        }
        let targetProfileID = activeSession.profileID ?? browserStore.activeProfileID
        let matching = browserStore.tabs(forProfileID: targetProfileID)
        return matching.isEmpty ? browserStore.tabs : matching
    }

    var body: some View {
        HStack(spacing: 6) {
            // Optional Private or multi-Profile scope pill.
            if activeSession.isPrivate {
                Button {
                    if let firstRegular = browserStore.tabs(forProfileID: browserStore.activeProfileID).first {
                        browserStore.switchToTab(id: firstRegular.id)
                    } else {
                        browserStore.openNewTab(isPrivate: false, activate: true)
                    }
                    activeWorkspaceTab = .browser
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
            } else if browserStore.isMultiProfileEnabled {
                Menu {
                    ProfileSwitcherMenuContent(
                        browserStore: browserStore,
                        selectedProfileID: browserStore.activeProfileID,
                        onNewProfile: onNewProfile,
                        onManageProfiles: onManageProfiles
                    )
                    Divider()
                    Button {
                        browserStore.openNewTab(isPrivate: true, activate: true)
                        activeWorkspaceTab = .browser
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
            }

            // Scrollable horizontal browser tabs + inline `+` button clearing the traffic lights cleanly.
            ScrollViewReader { scrollProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(scopedTabs) { tab in
                            MacDesktopTabPill(
                                tab: tab,
                                isSelected: activeWorkspaceTab == .browser && tab.id == activeSession.id,
                                canClose: scopedTabs.count > 1 || !tab.currentURLString.isEmpty || tab.activePDF != nil || tab.isPrivate,
                                accent: tab.isPrivate ? tokens.privateAccent : tokens.accent,
                                onSelect: {
                                    browserStore.switchToTab(id: tab.id)
                                    activeWorkspaceTab = .browser
                                },
                                onClose: {
                                    browserStore.closeTab(id: tab.id)
                                },
                                onNewTab: {
                                    browserStore.openNewTab(isPrivate: activeSession.isPrivate, activate: true)
                                    activeWorkspaceTab = .browser
                                },
                                onDuplicate: {
                                    browserStore.duplicateTab(id: tab.id)
                                    activeWorkspaceTab = .browser
                                },
                                onCloseOthers: {
                                    browserStore.closeOtherTabs(keeping: tab.id)
                                }
                            )
                            .id(tab.id)
                        }

                        Button {
                            browserStore.openNewTab(isPrivate: activeSession.isPrivate, activate: true)
                            activeWorkspaceTab = .browser
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(MacTopBarIconButtonStyle())
                        .accessibilityLabel(L("New Tab"))
                        .help(L("New Tab (⌘T)"))
                    }
                    .padding(.vertical, 2)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(height: 30)
                .onChange(of: activeSession.id) { _, newID in
                    withAnimation(.easeOut(duration: 0.18)) {
                        scrollProxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Pinned cleanly at the far right edge of the titlebar.
            Button {
                onOpenTabOverview()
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
        }
        // Under Optimize for Mac (1.0x native scale), AppKit aligns the first NSToolbar item cleanly past the traffic lights.
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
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
        let stripView = makeTabStripSwiftUIView()
        let measuredWindowWidth = uiView.window.flatMap { $0.bounds.width > 100 ? $0.bounds.width : nil }
        context.coordinator.update(
            tabStripView: stripView,
            windowWidth: measuredWindowWidth ?? 720,
            interfaceStyle: interfaceStyle
        )
        if let window = uiView.window {
            context.coordinator.attachIfNeeded(
                to: window,
                tabStripView: stripView,
                windowWidth: measuredWindowWidth ?? 720,
                interfaceStyle: interfaceStyle
            )
            context.coordinator.applyWindowSizeRestrictions(for: window)
            context.coordinator.applyWindowAppearance(interfaceStyle, to: window)
        }
    }

    private func bindAttachHandler(on view: WindowAttachObserverView, coordinator: Coordinator) {
        let stripView = makeTabStripSwiftUIView()
        let style = interfaceStyle
        let onAttachScene = onWindowSceneAttached
        view.onAttach = { [weak coordinator] window in
            if let scene = window.windowScene {
                onAttachScene(ObjectIdentifier(scene))
            }
            let measuredWidth = window.bounds.width > 100 ? window.bounds.width : 720
            coordinator?.attachIfNeeded(
                to: window,
                tabStripView: stripView,
                windowWidth: measuredWidth,
                interfaceStyle: style
            )
        }
        view.onWindowWidthChanged = { [weak coordinator] width in
            coordinator?.updatePreferredWidth(forWindowWidth: width)
        }
    }

    private func makeTabStripSwiftUIView() -> AnyView {
        AnyView(
            MacTitlebarTabStripContent(
                browserStore: browserStore,
                activeWorkspaceTab: $activeTab,
                onOpenTabOverview: onOpenTabOverview,
                onNewProfile: onNewProfile,
                onManageProfiles: onManageProfiles
            )
            .tint(tokens.accent)
            .environment(\.dysprosiumTokens, tokens)
            .environment(\.locale, locale)
            .preferredColorScheme(colorScheme)
        )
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

    /// Full-width `UIView` wrapper for `NSUIViewToolbarItem`:
    /// - Sets horizontal hugging & compression resistance to `1` on BOTH self and the hosted
    ///   `UIHostingController.view` (whose default hugging is `250`).
    /// - Uses priority `249` (`> 1`, `< 250` AppKit toolbar overflow threshold, `< 500` window resize)
    ///   for the dynamic full-width constraint so the tab strip stretches all the way to the right edge
    ///   of the titlebar AND compresses smoothly on narrow windows without ever being evicted to overflow.
    final class ToolbarTabStripHostView: UIView {
        let hostingController: UIHostingController<AnyView>
        private var dynamicWidthConstraint: NSLayoutConstraint?

        init(rootView: AnyView, initialWindowWidth: CGFloat) {
            let hc = UIHostingController(rootView: rootView)
            hc.view.backgroundColor = .clear
            hc.view.translatesAutoresizingMaskIntoConstraints = false
            hc.view.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
            hc.view.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
            self.hostingController = hc
            super.init(frame: .zero)

            let initialTarget = max(180, initialWindowWidth - 108)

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
                widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
                dynamicWidth
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func updatePreferredWidth(forWindowWidth windowWidth: CGFloat) {
            guard windowWidth > 100, let dynamicWidthConstraint else { return }
            let target = max(180, windowWidth - 108)
            if abs(dynamicWidthConstraint.constant - target) > 1 {
                dynamicWidthConstraint.constant = target
                setNeedsLayout()
            }
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: 30)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSToolbarDelegate {
        private nonisolated static let toolbarID = NSToolbar.Identifier("com.appautomaton.dysprosium.mac.titlebar-tabs-full")
        private nonisolated static let tabStripItemID = NSToolbarItem.Identifier("com.appautomaton.dysprosium.mac.tab-strip")

        private weak var configuredScene: UIWindowScene?
        private var toolbar: NSToolbar?
        private var tabStripHostView: ToolbarTabStripHostView?
        private var windowBoundsObservation: NSKeyValueObservation?

        func attachIfNeeded(
            to window: UIWindow,
            tabStripView: AnyView,
            windowWidth: CGFloat,
            interfaceStyle: UIUserInterfaceStyle
        ) {
            guard let scene = window.windowScene else { return }
            applyWindowSizeRestrictions(for: window)
            applyWindowAppearance(interfaceStyle, to: window)

            if configuredScene === scene, scene.titlebar?.toolbar === toolbar {
                update(
                    tabStripView: tabStripView,
                    windowWidth: windowWidth,
                    interfaceStyle: interfaceStyle
                )
                return
            }

            let stripHost = tabStripHostView ?? ToolbarTabStripHostView(
                rootView: tabStripView,
                initialWindowWidth: windowWidth
            )
            stripHost.hostingController.rootView = tabStripView
            stripHost.overrideUserInterfaceStyle = interfaceStyle
            stripHost.updatePreferredWidth(forWindowWidth: windowWidth)
            self.tabStripHostView = stripHost

            windowBoundsObservation?.invalidate()
            windowBoundsObservation = window.observe(\.bounds, options: [.new]) { [weak stripHost] win, _ in
                Task { @MainActor in
                    stripHost?.updatePreferredWidth(forWindowWidth: win.bounds.width)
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
            tabStripView: AnyView,
            windowWidth: CGFloat,
            interfaceStyle: UIUserInterfaceStyle
        ) {
            tabStripHostView?.hostingController.rootView = tabStripView
            tabStripHostView?.overrideUserInterfaceStyle = interfaceStyle
            tabStripHostView?.updatePreferredWidth(forWindowWidth: windowWidth)
        }

        func updatePreferredWidth(forWindowWidth windowWidth: CGFloat) {
            tabStripHostView?.updatePreferredWidth(forWindowWidth: windowWidth)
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
            [Self.tabStripItemID]
        }

        nonisolated func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
            [Self.tabStripItemID]
        }

        nonisolated func toolbar(
            _ toolbar: NSToolbar,
            itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
            willBeInsertedIntoToolbar flag: Bool
        ) -> NSToolbarItem? {
            guard itemIdentifier == Self.tabStripItemID else { return nil }
            return MainActor.assumeIsolated {
                guard let tabStripHostView else { return nil }
                let item = NSUIViewToolbarItem(itemIdentifier: itemIdentifier, uiView: tabStripHostView)
                item.isBordered = false
                item.visibilityPriority = .high
                return item
            }
        }
    }
}

// MARK: - Single Horizontal Browser Tab Pill

private struct MacDesktopTabPill: View {
    let tab: CleanroomWebKitSession
    let isSelected: Bool
    let canClose: Bool
    let accent: Color

    let onSelect: () -> Void
    let onClose: () -> Void
    let onNewTab: () -> Void
    let onDuplicate: () -> Void
    let onCloseOthers: () -> Void

    @State private var isHovered: Bool = false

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
        HStack(spacing: 6) {
            tabLeadingIcon
                .frame(width: 15, height: 15)

            Text(tabTitle)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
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
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .frame(minWidth: 112, idealWidth: 168, maxWidth: 210, minHeight: 26, maxHeight: 26)
        .background {
            Capsule(style: .continuous)
                .fill(
                    isSelected
                        ? Color(.systemBackground)
                        : (isHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04))
                )
        }
        .overlay {
            if isSelected {
                Capsule(style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.55), lineWidth: 0.5)
            }
        }
        .shadow(color: isSelected ? Color.black.opacity(0.08) : .clear, radius: 1.5, y: 0.5)
        .contentShape(Capsule(style: .continuous))
        .onTapGesture {
            onSelect()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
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

            Divider()

            if canClose {
                Button {
                    onClose()
                } label: {
                    Label(L("Close Tab"), systemImage: "xmark")
                }

                Button {
                    onCloseOthers()
                } label: {
                    Label(L("Close Other Tabs"), systemImage: "xmark.circle")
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
