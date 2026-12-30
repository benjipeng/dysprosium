# Browser performance review

## Scrolling complex webpages

A feed can reuse existing cards, append several subtrees, load images and update encapsulated components during a single gesture. A static article exercises WebKit scrolling but misses much of that work. Separate the site's own layout and painting from the app's injected scripts and native address bar.

| Source | Work during scrolling and after a pause |
| --- | --- |
| [Attribute and class scriptlets](Dysprosium/Core/ControlPlane/BrowserInjectedScripts+Scriptlets.swift) | When host rules require them, observe additions and relevant attribute changes. Match simple selectors on changed elements or subtrees. Keep document matching for selectors with contextual dependencies. |
| [Procedural ad filtering](Dysprosium/Core/ControlPlane/BrowserInjectedScripts+Cosmetics.swift) | Record mutations during scrolling. After a quiet period, resume the rule and candidate iterator across frames. Read styles before the corresponding batch of writes. A delayed click check no longer triggers a full cosmetic scan. |
| [Mutation batches](Dysprosium/Core/ControlPlane/BrowserInjectedScripts+DOMWork.swift) | Drop disconnected roots and nested duplicates. If a batch exceeds 512 pending entries, retain a document recovery pass instead of pinning an unbounded number of detached nodes. |
| Shadow DOM removal rules | Queue the component whose shadow tree changed. Previously, a mutation in one component caused selector queries in all tracked roots. |
| [Dark Reader integration](Dysprosium/Core/ControlPlane/DarkReaderEngine.swift) | Pause the app's gradient, logo and header refinement while scrolling. A newer configuration cancels outstanding refinement. The bundled Dark Reader engine retains its own observers. |
| [Native WebKit host](Dysprosium/Views/Browser/NativeWebKitHost.swift) | Keep viewport insets synchronized with the gesture. Coalesce pending address bar progress updates before publishing to SwiftUI. Mac Catalyst disables this collapsing bar. |
| [Mac titlebar](Dysprosium/Views/MacDesktopWorkspaceView.swift) | Resolve the active tab and profile once per layout. Create overflow tabs lazily, bring the active tab into view and cache the scroll container while it remains attached. |

The JavaScript scheduling budget is cooperative. Individual selector queries, layout calculations and writes can exceed it. The initial, finite scan uses timer continuations because WebKit can withhold animation frames until a view is attached. Subsequent mutation batches wait for visibility and a pause in scrolling. WebKit's native network rules, site-specific exclusions and privacy settings remain in force.

[ScrollingFeedTests](DysprosiumTests/ScrollingFeedTests.swift) runs an offline feed in a visible WKWebView. It adds 96 cards in batches, reuses an existing card and changes one of 12 shadow trees. It checks that sponsored content is hidden, 64 regular stories stay visible, and the relevant card selectors do not re-query the entire document or unrelated components. These assertions measure work and correctness. They do not measure touch-to-display latency or real-site frame rates.

