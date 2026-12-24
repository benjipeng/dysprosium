import SwiftUI
import UniformTypeIdentifiers

/// Lightweight built-in Password Manager sheet scoped to the active browser Profile.
/// - Auto-unlocked for browsing autofill; revealing plaintext passwords or exporting CSV
///   prompts Touch ID / Face ID / system password once per sheet session via `LAContext`.
/// - Uses a single `.listStyle(.insetGrouped)` hierarchy matching Dysprosium's Liquid Glass design.
public struct PasswordVaultSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dysprosiumTokens) private var tokens

    @Bindable var browserStore: CleanroomBrowserStore
    var onOpenWebsite: ((URL) -> Void)?

    @State private var vault = PasswordVaultStore.shared
    @State private var entries: [SavedPasswordEntry] = []
    @State private var neverSavedHosts: [String] = []
    @State private var searchQuery: String = ""
    @State private var isLoading: Bool = true
    @State private var isSessionAuthenticated: Bool = false

    @State private var selectedEntry: SavedPasswordEntry?
    @State private var pendingDeleteEntry: SavedPasswordEntry?
    @State private var editorTarget: EditorTarget?
    @State private var isShowingCSVImporter: Bool = false
    @State private var exportDocument: PasswordCSVExportDocument?
    @State private var isShowingCSVExporter: Bool = false
    @State private var statusMessage: String?

    private enum EditorTarget: Identifiable {
        case create
        case edit(SavedPasswordEntry, String)

        var id: String {
            switch self {
            case .create: return "create"
            case .edit(let entry, _): return "edit-\(entry.id)"
            }
        }
    }

    private var activeProfileID: String {
        browserStore.activeProfileID
    }

    public init(
        browserStore: CleanroomBrowserStore,
        onOpenWebsite: ((URL) -> Void)? = nil
    ) {
        self.browserStore = browserStore
        self.onOpenWebsite = onOpenWebsite
    }

    public var body: some View {
        NavigationStack {
            List {
                if let statusMessage {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(tokens.accent)
                            Text(statusMessage)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                            Spacer()
                            Button {
                                self.statusMessage = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if isLoading {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .padding(.vertical, 20)
                    }
                } else if entries.isEmpty {
                    Section {
                        ContentUnavailableView(
                            searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? L("No Saved Passwords")
                                : L("No Matching Passwords"),
                            systemImage: "key.fill",
                            description: Text(
                                searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? L("Logins you save while browsing or import from CSV will appear here, encrypted for this profile.")
                                    : L("Try a different website or username.")
                            )
                        )
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(entries) { entry in
                            Button {
                                selectedEntry = entry
                            } label: {
                                HStack(spacing: 12) {
                                    SiteIconView(
                                        urlString: entry.originURL,
                                        title: entry.title,
                                        size: 28
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title.isEmpty ? entry.siteHost : entry.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(entry.username.isEmpty ? entry.siteHost : "\(entry.username) · \(entry.siteHost)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDeleteEntry = entry
                                } label: {
                                    Label(L("Delete"), systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Text(
                            browserStore.isMultiProfileEnabled
                                ? L("Passwords · \(browserStore.activeProfile.localizedDisplayName)")
                                : L("Saved Passwords")
                        )
                    }
                }

                if !neverSavedHosts.isEmpty && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section(L("Never Saved Websites")) {
                        ForEach(neverSavedHosts, id: \.self) { host in
                            HStack {
                                Text(host)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Button(L("Remove")) {
                                    Task {
                                        await vault.removeNeverSaveHost(host, profileID: activeProfileID)
                                        await reload()
                                    }
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(tokens.accent)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L("Passwords"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchQuery, prompt: L("Search websites or usernames"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Label(L("Done"), systemImage: "checkmark")
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        editorTarget = .create
                    } label: {
                        Label(L("Add Password"), systemImage: "plus")
                    }

                    Menu {
                        Button {
                            isShowingCSVImporter = true
                        } label: {
                            Label(L("Import CSV…"), systemImage: "square.and.arrow.down")
                        }

                        Button {
                            Task { await beginExportCSV() }
                        } label: {
                            Label(L("Export CSV…"), systemImage: "square.and.arrow.up")
                        }
                        .disabled(entries.isEmpty)
                    } label: {
                        Label(L("More"), systemImage: "ellipsis.circle")
                    }
                }
            }
            .task(id: "\(activeProfileID)-\(vault.revision)") {
                await reload()
            }
            .onChange(of: searchQuery) { _, _ in
                Task { await reload() }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase != .active {
                    isSessionAuthenticated = false
                }
            }
            .alert(
                L("Delete Password?"),
                isPresented: Binding(
                    get: { pendingDeleteEntry != nil },
                    set: { if !$0 { pendingDeleteEntry = nil } }
                ),
                presenting: pendingDeleteEntry
            ) { entry in
                Button(L("Delete"), role: .destructive) {
                    pendingDeleteEntry = nil
                    Task {
                        await vault.deleteEntry(entryID: entry.id, profileID: activeProfileID)
                        await reload()
                    }
                }
                Button(L("Cancel"), role: .cancel) {
                    pendingDeleteEntry = nil
                }
            } message: { entry in
                Text(L("This will permanently remove the saved password for \(entry.siteHost)."))
            }
            .sheet(item: $selectedEntry) { entry in
                PasswordEntryDetailSheet(
                    entry: entry,
                    vault: vault,
                    isSessionAuthenticated: $isSessionAuthenticated,
                    onEdit: { plain in
                        selectedEntry = nil
                        editorTarget = .edit(entry, plain)
                    },
                    onDelete: {
                        selectedEntry = nil
                        Task {
                            await vault.deleteEntry(entryID: entry.id, profileID: activeProfileID)
                            await reload()
                        }
                    },
                    onOpenWebsite: { url in
                        selectedEntry = nil
                        dismiss()
                        onOpenWebsite?(url)
                    }
                )
                .tint(tokens.accent)
            }
            .sheet(item: $editorTarget) { target in
                PasswordEntryEditorSheet(
                    profileID: activeProfileID,
                    existing: {
                        if case .edit(let entry, let plain) = target {
                            return (entry, plain)
                        }
                        return nil
                    }(),
                    vault: vault
                ) {
                    Task { await reload() }
                }
                .tint(tokens.accent)
            }
            .fileImporter(
                isPresented: $isShowingCSVImporter,
                allowedContentTypes: [.commaSeparatedText, .plainText],
                allowsMultipleSelection: false
            ) { result in
                handleCSVImport(result)
            }
            .fileExporter(
                isPresented: $isShowingCSVExporter,
                document: exportDocument,
                contentType: .commaSeparatedText,
                defaultFilename: "Dysprosium-Passwords"
            ) { result in
                if case .success = result {
                    statusMessage = L("Exported passwords to CSV.")
                }
                exportDocument = nil
            }
        }
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 460, idealHeight: 540)
        #endif
    }

    private func reload() async {
        let fetched = await vault.listEntries(forProfileID: activeProfileID, query: searchQuery)
        let never = await vault.neverSavedHosts(forProfileID: activeProfileID)
        entries = fetched
        neverSavedHosts = never
        isLoading = false
    }

    private func ensureAuthenticated(reason: String) async -> Bool {
        if isSessionAuthenticated { return true }
        let ok = await PasswordVaultUtilities.authenticateOwner(reason: reason)
        if ok {
            isSessionAuthenticated = true
        }
        return ok
    }

    private func beginExportCSV() async {
        guard await ensureAuthenticated(reason: L("Authenticate to export saved passwords.")) else {
            return
        }
        let csv = await vault.exportCSV(forProfileID: activeProfileID)
        exportDocument = PasswordCSVExportDocument(csvText: csv)
        isShowingCSVExporter = true
    }

    private func handleCSVImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let fileURL = urls.first else { return }
        Task {
            let scoped = fileURL.startAccessingSecurityScopedResource()
            defer {
                if scoped { fileURL.stopAccessingSecurityScopedResource() }
            }
            guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
                statusMessage = L("Could not read CSV file.")
                return
            }
            let summary = await vault.importCSV(text, intoProfileID: activeProfileID)
            statusMessage = L("Imported \(summary.importedCount), updated \(summary.updatedCount).")
            await reload()
        }
    }
}

// MARK: - Detail Sheet (Touch ID / Passcode Gated Plaintext Reveal & Copy)

private struct PasswordEntryDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dysprosiumTokens) private var tokens

    let entry: SavedPasswordEntry
    let vault: PasswordVaultStore
    @Binding var isSessionAuthenticated: Bool
    let onEdit: (String) -> Void
    let onDelete: () -> Void
    let onOpenWebsite: (URL) -> Void

    @State private var revealedPassword: String?
    @State private var copiedLabel: String?
    @State private var isConfirmingDelete: Bool = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        SiteIconView(urlString: entry.originURL, title: entry.title, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title.isEmpty ? entry.siteHost : entry.title)
                                .font(.headline)
                            Text(entry.siteHost)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)

                    if let url = URL(string: entry.originURL),
                       PasswordVaultUtilities.isSecureCredentialOrigin(url) {
                        Button {
                            onOpenWebsite(url)
                        } label: {
                            Label(L("Open Website"), systemImage: "safari")
                        }
                    }
                }

                Section(L("Credentials")) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Username"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(entry.username.isEmpty ? "—" : entry.username)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        if !entry.username.isEmpty {
                            Button {
                                UIPasteboard.general.string = entry.username
                                flashCopied(L("Username copied"))
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L("Copy Username"))
                        }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Password"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(revealedPassword ?? "••••••••••••")
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Button {
                            Task { await toggleReveal() }
                        } label: {
                            Image(systemName: revealedPassword == nil ? "eye" : "eye.slash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(revealedPassword == nil ? L("Reveal Password") : L("Hide Password"))

                        Button {
                            Task { await copyPassword() }
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L("Copy Password"))
                    }

                    if !entry.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Notes"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(entry.notes)
                                .font(.subheadline)
                                .textSelection(.enabled)
                        }
                    }
                }

                if let copiedLabel {
                    Section {
                        Label(copiedLabel, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(tokens.accent)
                    }
                }

                Section {
                    Button {
                        Task {
                            guard let plain = await authenticateAndDecrypt() else {
                                return
                            }
                            onEdit(plain)
                        }
                    } label: {
                        Label(L("Edit Password…"), systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        isConfirmingDelete = true
                    } label: {
                        Label(L("Delete Password"), systemImage: "trash")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(entry.siteHost)
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase != .active {
                    revealedPassword = nil
                }
            }
            .alert(L("Delete Password?"), isPresented: $isConfirmingDelete) {
                Button(L("Delete"), role: .destructive) {
                    onDelete()
                }
                Button(L("Cancel"), role: .cancel) {}
            } message: {
                Text(L("This will permanently remove the saved password for \(entry.siteHost)."))
            }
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
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 380, idealHeight: 440)
        #endif
    }

    private func authenticateAndDecrypt() async -> String? {
        if !isSessionAuthenticated {
            let ok = await PasswordVaultUtilities.authenticateOwner(
                reason: L("Authenticate to access saved password.")
            )
            guard ok else { return nil }
            isSessionAuthenticated = true
        }
        return await vault.decryptPassword(entryID: entry.id, profileID: entry.profileID)
    }

    private func toggleReveal() async {
        if revealedPassword != nil {
            revealedPassword = nil
            return
        }
        if let plain = await authenticateAndDecrypt() {
            revealedPassword = plain
        }
    }

    private func copyPassword() async {
        guard let plain = await authenticateAndDecrypt() else { return }
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: plain]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(60)
            ]
        )
        flashCopied(L("Password copied"))
    }

    private func flashCopied(_ text: String) {
        copiedLabel = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if copiedLabel == text {
                copiedLabel = nil
            }
        }
    }
}

