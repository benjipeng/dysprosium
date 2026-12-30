import Foundation
import ObjectiveC.runtime
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit
import XCTest
@testable import Dysprosium

final class CustomSaveFolderAndTabsTests: XCTestCase {

    // MARK: - 1. LiveContainer `DocumentPicker.m` Inbox Rejection & Real Read/Write Verification

    func testRejectsTemporaryAndLiveContainerInboxURLs() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dys-test-inbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        XCTAssertTrue(CustomSaveFolderManager.isRejectedInboxOrTemporaryURL(tmpDir))

        let lcInbox = URL(fileURLWithPath: "/private/var/mobile/Containers/Data/Application/1234/tmp/com.example-Inbox/Downloads")
        XCTAssertTrue(CustomSaveFolderManager.isRejectedInboxOrTemporaryURL(lcInbox))

        let validDocs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DysprosiumCustomFolderTest", isDirectory: true)
        XCTAssertFalse(CustomSaveFolderManager.isRejectedInboxOrTemporaryURL(validDocs))

        // Friendly root folder display names for iOS Files providers
        let localRoot = URL(fileURLWithPath: "/private/var/mobile/Containers/Shared/AppGroup/1234/File Provider Storage", isDirectory: true)
        XCTAssertEqual(CustomSaveFolderManager.cleanFolderName(for: localRoot), "On My iPhone")
        XCTAssertEqual(CustomSaveFolderManager.displayBreadcrumb(for: localRoot), "On My iPhone")

        let iCloudRoot = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        XCTAssertEqual(CustomSaveFolderManager.cleanFolderName(for: iCloudRoot), "iCloud Drive")
        XCTAssertEqual(CustomSaveFolderManager.displayBreadcrumb(for: iCloudRoot), "iCloud Drive")