A [paired WebKit run](https://github.com/benjipeng/dysprosium/actions/runs/52806540467) compared the same offline fixture on revisions `979b9b2` and `76abc8d`. The tracked document queries fell from nine to zero. The baseline queried at least one unrelated shadow tree and the candidate queried none. Both retained the same 64 stories. The headless runner used the same timer in place of animation frames on both revisions, so its elapsed times cannot establish scrolling smoothness.

## Tab dragging and link handling

[MacTabDrag](Dysprosium/Views/MacDesktopWorkspaceView.swift) measures translation from the original slot. The nearest eligible slot determines both the new order and the offset under the pointer. The first and last slots remain reachable when there are only two tabs. A fast drag can cross multiple slots in a single update. The browser store enforces profile, private-browsing and pin boundaries.

[WebKit navigation](Dysprosium/Core/ControlPlane/CleanroomWebKitSession.swift) opens a Command-click or middle-click on an HTTP(S) link in the background. Holding Shift selects the new tab. A context menu needs the target before navigation begins. The [isolated resolver](Dysprosium/Core/ControlPlane/BrowserInjectedScripts+LinkTargets.swift) follows the event path through open shadow trees, distinguishes separate elements pointing to the same URL and recognizes linked images, SVG links and image-map areas. WebKit's own link takes precedence. If WebKit requests a menu without a URL, the fallback accepts only a recent, unchanged target from a genuine press in the main frame. A script-only button may have no address until the site runs its click handler.

The [drag tests](DysprosiumTests/CustomSaveFolderAndTabsTests.swift) exercise the model at the widest and narrowest supported tab widths. [WebLinkInteractionTests](DysprosiumTests/WebLinkInteractionTests.swift) checks link recognition in WebKit, isolation from page scripts and background tab selection. Physical pointer delivery and the appearance of a system menu need separate UI checks.

## Files and display

[LibraryVaultView.openEntry](Dysprosium/Views/LibraryVaultView.swift) routes PDFs to the browser, playable media to AVKit and other files to Quick Look. [CleanroomWebKitSession](Dysprosium/Core/ControlPlane/CleanroomWebKitSession.swift) keeps existing referring pages available for Back while a local PDF opens without allocating a blank web view. Tab previews are generated on demand and reused for the same document, page and appearance.

[NativePDFHostController](Dysprosium/Views/Browser/NativePDFTabView.swift) restores the current page after laying out a changed spread. Check cover, middle and last pages across a real Duo fold transition. A user navigation or a new document supersedes a pending layout anchor.

## Remaining risks

**External files.** [CleanroomBrowserStore.openLocalPDFTab](Dysprosium/Core/ControlPlane/CleanroomBrowserStore.swift) calls `copyItem` on the main actor for external files outside the vault. A local APFS copy gives little information about iCloud or another provider. Any asynchronous handoff must retain security-scoped access until the read completes and clean up only the owned temporary copy. Also check reload of an external preview. `reloadCurrentContent()` passes the existing temporary path back to `openLocalPDF`, whose dismissal schedules removal of that path before parsing finishes.

**Video previews.** The file row and inspector both call `VideoThumbnailCache.loadOrGenerate`. The cache holds finished results by path. Two outstanding requests can decode the same file, and replacing a file at the same path can leave a stale result. Rapid selection changes also deserve attention because detached inspection tasks can finish after their view task is cancelled. Check the visible filename and metadata together.

## Webpages and tabs

**Restoration.** Follow `switchToTab` → `hydrateDeferredURLIfNeeded` → `resolveLazyInteractionStateIfNeeded` → [BrowserSQLiteStore.loadOpenTabInteractionState](Dysprosium/Core/ControlPlane/BrowserSQLiteStore.swift). The deferred closure is synchronous on the main actor. The database uses a lock, a prepared query and a BLOB copy. An ordinary live tab with no deferred state skips this query. A cross-profile switch can also synchronously load bookmarks, counts and uncached site rules in `applyActiveProfileMetadata`. Moving these reads requires rejecting stale results after navigation, history clearing or profile changes.

**Persistence.** In `persistOpenTabsSnapshot`, the store filters and maps tabs before it cancels the preceding write task and waits 120 ms. This path passes `captureLiveInteractionState: false`, so it does not serialize every live WebKit history on each switch. Coalescing the assembly would need to preserve profile isolation and the explicit flush on suspension.

**Cold navigation.** In `CleanroomWebKitSession.load`, the cold path awaits [fastRestoreCachedListsIfAvailable](Dysprosium/Core/ControlPlane/CleanroomContentBlocker.swift). Multiple callers can share that restore task. The continuation checks the view identity before calling `load` again but does not check the original navigation generation. Review two rapid URL submissions, Stop, and a switch to PDF while the restore is outstanding. Preserve the protection policy for every request.

**Rule installation.** The session checks a signature before reinstalling scripts. On a cache miss, `resolveCSSEntry`, `resolveProceduralEntry` and `resolveScriptletEntry` can synchronously build strings and hashes in the main-actor content blocker. A `nonisolated` builder still runs on its caller's thread when called synchronously. All three caches clear their contents at 128 entries. Compare cold and repeated visits with the same filtering and appearance settings before changing this policy.

## Remote verification coverage

The [workflow](.github/workflows/ci.yml) can run both XCTest suites and package both apps. Its [iOS test action](.github/actions/run-tests/action.yml) selects a single-display simulator and excludes Duo. The workflow has no base-versus-candidate timing comparison, and a successful package does not validate fold transitions. The runner label alone does not establish which physical machine runs a job.

For a future remote comparison, use the same runner class, SDK, configuration, posture and local fixtures on both revisions. Report first visible PDF content, web first contentful paint, tab reattachment and first animation callback separately. Distinguish a new web view, a reused view, a live tab and a restored tab. Record the request count, live web view count and main-thread stalls alongside the timing distribution. A real fold transition needs a Duo-capable runner. A simulator cannot establish physical-device or LiveContainer timing.
