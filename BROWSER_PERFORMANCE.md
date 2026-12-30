# Browser performance review

This is a source review of opening files, navigating webpages and switching tabs. It identifies work the app schedules and the order in which it happens. A possible delay or race below is a hypothesis unless the control flow itself establishes it. The source alone cannot establish frame rates, device timings or SSD wear.

The iOS and iPadOS app and the Mac Catalyst app share the browser store, per-tab session and document reader. The [Mac workspace](Dysprosium/Views/MacDesktopWorkspaceView.swift) adds a desktop tab strip and keeps the browser mounted when changing workspaces. A workspace switch, an already loaded tab and a restored tab exercise different paths.

## What to investigate first

| Priority | Interaction | Work established by the source | Observable consequence to check |
| --- | --- | --- | --- |
| 1 | Open a local PDF | The view can create a web view while PDFKit is loading. Publishing the document waits for a thumbnail. | Extra live web views, slower first page, earlier eviction of other tabs |
| 1 | Restore a saved tab | The main actor can wait for a database lock and copy a saved navigation state. | A pause before the page starts loading |
| 1 | Navigate again during cold startup | A delayed load checks the web view identity but can miss a newer navigation in the same view. | An older URL starts after a newer request |
| 2 | Open a file from a provider | Access and copying happen before the asynchronous document parse. | Unresponsive controls while a provider fetches the file |
| 2 | Switch live tabs or open the overview | The store assembles tab records before coalescing writes. PDF preview requests can repeat. | Work grows with the open tab count or page complexity |
| 2 | Open an unfamiliar site | A script cache miss can build and encode matched rules on the main actor. | Higher cost on the first navigation to a new rule set |

## Files and display

**Unnecessary WebKit allocation.** [LibraryVaultView.openEntry](Dysprosium/Views/LibraryVaultView.swift) routes PDFs to the browser, playable media to AVKit and other files to Quick Look. [CleanroomWebKitSession.openLocalPDF](Dysprosium/Core/ControlPlane/CleanroomWebKitSession.swift) sets the URL and loading flags before the reader has a document. In both branches of [BrowserWorkspaceView](Dysprosium/Views/Browser/BrowserWorkspaceView.swift), the start page is then hidden and the PDF host cannot mount yet. Reading `session.webView` calls `ensureWebView()`. A fresh local document can therefore allocate a web view even when there is no referring webpage. A locked document also takes the fallback branch. The appropriate invariant is zero new web views for a local PDF, with an existing referring view preserved for Back.

**First-page dependencies.** The detached parsing task in `openLocalPDF` returns the document, byte count, outline and a rendered page-zero preview together. The view cannot show the document until all four are ready. A tab departure calls `capturePreviewSnapshot()` again. [BrowserTabsSheet](Dysprosium/Views/Browser/BrowserTabsSheet.swift) also requests a preview on appearance. The PDF branch lacks the web branch's in-flight check. The first page can be independent of preview work. Any future reuse needs a document, page and appearance key, plus invalidation on teardown and memory pressure.

**External files.** [CleanroomBrowserStore.openLocalPDFTab](Dysprosium/Core/ControlPlane/CleanroomBrowserStore.swift) calls `copyItem` on the main actor for external files outside the vault. A local APFS copy gives little information about iCloud or another provider. Any asynchronous handoff must retain security-scoped access until the read completes and clean up only the owned temporary copy. Also check reload of an external preview. `reloadCurrentContent()` passes the existing temporary path back to `openLocalPDF`, whose dismissal schedules removal of that path before parsing finishes.

**Folding and rotation.** [NativePDFHostController.apply](Dysprosium/Views/Browser/NativePDFTabView.swift) changes the layout and jumps to the current page immediately. The host may still have the previous screen's bounds. [PDFDuoLayoutConfiguration](Dysprosium/Core/ControlPlane/PDFTabDocument.swift) can correctly select two pages while the reader loses its place. A regression check should compare the visible page before and after layout settles on a cover, a middle spread and the last page. A newer user navigation must take precedence.

**Video previews.** The file row and inspector both call `VideoThumbnailCache.loadOrGenerate`. The cache holds finished results by path. Two outstanding requests can decode the same file, and replacing a file at the same path can leave a stale result. Rapid selection changes also deserve attention because detached inspection tasks can finish after their view task is cancelled. Check the visible filename and metadata together.

## Webpages and tabs

**Restoration.** Follow `switchToTab` → `hydrateDeferredURLIfNeeded` → `resolveLazyInteractionStateIfNeeded` → [BrowserSQLiteStore.loadOpenTabInteractionState](Dysprosium/Core/ControlPlane/BrowserSQLiteStore.swift). The deferred closure is synchronous on the main actor. The database uses a lock, a prepared query and a BLOB copy. An ordinary live tab with no deferred state skips this query. A cross-profile switch can also synchronously load bookmarks, counts and uncached site rules in `applyActiveProfileMetadata`. Moving these reads requires rejecting stale results after navigation, history clearing or profile changes.

**Persistence.** In `persistOpenTabsSnapshot`, the store filters and maps tabs before it cancels the preceding write task and waits 120 ms. This path passes `captureLiveInteractionState: false`, so it does not serialize every live WebKit history on each switch. Coalescing the assembly would need to preserve profile isolation and the explicit flush on suspension.

**Cold navigation.** In `CleanroomWebKitSession.load`, the cold path awaits [fastRestoreCachedListsIfAvailable](Dysprosium/Core/ControlPlane/CleanroomContentBlocker.swift). Multiple callers can share that restore task. The continuation checks the view identity before calling `load` again but does not check the original navigation generation. Review two rapid URL submissions, Stop, and a switch to PDF while the restore is outstanding. Preserve the protection policy for every request.

**Rule installation.** The session checks a signature before reinstalling scripts. On a cache miss, `resolveCSSEntry`, `resolveProceduralEntry` and `resolveScriptletEntry` can synchronously build strings and hashes in the main-actor content blocker. A `nonisolated` builder still runs on its caller's thread when called synchronously. All three caches clear their contents at 128 entries. Compare cold and repeated visits with the same filtering and appearance settings before changing this policy.

## Remote verification coverage

The [workflow](.github/workflows/ci.yml) can run both XCTest suites and package both apps. Its [iOS test action](.github/actions/run-tests/action.yml) selects a single-display simulator and excludes Duo. The workflow has no base-versus-candidate timing comparison, and a successful package does not validate fold transitions. The runner label alone does not establish which physical machine runs a job.

For a future remote comparison, use the same runner class, SDK, configuration, posture and local fixtures on both revisions. Report first visible PDF content, web first contentful paint, tab reattachment and first animation callback separately. Distinguish a new web view, a reused view, a live tab and a restored tab. Record the request count, live web view count and main-thread stalls alongside the timing distribution. A real fold transition needs a Duo-capable runner. A simulator cannot establish physical-device or LiveContainer timing.
