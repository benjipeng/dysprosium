import SwiftUI

extension SiteShieldTier {
    var localizedTitle: String {
        switch self {
        case .off: return L("Off")
        case .standard: return L("Standard")
        case .aggressive: return L("Aggressive")
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "shield.slash"
        case .standard: return "checkmark.shield.fill"
        case .aggressive: return "shield.lefthalf.filled.badge.checkmark"
        }
    }
}

/// Native `.insetGrouped` Filter Subscription, Per-Site Shield, Custom User Rules & Privacy Management Sheet
/// rendered over pure system sheet material (`UISheetPresentationController`).
struct FilterShieldManagementSheet: View {
    @Environment(\.dysprosiumTokens) private var tokens
    var session: CleanroomWebKitSession?
    var browserStore: CleanroomBrowserStore? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var customTitle: String = ""
    @State private var customURL: String = ""
    @State private var customCategory: FilterSubscription.Category = .ads
    @State private var isBlockedHostsExpanded: Bool = false
    private var blocker = CleanroomContentBlocker.shared

    private var currentSiteTierBinding: Binding<SiteShieldTier>? {
        guard let session, let host = session.currentBypassableHost else { return nil }
        let isPrivate = session.isPrivate
        return Binding(
            get: {
                if let browserStore {
                    return browserStore.effectiveShieldTier(forHost: host, isPrivate: isPrivate)
                }
                return session.currentShieldTier
            },
            set: { nextTier in
                if let browserStore {
                    browserStore.updateSiteRule(
                        forHost: host,
                        shieldMode: nextTier.rawValue,
                        isPrivate: isPrivate
                    )
                } else {
                    session.setShieldBypassedForCurrentHost(nextTier == .off)
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                if let session, let host = session.currentBypassableHost, let tierBinding = currentSiteTierBinding {
                    let stats = session.pageShieldStats
                    let lastPopupURL = session.lastBlockedPopupURL ?? stats.lastBlockedPopupURL

                    Section {
                        Picker(L("Site Shield"), selection: tierBinding) {
                            ForEach(SiteShieldTier.allCases, id: \.self) { tier in
                                Text(tier.localizedTitle).tag(tier)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("site-shield-tier-picker")

                        LabeledContent(L("Blocked on This Page")) {
                            Text(stats.totalBlockedCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                .font(.subheadline.monospacedDigit())
                        }

                        LabeledContent(L("Popups Blocked")) {
                            Text(stats.blockedPopupCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                .font(.subheadline.monospacedDigit())
                        }

                        LabeledContent(L("Elements Hidden")) {
                            Text(stats.hiddenCosmeticCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                .font(.subheadline.monospacedDigit())
                        }

                        LabeledContent(L("Resources Blocked")) {
                            Text(stats.blockedResourceCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                .font(.subheadline.monospacedDigit())
                        }

                        if stats.appliedScriptletCount > 0 {
                            LabeledContent(L("Active Scriptlets")) {
                                Text(stats.appliedScriptletCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                    .font(.subheadline.monospacedDigit())
                            }
                        }

                        if !stats.blockedResourceHosts.isEmpty {
                            DisclosureGroup(
                                "\(L("Blocked Hosts")) (\(stats.blockedResourceHosts.count))",
                                isExpanded: $isBlockedHostsExpanded
                            ) {
                                if isBlockedHostsExpanded {
                                    let topBlockedHosts = stats.blockedResourceHosts
                                        .sorted { lhs, rhs in
                                            lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key
                                        }
                                        .prefix(25)
                                    ForEach(topBlockedHosts, id: \.key) { item in
                                        LabeledContent(item.key) {
                                            Text("\(item.value)")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        .font(.caption)
                                    }
                                }
                            }
                        }

                        if let lastPopupURL {
                            Button {
                                session.allowLastBlockedPopup()
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(L("Allow Last Blocked Popup"), systemImage: "arrow.up.forward.square")
                                        .symbolRenderingMode(.monochrome)
                                    if let popupHost = lastPopupURL.host(), !popupHost.isEmpty {
                                        Text(popupHost)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }

                        if session.activePDF == nil {
                            Button {
                                dismiss()
                                session.startElementPicker(mode: .zapper)
                            } label: {
                                Label(L("Zap Element"), systemImage: "bolt.fill")
                                    .symbolRenderingMode(.monochrome)
                            }

                            Button {
                                dismiss()
                                session.startElementPicker(mode: .picker)
                            } label: {
                                Label(L("Pick & Block Element"), systemImage: "viewfinder")
                                    .symbolRenderingMode(.monochrome)
                            }
                        }
                    } header: {
                        Text("\(L("This Site")) · \(host)")
                    }
                }

                Section(L("WebKit Content Shield")) {
                    if let browserStore {
                        Toggle(
                            L("Ad, Popup & Anti-Adblock Shield"),
                            isOn: Binding(
                                get: { browserStore.isShieldEnabled },
                                set: { browserStore.isShieldEnabled = $0 }
                            )
                        )
                    } else if let session {
                        Toggle(
                            L("Ad, Popup & Anti-Adblock Shield"),
                            isOn: Binding(
                                get: { session.isShieldEnabled },
                                set: { session.setShieldEnabled($0) }
                            )
                        )
                    }

                    LabeledContent(L("Compiled DFA Rules")) {
                        if blocker.isSyncing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(blocker.activeRuleCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                .font(.subheadline.monospacedDigit())
                        }
                    }

                    if blocker.compiledCSSInjectionCount > 0 {
                        LabeledContent(L("CSS Injections")) {
                            Text(blocker.compiledCSSInjectionCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                .font(.subheadline.monospacedDigit())
                        }
                    }

                    if blocker.compiledProceduralRuleCount > 0 {
                        LabeledContent(L("Procedural Rules")) {
                            Text(blocker.compiledProceduralRuleCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                .font(.subheadline.monospacedDigit())
                        }
                    }

                    if let session, session.currentBypassableHost == nil {
                        LabeledContent(L("Popups Blocked"), value: "\(session.blockedPopupCount)")
                            .font(.subheadline.monospacedDigit())
                    }

                    LabeledContent(L("Last Updated")) {
                        if let last = blocker.lastGlobalSyncDate {
                            Text(last, style: .relative)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L("Syncing…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        Task { await blocker.refreshAllSubscriptions(force: true) }
                    } label: {
                        Label(
                            blocker.isSyncing ? L("Updating Filter Lists…") : L("Update Filter Lists Now"),
                            systemImage: "arrow.clockwise"
                        )
                        .symbolRenderingMode(.monochrome)
                    }
                    .disabled(blocker.isSyncing)
                }

                Section(L("Custom User Rules")) {
                    NavigationLink {
                        UserRulesEditorView(blocker: blocker)
                    } label: {
                        LabeledContent {
                            Text(blocker.userRulesActiveCount.formatted(.number.locale(AppLocalization.currentLocale)))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } label: {
                            Label(L("Custom User Rules"), systemImage: "square.and.pencil")
                                .symbolRenderingMode(.monochrome)
                        }
                    }
                    .accessibilityIdentifier("custom-user-rules-link")
                }

                ForEach(FilterSubscription.Category.allCases, id: \.self) { category in
                    let categorySubs = blocker.subscriptions.filter { $0.category == category }
                    if !categorySubs.isEmpty {
                        Section {
                            ForEach(categorySubs) { sub in
                                Toggle(
                                    isOn: Binding(
                                        get: { sub.isEnabled },
                                        set: { _ in
                                            Task { await blocker.toggleSubscription(id: sub.id) }
                                        }
                                    )
                                ) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(sub.localizedTitle)
                                            .font(.subheadline)
                                        HStack(spacing: 6) {
                                            Text(sub.localizedSubtitle)
                                                .lineLimit(1)
                                            if let err = sub.lastError {
                                                Text("· \(err)")
                                                    .foregroundStyle(tokens.statusWarning)
                                            } else if sub.compiledRuleCount > 0 {
                                                Text("· \(sub.compiledRuleCount.formatted(.number.locale(AppLocalization.currentLocale)))")
                                                    .monospacedDigit()
                                            }
                                            if !sub.isBuiltInSeed {
                                                Text("· \(sub.isTrusted ? L("Trusted") : L("Untrusted"))")
                                                    .foregroundStyle(sub.isTrusted ? tokens.accent : tokens.statusWarning)
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .contextMenu {
                                    if !sub.isBuiltInSeed {
                                        Button {
                                            let nextTrusted = !sub.isTrusted
                                            Task { await blocker.setSubscriptionTrusted(nextTrusted, id: sub.id) }
                                        } label: {
                                            Label(
                                                sub.isTrusted ? L("Revoke Scriptlet Trust") : L("Trust Scriptlets"),
                                                systemImage: sub.isTrusted ? "shield.slash" : "checkmark.shield"
                                            )
                                        }
                                        Button(role: .destructive) {
                                            Task { await blocker.removeSubscription(id: sub.id) }
                                        } label: {
                                            Label(L("Remove Subscription"), systemImage: "trash")
                                        }
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    if !sub.isBuiltInSeed {
                                        Button(role: .destructive) {
                                            Task { await blocker.removeSubscription(id: sub.id) }
                                        } label: {
                                            Image(systemName: "trash")
                                        }
                                        .tint(tokens.statusDanger)
                                        .accessibilityLabel(L("Remove Subscription"))

                                        Button {
                                            let nextTrusted = !sub.isTrusted
                                            Task { await blocker.setSubscriptionTrusted(nextTrusted, id: sub.id) }
                                        } label: {
                                            Image(systemName: sub.isTrusted ? "shield.slash" : "checkmark.shield")
                                        }
                                        .tint(tokens.accent)
                                        .accessibilityLabel(sub.isTrusted ? L("Revoke Scriptlet Trust") : L("Trust Scriptlets"))
                                    }
                                }
                            }
                        } header: {
                            Text(category.localizedTitle)
                        }
                    }
                }

                Section(L("Add Custom Filter URL")) {
                    TextField(L("Title (Optional)"), text: $customTitle)
                    TextField("https://example.com/filters.txt", text: $customURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Picker(L("Category"), selection: $customCategory) {
                        ForEach(FilterSubscription.Category.allCases, id: \.self) { cat in
                            Text(cat.localizedTitle).tag(cat)
                        }
                    }

                    Button {
                        let title = customTitle
                        let url = customURL
                        let cat = customCategory
                        Task {
                            if await blocker.addCustomSubscription(title: title, urlString: url, category: cat) {
                                customTitle = ""
                                customURL = ""
                            }
                        }
                    } label: {
                        Label(L("Subscribe"), systemImage: "plus.circle")
                            .symbolRenderingMode(.monochrome)
                    }
                    .disabled(customURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || blocker.isSyncing)
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(DysprosiumTokens.Space.sectionSpacing)
            .navigationTitle(L("Shield & Filters"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Label(L("Done"), systemImage: "checkmark")
                    }
                }
            }
        }
    }
}

/// Dedicated in-sheet Custom User Rules editor pushed onto `FilterShieldManagementSheet`'s single `NavigationStack`.
private struct UserRulesEditorView: View {
    @Environment(\.dysprosiumTokens) private var tokens
    let blocker: CleanroomContentBlocker
    @State private var draftText: String
    @State private var isSaving: Bool = false
    @State private var lastSavedSummary: CleanroomContentBlocker.UserRulesValidationSummary?
    @State private var liveSummary: CleanroomContentBlocker.UserRulesValidationSummary?

    init(blocker: CleanroomContentBlocker) {
        self.blocker = blocker
        _draftText = State(initialValue: blocker.userRulesText)
    }

    private var hasUnsavedChanges: Bool {
        draftText != blocker.userRulesText
    }

    var body: some View {
        List {
            Section {
                TextEditor(text: $draftText)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 220)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("user-rules-text-editor")
            } header: {
                Text(L("Custom User Rules"))
            } footer: {
                Text("||ad.example^ · @@||site.example^$generichide · site.example##.banner · site.example#$#body { overflow: auto !important; }")
                    .font(.caption2.monospaced())
            }

            Section(L("Validation Summary")) {
                LabeledContent(L("Valid Rules")) {
                    if let summary = liveSummary {
                        Text("\(summary.compiledCount) / \(summary.totalNonCommentLines)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(summary.unsupportedLines.isEmpty ? .primary : tokens.statusWarning)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let summary = liveSummary, !summary.unsupportedLines.isEmpty {
                    LabeledContent(L("Unsupported Lines")) {
                        Text("\(summary.unsupportedLines.count)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(tokens.statusWarning)
                    }
                    ForEach(Array(summary.unsupportedLines.prefix(5).enumerated()), id: \.offset) { _, badLine in
                        Text(badLine)
                            .font(.caption2.monospaced())
                            .foregroundStyle(tokens.statusWarning)
                            .lineLimit(2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(DysprosiumTokens.Space.sectionSpacing)
        .navigationTitle(L("Custom User Rules"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    guard !isSaving else { return }
                    let snapshot = draftText
                    isSaving = true
                    Task {
                        let result = await blocker.saveUserRules(snapshot)
                        lastSavedSummary = result
                        if draftText == snapshot {
                            liveSummary = result
                        }
                        isSaving = false
                    }
                } label: {
                    Label(L("Save Rules"), systemImage: "checkmark")
                }
                .disabled(isSaving || (!hasUnsavedChanges && lastSavedSummary != nil))
                .accessibilityIdentifier("save-user-rules-button")
            }
        }
        .onAppear {
            if draftText.isEmpty && !blocker.userRulesText.isEmpty {
                draftText = blocker.userRulesText
            }
        }
        .task(id: draftText) {
            let textToValidate = draftText
            if textToValidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                liveSummary = CleanroomContentBlocker.UserRulesValidationSummary(
                    totalNonCommentLines: 0,
                    compiledCount: 0,
                    unsupportedLines: []
                )
                return
            }
            if liveSummary != nil {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
            }
            let summary = await Task.detached(priority: .userInitiated) {
                let (_, total, compiledCount, unsupported) = WebKitRuleCompiler.parseUserRulesText(textToValidate)
                return CleanroomContentBlocker.UserRulesValidationSummary(
                    totalNonCommentLines: total,
                    compiledCount: compiledCount,
                    unsupportedLines: unsupported
                )
            }.value
            guard !Task.isCancelled else { return }
            liveSummary = summary
        }
    }
}