// MARK: - Add / Edit Sheet with Built-In Strong Password Generator

private struct PasswordEntryEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dysprosiumTokens) private var tokens

    let profileID: String
    let existing: (SavedPasswordEntry, String)?
    let vault: PasswordVaultStore
    let onSaved: () -> Void

    @State private var website: String = ""
    @State private var title: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var notes: String = ""
    @State private var showPlainPassword: Bool = false
    @State private var saveErrorMessage: String?

    private var canSave: Bool {
        PasswordVaultUtilities.canonicalOrigin(fromRawString: website) != nil && !password.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L("Website")) {
                    TextField(L("Website (e.g. github.com)"), text: $website)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                    TextField(L("Title (optional)"), text: $title)
                }

                Section(L("Credentials")) {
                    TextField(L("Username or Email"), text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)

                    HStack(spacing: 8) {
                        if showPlainPassword {
                            TextField(L("Password"), text: $password)
                                .font(.body.monospaced())
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        } else {
                            SecureField(L("Password"), text: $password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }

                        Button {
                            showPlainPassword.toggle()
                        } label: {
                            Image(systemName: showPlainPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        password = PasswordVaultUtilities.generateStrongPassword(length: 20, includeSymbols: true)
                        showPlainPassword = true
                    } label: {
                        Label(L("Generate Strong Password"), systemImage: "wand.and.stars")
                            .foregroundStyle(tokens.accent)
                    }
                }

                Section(L("Notes")) {
                    TextField(L("Optional notes"), text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .navigationTitle(existing == nil ? L("Add Password") : L("Edit Password"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Label(L("Cancel"), systemImage: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            guard let canonicalOrigin = PasswordVaultUtilities.canonicalOrigin(fromRawString: website),
                                  let host = PasswordVaultUtilities.normalizedHost(from: canonicalOrigin) else {
                                saveErrorMessage = L("Passwords can only be saved for HTTPS websites or localhost.")
                                return
                            }
                            let saved = await vault.saveCredential(
                                id: existing?.0.id,
                                profileID: profileID,
                                siteHost: host,
                                originURL: canonicalOrigin,
                                title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? host : title,
                                username: username,
                                password: password,
                                notes: notes
                            )
                            if saved != nil {
                                onSaved()
                                dismiss()
                            } else {
                                saveErrorMessage = vault.lastSaveErrorMessage ?? L("Could not save password to the vault.")
                            }
                        }
                    } label: {
                        Label(L("Save"), systemImage: "checkmark")
                    }
                    .disabled(!canSave)
                }
            }
            .alert(
                L("Could Not Save Password"),
                isPresented: Binding(
                    get: { saveErrorMessage != nil },
                    set: { if !$0 { saveErrorMessage = nil } }
                )
            ) {
                Button(L("OK"), role: .cancel) {
                    saveErrorMessage = nil
                }
            } message: {
                Text(saveErrorMessage ?? "")
            }
            .onAppear {
                if let (entry, plain) = existing {
                    website = entry.originURL
                    title = entry.title
                    username = entry.username
                    password = plain
                    notes = entry.notes
                }
            }
        }
        #if targetEnvironment(macCatalyst)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 400, idealHeight: 460)
        #endif
    }
}

private struct PasswordCSVExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var csvText: String

    init(csvText: String) {
        self.csvText = csvText
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let text = String(data: data, encoding: .utf8) {
            self.csvText = text
        } else {
            self.csvText = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(csvText.utf8))
    }
}