        let iCloudSub = iCloudRoot.appendingPathComponent("Papers", isDirectory: true)
        XCTAssertEqual(CustomSaveFolderManager.cleanFolderName(for: iCloudSub), "Papers")
        XCTAssertEqual(CustomSaveFolderManager.displayBreadcrumb(for: iCloudSub), "iCloud Drive › Papers")
    }

    // MARK: - 2. Per-Host Bookmark Isolation, Atomic Commit, Single-Truth Scan & Clean Reset

    @MainActor
    func testCustomSaveFolderLifecycleSingleTruthScanAndAtomicCommit() async throws {
        let fm = FileManager.default
        let docsRoot = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let customDir = docsRoot.appendingPathComponent("CustomSaveTest-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: customDir, withIntermediateDirectories: true)

        let manager = CustomSaveFolderManager.shared
        let previousRecord = CustomSaveFolderManager.loadRecord()
        defer {
            _ = manager.resetToDefaultFolder()
            manager.dismissPendingMoveOffer()
            if let previousRecord {
                CustomSaveFolderManager.saveRecord(previousRecord)
            }
            try? fm.removeItem(at: customDir)
        }

        // Seed a file inside default internal downloads to verify single-truth exclusion once custom folder activates
        let defaultMarker = LiveContainerEnvironment.defaultDownloadsDirectory
            .appendingPathComponent("internal-only-\(UUID().uuidString.prefix(6)).txt")
        try Data("internal".utf8).write(to: defaultMarker, options: .atomic)
        defer { try? fm.removeItem(at: defaultMarker) }

        // 1. Adopt custom folder
        let outcome = manager.adoptPickedFolder(customDir)
        switch outcome {
        case .activated(let folderName, _, _):
            XCTAssertEqual(folderName, customDir.lastPathComponent)
        default:
            XCTFail("Expected .activated, got \(outcome)")
        }
        manager.dismissPendingMoveOffer()

        XCTAssertTrue(manager.status.isCustomActive)
        XCTAssertTrue(LiveContainerEnvironment.isUsingCustomDownloadsFolder)
        XCTAssertEqual(
            LiveContainerEnvironment.downloadsDirectory.standardizedFileURL.path,
            customDir.standardizedFileURL.path
        )

        // 2. Commit staged files atomically (collision-safe naming)
        let stage1 = fm.temporaryDirectory.appendingPathComponent("stage1-\(UUID().uuidString).pdf")
        let stage2 = fm.temporaryDirectory.appendingPathComponent("stage2-\(UUID().uuidString).pdf")
        try Data("PDF-BYTES-1".utf8).write(to: stage1)
        try Data("PDF-BYTES-2".utf8).write(to: stage2)
        defer {
            try? fm.removeItem(at: stage1)
            try? fm.removeItem(at: stage2)
        }

        let committed1 = try LiveContainerEnvironment.commitStagedFile(
            from: stage1,
            toDirectory: LiveContainerEnvironment.downloadsDirectory,
            preferredFilename: "paper.pdf",
            removeSource: true
        )
        let committed2 = try LiveContainerEnvironment.commitStagedFile(
            from: stage2,
            toDirectory: LiveContainerEnvironment.downloadsDirectory,
            preferredFilename: "paper.pdf",
            removeSource: true
        )
        XCTAssertEqual(committed1.lastPathComponent, "paper.pdf")
        XCTAssertEqual(committed2.lastPathComponent, "paper (2).pdf")
        XCTAssertFalse(fm.fileExists(atPath: stage1.path), "Staged source must be cleaned when removeSource == true")
        XCTAssertEqual(try Data(contentsOf: committed1), Data("PDF-BYTES-1".utf8))
        XCTAssertEqual(try Data(contentsOf: committed2), Data("PDF-BYTES-2".utf8))

        // 3. Single-truth scan must see ONLY files in customDir (never mixing internal-only legacy files)
        let scanned = LiveContainerEnvironment.scanDownloadedFiles()
        let scannedNames = Set(scanned.map(\.filename))
        XCTAssertEqual(scannedNames, Set(["paper.pdf", "paper (2).pdf"]))
        XCTAssertFalse(scannedNames.contains(defaultMarker.lastPathComponent))

        // 4. Simulate sibling LiveContainer 2 record (bookmark only exists for another host ID) -> `.needsHostGrant`
        let siblingRecord = CustomSaveFolderManager.SharedFolderRecord(
            folderName: customDir.lastPathComponent,
            breadcrumb: "Files › \(customDir.lastPathComponent)",
            canonicalPathHint: customDir.standardizedFileURL.path,
            bookmarksByHost: ["com.kdt.LiveContainer99.SIMULATED": Data([0x01, 0x02])]
        )
        CustomSaveFolderManager.saveRecord(siblingRecord)
        manager.resolveInBackgroundIfNeeded()

        if case .needsHostGrant(let expectedName, _, let hint) = manager.status {
            XCTAssertEqual(expectedName, customDir.lastPathComponent)
            XCTAssertEqual(hint, customDir.standardizedFileURL.path)
        } else {
            XCTFail("Expected .needsHostGrant when current host has no bookmark, got \(manager.status)")
        }

        // 5. Picking a DIFFERENT folder during `.needsHostGrant` triggers mismatch guard (prevents split-brain)
        let otherDir = docsRoot.appendingPathComponent("OtherFolder-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: otherDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: otherDir) }

        let mismatch = manager.adoptPickedFolder(otherDir, forceSwitchSharedTarget: false)
        if case .confirmSwitchFromExpected(_, let pickedName, let expectedName) = mismatch {
            XCTAssertEqual(pickedName, otherDir.lastPathComponent)
            XCTAssertEqual(expectedName, customDir.lastPathComponent)
        } else {
            XCTFail("Expected .confirmSwitchFromExpected, got \(mismatch)")
        }

        // 6. Picking the MATCHING folder silently links LC 2 with zero move prompt
        let linked = manager.adoptPickedFolder(customDir, forceSwitchSharedTarget: false)
        XCTAssertEqual(linked, .linkedExistingSharedFolder(folderName: customDir.lastPathComponent))
        XCTAssertTrue(manager.status.isCustomActive)

        // 7. Reset back to default cleanly
        let resetOffer = manager.resetToDefaultFolder()
        XCTAssertEqual(resetOffer.movableFileCount, 2)
        manager.dismissPendingMoveOffer()
        XCTAssertEqual(manager.status, .defaultInternal)
        XCTAssertFalse(LiveContainerEnvironment.isUsingCustomDownloadsFolder)
    }

    // MARK: - 3. Live PDF Appearance Broadcast Updates All Open PDF Tabs

    @MainActor
    func testPDFAppearanceModeBroadcastUpdatesActiveAndBackgroundPDFDocuments() async throws {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400))
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        }
        let tempPDF = PDFTabDocument.makeTemporaryPreviewFileURL(tabID: UUID(), suggestedFilename: "broadcast-test.pdf")
        try data.write(to: tempPDF, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempPDF) }

        let tempStateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dys-tabs-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempStateDir) }

        let store = CleanroomBrowserStore(customStateDirectory: tempStateDir)
        let previousAppearance = store.pdfAppearanceMode
        defer { store.pdfAppearanceMode = previousAppearance }

        store.pdfAppearanceMode = .original
        let pdfTab = store.openLocalPDFTab(fileURL: tempPDF, displayTitle: "broadcast-test.pdf")

        let deadline = ContinuousClock.now + .seconds(3)
        while pdfTab.activePDF == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        let doc = try XCTUnwrap(pdfTab.activePDF)
        XCTAssertEqual(doc.document.appearanceMode, .original)

        // Switching appearance updates the live `ThemedPDFDocument` immediately
        store.pdfAppearanceMode = .dark
        XCTAssertEqual(doc.document.appearanceMode, .dark)

        store.pdfAppearanceMode = .paper
        XCTAssertEqual(doc.document.appearanceMode, .paper)
    }

    // MARK: - 4. LiveContainer `DocumentPicker.m` Folder-Picker & `DOCConfiguration` Self-Heal

    @MainActor
    func testLiveContainerDocumentPickerBypassPreservesSoleFolderTypeAndOpenInPlace() throws {
        @MainActor
        enum Probe {
            static var poisonedInitCalled = false
            static var poisonedMultiCalled = false
            static var unswizzledContentTypes: [UTType] = []
            static var unswizzledAsCopy: Bool?
            static var unswizzledMultiFlag: Bool?
            static var didSwizzle = false
        }

        final class SimulatedLCSwizzledPicker: UIDocumentPickerViewController {
            override init(forOpeningContentTypes contentTypes: [UTType], asCopy: Bool) {
                Probe.unswizzledContentTypes = contentTypes
                Probe.unswizzledAsCopy = asCopy
                super.init(forOpeningContentTypes: contentTypes, asCopy: asCopy)
            }

            // Before exchange: simulates LiveContainer's poisoned hook; after `method_exchangeImplementations`,
            // this selector holds the REAL `init(forOpeningContentTypes:asCopy:)` IMP above (identical to DocumentPicker.m).
            @objc(hook_initForOpeningContentTypes:asCopy:)
            func lcPoisonedInit(forOpeningContentTypes contentTypes: [UTType], asCopy: Bool) -> Self {
                Probe.poisonedInitCalled = true
                let swappedSel = NSSelectorFromString("hook_initForOpeningContentTypes:asCopy:")
                let origIMP = method_getImplementation(class_getInstanceMethod(SimulatedLCSwizzledPicker.self, swappedSel)!)
                typealias InitIMP = @convention(c) (UnsafeMutableRawPointer, Selector, NSArray, ObjCBool) -> UnsafeMutableRawPointer
                let callOrig = unsafeBitCast(origIMP, to: InitIMP.self)
                let ptr = callOrig(Unmanaged.passRetained(self).toOpaque(), swappedSel, [UTType.item, UTType.folder] as NSArray, ObjCBool(true))
                return Unmanaged<Self>.fromOpaque(ptr).takeRetainedValue()
            }

            override var allowsMultipleSelection: Bool {
                get { super.allowsMultipleSelection }
                set {
                    Probe.unswizzledMultiFlag = newValue
                    super.allowsMultipleSelection = newValue
                }
            }

            @objc(hook_setAllowsMultipleSelection:)
            func lcPoisonedSetAllowsMultipleSelection(_ allows: Bool) {
                Probe.poisonedMultiCalled = true
                let swappedSel = NSSelectorFromString("hook_setAllowsMultipleSelection:")
                let origIMP = method_getImplementation(class_getInstanceMethod(SimulatedLCSwizzledPicker.self, swappedSel)!)
                typealias SetBoolIMP = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
                unsafeBitCast(origIMP, to: SetBoolIMP.self)(self, swappedSel, ObjCBool(true))
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }
        }

        // Perform the exact `method_exchangeImplementations` swizzles from LiveContainer's `TweakLoader/DocumentPicker.m`.
        let origInit = try XCTUnwrap(class_getInstanceMethod(SimulatedLCSwizzledPicker.self, NSSelectorFromString("initForOpeningContentTypes:asCopy:")))
        let hookInit = try XCTUnwrap(class_getInstanceMethod(SimulatedLCSwizzledPicker.self, NSSelectorFromString("hook_initForOpeningContentTypes:asCopy:")))
        let origMulti = try XCTUnwrap(class_getInstanceMethod(SimulatedLCSwizzledPicker.self, NSSelectorFromString("setAllowsMultipleSelection:")))
        let hookMulti = try XCTUnwrap(class_getInstanceMethod(SimulatedLCSwizzledPicker.self, NSSelectorFromString("hook_setAllowsMultipleSelection:")))

        let realOriginalIMPs: Set<UnsafeRawPointer> = [
            UnsafeRawPointer(method_getImplementation(origInit)),
            UnsafeRawPointer(method_getImplementation(origMulti))
        ]
        let isOriginal: (IMP) -> Bool = { imp in
            realOriginalIMPs.contains(UnsafeRawPointer(imp))
        }

        // Case A: LiveContainer default (`doSymlinkInbox == false`): ONLY `initForOpeningContentTypes:asCopy:` is swizzled,
        // while `hook_setAllowsMultipleSelection:` exists as an UNSWIZZLED category method that must NOT be called (would recurse!).
        if !Probe.didSwizzle {
            Probe.didSwizzle = true
            method_exchangeImplementations(origInit, hookInit)
        }

        let initialDir = FileManager.default.temporaryDirectory
        let defaultPicker = LiveContainerDocumentPickerBridge.makeFolderPickerController(
            initialDirectoryURL: initialDir,
            pickerClass: SimulatedLCSwizzledPicker.self,
            isOriginalImplementation: isOriginal
        )
        XCTAssertTrue(defaultPicker is SimulatedLCSwizzledPicker)
        XCTAssertFalse(Probe.poisonedInitCalled, "Must bypass LiveContainer's poisoned [.item, .folder] swizzle")
        XCTAssertFalse(Probe.poisonedMultiCalled, "Must NOT invoke unswizzled hook_setAllowsMultipleSelection: category method")
        XCTAssertEqual(Probe.unswizzledContentTypes, [.folder], "Folder picker must pass sole [.folder] to Apple's initializer")
        XCTAssertEqual(Probe.unswizzledAsCopy, false, "Folder picker must open in-place (asCopy == false)")
        XCTAssertEqual(Probe.unswizzledMultiFlag, false, "Default path must invoke canonical allowsMultipleSelection = false")
        XCTAssertFalse(defaultPicker.allowsMultipleSelection)
        XCTAssertEqual(defaultPicker.directoryURL?.standardizedFileURL.path, initialDir.standardizedFileURL.path)

        // Case B: Legacy Fix File Picker (`doSymlinkInbox == true`): BOTH `init` and `setAllowsMultipleSelection:` are swizzled.
        method_exchangeImplementations(origMulti, hookMulti)
        defer { method_exchangeImplementations(origMulti, hookMulti) }
        Probe.unswizzledMultiFlag = nil

        let legacyPicker = LiveContainerDocumentPickerBridge.makeFolderPickerController(
            initialDirectoryURL: initialDir,
            pickerClass: SimulatedLCSwizzledPicker.self,
            isOriginalImplementation: isOriginal
        )
        XCTAssertFalse(Probe.poisonedInitCalled)
        XCTAssertFalse(Probe.poisonedMultiCalled, "Must bypass swizzled forced-multiselect hook")
        XCTAssertEqual(Probe.unswizzledMultiFlag, false)
        XCTAssertFalse(legacyPicker.allowsMultipleSelection)
    }

    @MainActor
    func testLiveContainerHostIdentifierFixOverridesSpoofedGuestBundleIDAndVerifiesDOCConfiguration() throws {
        final class SimulatedDOCConfiguration: NSObject {
            @objc dynamic var hostIdentifier: String?
        }

        let installed = LiveContainerDocumentPickerBridge.installHostIdentifierFix(
            on: SimulatedDOCConfiguration.self,
            hostBundleID: "com.kdt.livecontainer.6NH22AYRHG"
        )
        XCTAssertTrue(installed)

        let cfg = SimulatedDOCConfiguration()
        cfg.perform(NSSelectorFromString("setHostIdentifier:"), with: "com.appautomaton.dysprosium")
        XCTAssertEqual(
            cfg.hostIdentifier,
            "com.kdt.livecontainer.6NH22AYRHG",
            "Host identifier fix must substitute real host bundle ID for spoofed guest bundle ID"
        )

        // Verify iOS 27.2 runtime exposes `DOCConfiguration.setHostIdentifier:` and `UIDocumentPickerViewController`
        // initializers inside Apple's `/System/Library/` image so `dladdr` swizzle detection works deterministically.
        _ = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        let realPickerInit = try XCTUnwrap(
            class_getInstanceMethod(UIDocumentPickerViewController.self, NSSelectorFromString("initForOpeningContentTypes:asCopy:"))
        )
        let pickerInitPath = LiveContainerDocumentPickerBridge.imagePath(for: method_getImplementation(realPickerInit))
        XCTAssertTrue(
            LiveContainerDocumentPickerBridge.isAppleSystemImplementation(method_getImplementation(realPickerInit)),
            "Stock UIKit initForOpeningContentTypes:asCopy: resolved to \(String(describing: pickerInitPath))"
        )
        let realDOCClass: AnyClass? = NSClassFromString("DOCConfiguration")
        XCTAssertNotNil(realDOCClass, "DOCConfiguration must be present in iOS 27.2 DocumentManagerCore")
        if let realDOCClass {
            let realSetHost = try XCTUnwrap(
                class_getInstanceMethod(realDOCClass, NSSelectorFromString("setHostIdentifier:"))
            )
            let setHostPath = LiveContainerDocumentPickerBridge.imagePath(for: method_getImplementation(realSetHost))
            XCTAssertTrue(
                LiveContainerDocumentPickerBridge.isAppleSystemImplementation(method_getImplementation(realSetHost)),
                "Stock DOCConfiguration.setHostIdentifier: resolved to \(String(describing: setHostPath))"
            )
        }
    }

    @MainActor
    func testCrossPlatformBoundaryDefaultsAndDecoupledAppAppearance() throws {
        // App Appearance must remain strictly decoupled from Web Dark Mode on both iOS/iPadOS and macOS.
        XCTAssertEqual(DysprosiumAppAppearance.system.userInterfaceStyle, .unspecified)
        XCTAssertNil(DysprosiumAppAppearance.system.colorScheme)
        XCTAssertEqual(DysprosiumAppAppearance.light.userInterfaceStyle, .light)
        XCTAssertEqual(DysprosiumAppAppearance.light.colorScheme, .light)
        XCTAssertEqual(DysprosiumAppAppearance.dark.userInterfaceStyle, .dark)
        XCTAssertEqual(DysprosiumAppAppearance.dark.colorScheme, .dark)

        // Verify the full decoupling policy matrix:
        // OS Light + App Appearance Dark + Web Dark Mode Auto/Off must keep WKWebView in Light Mode.
        XCTAssertEqual(
            CleanroomWebKitSession.resolvedWebViewInterfaceStyle(
                effectiveDarkEnabled: true,
                modeBehavior: .auto,
                presetIsDarkScheme: true,
                appAppearance: .dark,
                systemInterfaceStyle: .light
            ),
            .light
        )
        XCTAssertEqual(
            CleanroomWebKitSession.resolvedWebViewInterfaceStyle(
                effectiveDarkEnabled: false,
                modeBehavior: .off,
                presetIsDarkScheme: true,
                appAppearance: .dark,
                systemInterfaceStyle: .light
            ),
            .light
        )
        // OS Dark + App Appearance Light + Web Dark Mode Auto must still follow OS Dark Mode.
        XCTAssertEqual(
            CleanroomWebKitSession.resolvedWebViewInterfaceStyle(
                effectiveDarkEnabled: true,
                modeBehavior: .auto,
                presetIsDarkScheme: true,
                appAppearance: .light,
                systemInterfaceStyle: .dark
            ),
            .dark
        )
        // Web Dark Mode On forces preset scheme regardless of OS or App Appearance.
        XCTAssertEqual(
            CleanroomWebKitSession.resolvedWebViewInterfaceStyle(
                effectiveDarkEnabled: true,
                modeBehavior: .on,
                presetIsDarkScheme: true,
                appAppearance: .light,
                systemInterfaceStyle: .light
            ),
            .dark
        )
        XCTAssertEqual(
            CleanroomWebKitSession.resolvedWebViewInterfaceStyle(
                effectiveDarkEnabled: true,
                modeBehavior: .on,
                presetIsDarkScheme: false,
                appAppearance: .dark,
                systemInterfaceStyle: .dark
            ),
            .light
        )
        // App Appearance System leaves Auto/Off unspecified so UIKit tracks OS automatically.
        XCTAssertEqual(
            CleanroomWebKitSession.resolvedWebViewInterfaceStyle(
                effectiveDarkEnabled: true,
                modeBehavior: .auto,
                presetIsDarkScheme: true,
                appAppearance: .system,
                systemInterfaceStyle: .light
            ),
            .unspecified
        )

        let probeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dy-platform-boundary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: probeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: probeDir) }

        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(BrowserUserAgentProfile.platformDefault, .macosSafari)
        XCTAssertEqual(
            CustomSaveFolderManager.displayBreadcrumb(for: probeDir),
            L("Finder › \(probeDir.lastPathComponent)"),
            "Mac Catalyst custom folders must display Finder breadcrumb"
        )
        let bookmark = try XCTUnwrap(CustomSaveFolderManager.createPersistentBookmark(for: probeDir))
        var isStale = false
        let resolved = try XCTUnwrap(CustomSaveFolderManager.resolvePersistentBookmark(bookmark, isStale: &isStale))
        XCTAssertEqual(resolved.standardizedFileURL.path, probeDir.standardizedFileURL.path)

        // Verify Mac dedicated Clash Verge loopback proxy override only engages on port 7897 (or explicit UserDefaults),
        // parses both NSNumber and String ("0" disables), and never hijacks unrelated local proxies (e.g. Charles 8888).
        let clashBase = SystemProxyBridge.ProxyDescriptor(
            kind: .httpConnect,
            host: "127.0.0.1",
            port: 7897,
            excludedDomains: ["localhost"]
        )
        let overridden = SystemProxyBridge.resolveMacDedicatedLoopbackOverride(
            base: clashBase,
            configuredRawValue: nil,
            portProbe: { $0 == 7899 }
        )
        XCTAssertEqual(overridden.port, 7899)

        let charlesBase = SystemProxyBridge.ProxyDescriptor(
            kind: .httpConnect,
            host: "127.0.0.1",
            port: 8888,
            excludedDomains: ["localhost"]
        )
        let untouchedCharles = SystemProxyBridge.resolveMacDedicatedLoopbackOverride(
            base: charlesBase,
            configuredRawValue: nil,
            portProbe: { _ in true }
        )
        XCTAssertEqual(untouchedCharles.port, 8888, "Non-Clash loopback proxy must never be hijacked by default 7899 override")

        let disabledByString = SystemProxyBridge.resolveMacDedicatedLoopbackOverride(
            base: clashBase,
            configuredRawValue: "0",
            portProbe: { _ in true }
        )
        XCTAssertEqual(disabledByString.port, 7897, "String '0' from `defaults write` must disable the dedicated proxy override")

        let customByString = SystemProxyBridge.resolveMacDedicatedLoopbackOverride(
            base: charlesBase,
            configuredRawValue: "7901",
            portProbe: { $0 == 7901 }
        )
        XCTAssertEqual(customByString.port, 7901)
        #else
        XCTAssertEqual(BrowserUserAgentProfile.platformDefault, .iosSafari)
        XCTAssertEqual(
            CustomSaveFolderManager.displayBreadcrumb(for: probeDir),
            L("Files › \(probeDir.lastPathComponent)"),
            "iOS custom folders must preserve Files.app breadcrumb"
        )
        #endif
    }

    @MainActor
    func testLiveWebViewPrefersColorSchemeDecoupledFromAppAppearance() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = try XCTUnwrap(scene.windows.first)

        let appearanceStore = DysprosiumAppAppearanceStore.shared
        let darkEngine = DarkReaderEngine.shared
        let savedAppearance = appearanceStore.selection
        let savedBehavior = darkEngine.modeBehavior
        let savedPreset = darkEngine.themePreset
        let savedWindowStyle = window.overrideUserInterfaceStyle

        let session = CleanroomWebKitSession(isPrivate: true)
        let webView = session.ensureWebView()
        webView.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        window.addSubview(webView)

        defer {
            webView.removeFromSuperview()
            appearanceStore.selection = savedAppearance
            darkEngine.modeBehavior = savedBehavior
            darkEngine.themePreset = savedPreset
            window.overrideUserInterfaceStyle = savedWindowStyle
        }

        // Load a minimal document with color-scheme support so matchMedia reflects WKWebView's live trait.
        webView.loadHTMLString(
            "<!doctype html><html><head><meta name='color-scheme' content='light dark'></head><body>probe</body></html>",
            baseURL: URL(string: "https://example.com/")
        )
        try await Task.sleep(for: .milliseconds(350))

        let baselineSystemStyle = appearanceStore.systemUserInterfaceStyle(for: scene)

        // 1. Force App Appearance = Dark while Web Dark Mode = Auto:
        //    scene system style must NOT be corrupted by UIWindow.overrideUserInterfaceStyle,
        //    and WKWebView must report the genuine OS style (NOT forced Dark on a Light OS!).
        darkEngine.modeBehavior = .auto
        darkEngine.themePreset = .obsidian
        appearanceStore.selection = .dark
        session.syncWebViewInterfaceStyle()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(
            appearanceStore.systemUserInterfaceStyle(for: scene),
            baselineSystemStyle,
            "UIWindow.overrideUserInterfaceStyle must never corrupt UIWindowScene's OS system appearance"
        )
        let autoMatchesDark = try await webView.evaluateJavaScript("window.matchMedia('(prefers-color-scheme: dark)').matches") as? Bool
        XCTAssertEqual(
            autoMatchesDark,
            baselineSystemStyle == .dark,
            "With App Appearance = Dark and Web Dark Mode = Auto, WKWebView prefers-color-scheme must match OS (\(baselineSystemStyle.rawValue)), not App Appearance"
        )

        // 2. Force App Appearance = Light while Web Dark Mode = On (Obsidian):
        //    WKWebView must report prefers-color-scheme: dark even inside a Light window!
        appearanceStore.selection = .light
        darkEngine.modeBehavior = .on
        darkEngine.themePreset = .obsidian
        session.applyAutoWebPageDarkMode(true)
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(window.overrideUserInterfaceStyle, .light)
        let onDarkMatchesDark = try await webView.evaluateJavaScript("window.matchMedia('(prefers-color-scheme: dark)').matches") as? Bool
        XCTAssertEqual(
            onDarkMatchesDark,
            true,
            "With App Appearance = Light and Web Dark Mode = On (Obsidian), WKWebView must report prefers-color-scheme: dark"
        )

        // 3. Force App Appearance = Dark while Web Dark Mode = On (Paper):
        //    WKWebView must report prefers-color-scheme: light even inside a Dark window!
        appearanceStore.selection = .dark
        darkEngine.themePreset = .paper
        session.applyAutoWebPageDarkMode(true)
        try await Task.sleep(for: .milliseconds(150))

        let onPaperMatchesDark = try await webView.evaluateJavaScript("window.matchMedia('(prefers-color-scheme: dark)').matches") as? Bool
        XCTAssertEqual(
            onPaperMatchesDark,
            false,
            "With App Appearance = Dark and Web Dark Mode = On (Paper), WKWebView must report prefers-color-scheme: light"
        )
    }

    #if targetEnvironment(macCatalyst)
    @MainActor
    func testMacTabDragReordersBothEndsAndKeepsItsOrigin() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CleanroomBrowserStore(customStateDirectory: directory)
        let a = store.activeTabID
        store.openNewTab(isPrivate: false, activate: false)
        let b = try XCTUnwrap(store.activeProfileTabs.last?.id)

        for stride: CGFloat in [89, 177] {
            var drag = MacTabDrag(tabID: a, startIndex: 0)
            func move(_ delta: CGFloat) throws {
                let target = try XCTUnwrap(drag.update(translation: delta, stride: stride, tabs: store.activeProfileTabs))
                XCTAssertTrue(store.moveTab(id: a, toSlotOf: target))
            }

            XCTAssertNil(drag.update(translation: stride * 0.49, stride: stride, tabs: store.activeProfileTabs))
            try move(stride * 0.51)
            XCTAssertEqual(store.activeProfileTabs.map(\.id), [b, a])
            XCTAssertEqual(drag.offset, -stride * 0.49, accuracy: 0.01)
            XCTAssertNil(drag.update(translation: stride * 3, stride: stride, tabs: store.activeProfileTabs))
            XCTAssertEqual(drag.offset, 0)
            try move(stride * 0.2)
            XCTAssertEqual(store.activeProfileTabs.map(\.id), [a, b])

            try move(stride)
            drag = MacTabDrag(tabID: a, startIndex: 1)
            try move(-stride)
            XCTAssertEqual(store.activeProfileTabs.map(\.id), [a, b])
            XCTAssertEqual(store.activeTabID, a)
        }

        store.openNewTab(isPrivate: false, activate: false)
        let c = try XCTUnwrap(store.activeProfileTabs.last?.id)
        var fast = MacTabDrag(tabID: a, startIndex: 0)
        let target = try XCTUnwrap(fast.update(translation: 400, stride: 89, tabs: store.activeProfileTabs))
        XCTAssertEqual(target, c)
        XCTAssertTrue(store.moveTab(id: a, toSlotOf: target))
        XCTAssertEqual(store.activeProfileTabs.map(\.id), [b, c, a])
        XCTAssertTrue(store.setTabPinned(id: b, pinned: true))
        XCTAssertEqual(fast.update(translation: -400, stride: 89, tabs: store.activeProfileTabs), c)
        var pinned = MacTabDrag(tabID: b, startIndex: 0)
        XCTAssertNil(pinned.update(translation: 400, stride: 89, tabs: store.activeProfileTabs))
        XCTAssertEqual(pinned.offset, 0)
    }

    @MainActor
    func testMacTitlebarTabStripVisibilityFullWidthAndMenuCommands() async throws {
        // 1. Verify UIApplication (always in the Mac Catalyst responder chain) responds to all menu commands.
        XCTAssertTrue(UIApplication.shared.responds(to: #selector(UIApplication.dysprosiumHandleNewTabCommand(_:))))
        XCTAssertTrue(UIApplication.shared.responds(to: #selector(UIApplication.dysprosiumHandleCloseTabCommand(_:))))
        XCTAssertTrue(UIApplication.shared.responds(to: #selector(UIApplication.dysprosiumHandleNewPrivateTabCommand(_:))))
        XCTAssertTrue(UIApplication.shared.responds(to: #selector(UIApplication.dysprosiumHandleReopenClosedTabCommand(_:))))

        var receivedNewTab = false
        var receivedCloseTab = false
        let t1 = NotificationCenter.default.addObserver(forName: .dysprosiumMacNewTab, object: nil, queue: .main) { _ in
            receivedNewTab = true
        }
        let t2 = NotificationCenter.default.addObserver(forName: .dysprosiumMacCloseTab, object: nil, queue: .main) { _ in
            receivedCloseTab = true
        }
        defer {
            NotificationCenter.default.removeObserver(t1)
            NotificationCenter.default.removeObserver(t2)
        }
        UIApplication.shared.dysprosiumHandleNewTabCommand(nil)
        UIApplication.shared.dysprosiumHandleCloseTabCommand(nil)
        XCTAssertTrue(receivedNewTab, "Cmd+T menu action must fire dysprosiumMacNewTab notification")
        XCTAssertTrue(receivedCloseTab, "Cmd+W menu action must fire dysprosiumMacCloseTab notification")

        // 2. Attach our REAL MacTitlebarTabStripContent inside NSToolbar onto the live test host UIWindowScene!
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousToolbar = scene.titlebar?.toolbar
        defer { scene.titlebar?.toolbar = previousToolbar }
        let window = try XCTUnwrap(scene.windows.first)
        let coord = MacTitlebarTabStripBridge.Coordinator()
        let store = CleanroomBrowserStore()
        var tabSelection: RootWorkspaceView.WorkspaceTab = .browser
        let hostModel = coord.ensureHostModel(
            browserStore: store,
            activeTab: tabSelection,
            tokens: DysprosiumThemeStore.shared.tokens,
            locale: .current,
            colorScheme: nil,
            windowWidth: window.bounds.width,
            onSelectWorkspaceTab: { tabSelection = $0 },
            onOpenTabOverview: {},
            onNewProfile: {},
            onManageProfiles: {}
        )
        coord.attachIfNeeded(
            to: window,
            hostModel: hostModel,
            windowWidth: window.bounds.width,
            interfaceStyle: .unspecified
        )
        try await Task.sleep(for: .milliseconds(300))

        let toolbar = try XCTUnwrap(scene.titlebar?.toolbar)
        let visibleItems = toolbar.visibleItems ?? []
        let allItems = toolbar.items
        let tabStripItem = visibleItems.first(where: { $0.itemIdentifier == MacTitlebarTabStripBridge.Coordinator.tabStripItemID }) as? NSUIViewToolbarItem
        let overviewItem = visibleItems.first(where: { $0.itemIdentifier == MacTitlebarTabStripBridge.Coordinator.tabOverviewItemID }) as? NSUIViewToolbarItem
        let hasFlexibleSpace = visibleItems.contains(where: { $0.itemIdentifier == .flexibleSpace })
        let itemViewFrame: CGRect = tabStripItem?.uiView.frame ?? .zero
        let hostedFrame: CGRect = tabStripItem?.uiView.subviews.first?.frame ?? .zero

        print("MAC_TOOLBAR_DIAG realStrip windowBounds=\(window.bounds) allItems=\(allItems.count) visibleItems=\(visibleItems.count) hasFlex=\(hasFlexibleSpace) itemFrame=\(itemViewFrame) hostedFrame=\(hostedFrame) tabCount=\(store.tabs.count)")
        XCTAssertEqual(visibleItems.count, 3, "Toolbar must keep [tabStrip, flexibleSpace, tabOverview] visible without overflow")
        XCTAssertTrue(hasFlexibleSpace, "Titlebar must retain native .flexibleSpace for AppKit window dragging and zoom")
        XCTAssertNotNil(overviewItem, "Trailing tab overview toolbar item must stay visible")
        XCTAssertGreaterThanOrEqual(itemViewFrame.width, 140)
        XCTAssertLessThan(
            itemViewFrame.width,
            window.bounds.width - 140,
            "Tab strip width (\(itemViewFrame.width)) must stay below window width so native .flexibleSpace window-drag area remains accessible"
        )
        XCTAssertGreaterThanOrEqual(hostedFrame.height, 28)

        // Verify narrow width update (e.g. user resizes window down to 540 pt) keeps all items visible without overflow.
        coord.update(windowWidth: 540, interfaceStyle: .unspecified)
        try await Task.sleep(for: .milliseconds(150))
        let narrowVisible = toolbar.visibleItems ?? []
        let narrowFrame = (narrowVisible.first(where: { $0.itemIdentifier == MacTitlebarTabStripBridge.Coordinator.tabStripItemID }) as? NSUIViewToolbarItem)?.uiView.frame ?? .zero
        print("MAC_TOOLBAR_DIAG narrow540 visibleItems=\(narrowVisible.count) narrowFrame=\(narrowFrame)")
        XCTAssertEqual(narrowVisible.count, 3)
        XCTAssertGreaterThanOrEqual(narrowFrame.width, 140)
        XCTAssertLessThanOrEqual(narrowFrame.width, 400)
    }
    #endif

    func testAuxiliaryNetworkProfilesBindExplicitProxyAndHonorBypass() throws {
        let lanCIDR = try XCTUnwrap(SystemProxyBridge.CIDRBlock.parse("192.168.0.0/16"))
        let descriptor = SystemProxyBridge.ProxyDescriptor(
            kind: .httpConnect,
            host: "127.0.0.1",
            port: 7899,
            excludedDomains: ["localhost", "127.0.0.1", "local"],
            excludedCIDRs: [lanCIDR],
            excludeSimpleHostnames: true
        )
        let publicURL = try XCTUnwrap(URL(string: "https://example.com/favicon.ico"))
        let lanURL = try XCTUnwrap(URL(string: "http://192.168.50.10/style.css"))

        let profiles: [SystemProxyBridge.SessionProfile] = [
            .siteIcon,
            .darkReaderStylesheet,
            .contentBlockerSubscription
        ]

        for profile in profiles {
            let proxiedLease = SystemProxyBridge.acquireSessionLease(
                for: profile,
                targetURL: publicURL,
                descriptorOverride: .some(descriptor)
            )
            defer { proxiedLease.release() }

            XCTAssertEqual(proxiedLease.descriptor, descriptor, "Profile \(profile) must bind explicit proxy for public URLs")
            XCTAssertEqual(proxiedLease.session.configuration.proxyConfigurations.count, 1, "Profile \(profile) must configure explicit NW ProxyConfiguration")
            XCTAssertEqual(proxiedLease.session.configuration.httpShouldSetCookies, false)
            XCTAssertEqual(proxiedLease.session.configuration.httpCookieAcceptPolicy, .never)

            if profile == .darkReaderStylesheet {
                XCTAssertNil(proxiedLease.session.configuration.urlCache)
            }
            if profile == .siteIcon {
                let headers = proxiedLease.session.configuration.httpAdditionalHeaders as? [String: String]
                XCTAssertEqual(headers?["User-Agent"], HLSStreamEngine.iosSafariUserAgent)
            }

            let bypassLease = SystemProxyBridge.acquireSessionLease(
                for: profile,
                targetURL: lanURL,
                descriptorOverride: .some(descriptor)
            )
            defer { bypassLease.release() }

            XCTAssertNil(bypassLease.descriptor, "Profile \(profile) must bypass proxy for excluded RFC1918 URLs")
            XCTAssertTrue(bypassLease.session.configuration.proxyConfigurations.isEmpty)
        }
    }

    @MainActor
    func testMoveTabReordersWithinScopeAndRejectsCrossScopeMoves() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-tab-reorder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CleanroomBrowserStore(customStateDirectory: tempDir)
        let tabA = store.activeSession.id
        store.openNewTab(isPrivate: false, activate: false)
        store.openNewTab(isPrivate: false, activate: false)

        let regularIDs = store.activeProfileTabs.map(\.id)
        XCTAssertEqual(regularIDs.count, 3)
        let tabB = regularIDs[1]
        let tabC = regularIDs[2]
        XCTAssertEqual(store.activeTabID, tabA)

        // Move first tab to third slot: [A, B, C] -> [B, C, A]
        XCTAssertTrue(store.moveTab(id: tabA, toSlotOf: tabC))
        XCTAssertEqual(store.activeProfileTabs.map(\.id), [tabB, tabC, tabA])
        XCTAssertEqual(store.activeTabID, tabA, "Reordering must preserve activeTabID")

        // Move third tab back to first slot: [B, C, A] -> [A, B, C]
        XCTAssertTrue(store.moveTab(id: tabA, toSlotOf: tabB))
        XCTAssertEqual(store.activeProfileTabs.map(\.id), [tabA, tabB, tabC])

        // No-op self-move returns false
        XCTAssertFalse(store.moveTab(id: tabA, toSlotOf: tabA))

        // Private tabs reorder within Private scope and cannot mix with standard tabs
        store.openNewTab(isPrivate: true, activate: true)
        store.openNewTab(isPrivate: true, activate: false)
        let privateIDs = store.privateTabs.map(\.id)
        XCTAssertEqual(privateIDs.count, 2)
        let priv1 = privateIDs[0]
        let priv2 = privateIDs[1]

        XCTAssertFalse(store.moveTab(id: priv1, toSlotOf: tabA), "Cross-scope move between private and standard tabs must be rejected")
        XCTAssertTrue(store.moveTab(id: priv1, toSlotOf: priv2))
        XCTAssertEqual(store.privateTabs.map(\.id), [priv2, priv1])
        XCTAssertEqual(store.activeProfileTabs.map(\.id), [tabA, tabB, tabC])
    }
}
