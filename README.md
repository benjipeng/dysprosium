<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="DesignAssets/AppIconFinal/AppIcon-Dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="DesignAssets/AppIconFinal/AppIcon-Light.svg">
    <img src="DesignAssets/AppIconFinal/AppIcon-Dark.svg" width="112" height="112" alt="Dysprosium App Icon">
  </picture>
</p>

<h1 align="center">Dysprosium (Dy)</h1>

<p align="center">
  <strong>A cleanroom WebKit browser, multi-profile workspace, live Media Radar, native PDF reader, and parallel range downloader engineered for iPhone Duo, iPadOS, and macOS Catalyst with Liquid Glass.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-34C759.svg" alt="MIT License"></a>
  <a href="https://github.com/benjipeng/dysprosium/actions/workflows/ci.yml"><img src="https://github.com/benjipeng/dysprosium/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/benjipeng/dysprosium/releases/latest"><img src="https://img.shields.io/github/v/release/benjipeng/dysprosium?color=0A84FF" alt="Latest Release"></a>
  <img src="https://img.shields.io/badge/Platform-iOS%20%7C%20iPadOS%20%7C%20macOS%2027.2-0A84FF.svg" alt="iOS iPadOS macOS 27.2 SDK">
  <img src="https://img.shields.io/badge/Swift-6.0-F05138.svg" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/Runtime-LiveContainer%20%2B%20Catalyst-5E5CE6.svg" alt="LiveContainer and Mac Catalyst">
</p>

<p align="center">
  <a href="#highlights">Highlights</a> ·
  <a href="#multi-platform-shells--liquid-glass">Platforms</a> ·
  <a href="#installation">Installation</a> ·
  <a href="#building-from-source">Building</a> ·
  <a href="#architecture--roadmap">Architecture</a> ·
  <a href="#acknowledgments">Acknowledgments</a>
</p>

---

## Highlights

- **Cleanroom WebKit Browser & Decoupled Appearance**
  Multi-tab browsing backed by SQLite FTS5 history and bookmarks, native `WKContentRuleList` ad and tracker blocking (chunked v10 compiler with ABP/uBO filter subscriptions and scriptlets), a 0-frame Fingerprint Shield, full English and Simplified Chinese (`zh-Hans`) localization, an independent **App Appearance** switch (`System` / `Light` / `Dark`), and decoupled **Web Dark Mode** (`Auto` / `On` / `Off`) with Dark Reader CSSOM/HSL presets (`OLED #000000`, Obsidian, Graphite, Warm Paper).
- **Multi-Profile Browsing**
  Up to 6 persistent, isolated profiles alongside orthogonal ephemeral Private Browsing. Each profile owns a dedicated `WKWebsiteDataStore`, tabs, SQLite history and bookmarks, site rules, search engine, User-Agent preset, Lanthanide accent palette, and cryptographic fingerprint seed.
- **Native Desktop & Tablet Shells**
  One shared core powers three tailored shells: native iOS 27.2 vertical-bar and bottom-tab adaptation on iPhone and iPhone Duo, a bottom floating Liquid Glass three-pill dock on iPadOS, and a sandboxed **Optimize for Mac** (`UIDeviceFamily = [6]`) Mac Catalyst desktop app with a native titlebar tab strip, Finder integration, and full hardware-keyboard shortcuts (`⌘1..9`, `⌘T`, `⌘W`, `⇧⌘T`, `⌥⌘L`, `⌘,`, `⌘+Click`, and middle-click).
- **Live Media Radar & Parallel Transfer Engine**
  Domain-agnostic playback and MIME stream sniffer with `SystemProxyBridge` parity, RFC 6265 cookie scoping, and cross-origin redirect credential stripping. Downloads run across multi-lane HTTP `Range` workers (`fcntl(F_PREALLOCATE)` + `pwrite`), native HLS (`.m3u8` / AES-128 / fMP4 / MPEG-TS) remuxing, and in-app Quick Look / `AVPlayerViewController` preview.
- **Native In-Tab `PDFKit` Reader**
  Renders PDFs directly inside browser tabs without forcing a download, complete with iPhone Duo Two-Up Book Spread across the center crease, single-pass hue-preserving Dark and Paper modes, outline and page navigation, search, encrypted PDF unlock, and one-tap Save Original.
- **Multi-Instance Shared Save Folder**
  Pick any user-visible folder in iOS Files or macOS Finder via Security-Scoped Folder Bookmarks (per-host LiveContainer bookmark isolation, `NSFileCoordinator` atomic commits, and one-shot migration) so multiple LiveContainer hosts share one Downloads directory, while Mac defaults cleanly to `~/Downloads/Dysprosium`.

---

## Multi-Platform Shells & Liquid Glass

Compiled natively against the **iOS / macOS 27.2 SDK**, Dysprosium adapts its navigation chrome, hardware vertical bar, and reading canvas across every target form factor:

| Target & Posture | Canvas (`pt`) | Layout & Chrome Behavior |
| --- | --- | --- |
| **iPhone Duo · Outer Portrait** | `466 × 678` | Controls relocate to the `84 pt` hardware rail while the floating omnibox hovers over a full-bleed `WKWebView`. |
| **iPhone Duo · Inner Portrait** | `669 × 951` | Persistent `36 pt` Liquid Glass omnibox shares the `82 pt` top band cleanly beside the corner status cluster. |
| **iPhone Duo · Inner Landscape** | `951 × 669` | Full-bleed widescreen viewport with `84 pt` hardware rail integration and scroll-linked top-pill collapse. |
| **iPhone Duo · Book Pose** | `40 pt` `.division` | Hinge-aware Two-Up `PDFKit` Book Spread and crease-safe layout geometry via `ReservedRegion`. |
| **iPadOS (All Sizes)** | Full screen & Split View | Floating `44 pt` bottom Liquid Glass three-pill dock (`Browser · Downloads · Engine`) keeps the top edge clear for the omnibox and auto-hides on scroll. |
| **macOS Catalyst (Apple Silicon)** | Resizable native window | Titlebar-hosted horizontal tab strip (`NSToolbar` + `NSUIViewToolbarItem`), single-row desktop toolbar, App Sandbox, Finder reveal, and centered bottom Liquid Glass dock. |

Scroll-linked chrome uplifts fixed site navigation bars flush to `0 pt`, auto-hides the corner status cluster on scroll down, and coordinates directly with `TabView.tabBarMinimizeBehavior(.onScrollDown)` on iPhone and the auto-hiding floating dock on iPadOS.

---

## Installation

Official reproducible `arm64` builds are produced on GitHub Actions (`xcode-27`, SDK `27.2`) and published to [Releases](https://github.com/benjipeng/dysprosium/releases).

### iPhone & iPad (LiveContainer)

1. Download `Dysprosium-v*_b*.ipa` from [Releases](https://github.com/benjipeng/dysprosium/releases/latest).
2. Open **[LiveContainer](https://github.com/LiveContainer/LiveContainer)**, tap **+**, and import the `.ipa` (LiveContainer handles `MH_EXECUTE` → `MH_DYLIB` patching and ad-hoc signing automatically).
3. Launch **Dysprosium** from LiveContainer.

### macOS (Apple Silicon, macOS 26.0+)

1. Download and unzip `Dysprosium-v*_b*-macOS-arm64.zip` from [Releases](https://github.com/benjipeng/dysprosium/releases/latest), then move `Dysprosium.app` into `/Applications`.
2. Because open-source GitHub Release builds are ad-hoc signed without Apple notarization, clear the download quarantine attribute once before first launch:

```bash
xattr -cr /Applications/Dysprosium.app
```

> [!TIP]
> **Multi-Instance Save Folder:** Open **Downloads › Choose Save Folder…** or **Engine & Host › Storage & Sandbox › Save Location** to pick a shared folder in Files or Finder (for example, `On My iPhone › Downloads`). When launching from a second LiveContainer host (`LiveContainer2`), tap **Grant Access…** once to authorize that same folder.

---

## Building from Source

### Requirements

- macOS with **Xcode 27.2** (iOS `27.2` and macOS `27.2` SDKs)
- Swift `6.0`

### Local builds and caches

Both release scripts run without an iOS Simulator. Keep DerivedData between runs so Xcode can reuse SDK modules and unchanged build products. On a fresh checkout the scripts store generated apps under `Build.noindex/` to keep them out of Spotlight. Relative links preserve the familiar `DerivedData`, `DerivedData-MacCatalyst` and `build-maccatalyst` paths. Existing directories are reused in place. Set `DERIVED_DATA_PATH` to use a different cache.

The command-line builds and CI tests disable the compiler index store. Xcode retains its normal indexing settings for editing. An iOS archive can still recompile the app even when SDK modules are cached.

### Build Unsigned LiveContainer Release IPA

```bash
./scripts/build_livecontainer_ipa.sh
```

The script clears `SDKROOT`, archives `Release` for `generic/platform=iOS`, verifies `vtool -show-build` reports `platform IOS` and `sdk >= 27.2`, confirms `UIDeviceFamily = [1, 2]` with zero macOS entitlements, and writes the following files.

- `build/Dysprosium-v<marketing>_b<build>.ipa`
- `build/Dysprosium-LiveContainer.ipa`

The IPA contains the archived app under `Payload/`. On APFS, the unversioned file starts as a copy-on-write clone of the versioned IPA. Both are independent files. Rebuilding replaces the archive and the current version while preserving older versioned packages and unrelated files.

### Build Sandboxed macOS Catalyst App

```bash
./scripts/build_macos_catalyst.sh
```

The script exports `build-maccatalyst/Dysprosium.app` after checking the Catalyst platform, SDK, Mac device family, code signature, and sandbox entitlements. Use `--output-dir <directory>` for a custom export. Only `--install` replaces `/Applications/Dysprosium.app` and closes the installed copy.

### Run Test Suites (iOS Simulator & Mac Catalyst)

Use the device ID of an available iOS 27.2 simulator for `SIM_UDID`. In the local iOS workspace, `../tools/slim_simulators.py --resolve duo` returns the dual-display simulator ID. Elsewhere use `xcrun simctl list devices available`. Catalyst tests run on the Mac.

```bash
unset SDKROOT
xcodebuild test \
  -project Dysprosium.xcodeproj \
  -scheme Dysprosium \
  -destination "platform=iOS Simulator,id=${SIM_UDID:?Set SIM_UDID to an available simulator ID}" \
  -derivedDataPath Build.noindex/DerivedData \
  COMPILER_INDEX_STORE_ENABLE=NO

xcodebuild test \
  -project Dysprosium.xcodeproj \
  -scheme Dysprosium \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath Build.noindex/DerivedData-MacCatalyst \
  COMPILER_INDEX_STORE_ENABLE=NO \
  CODE_SIGN_IDENTITY="-"
```

Keep one foreground test session per simulator. For parallel runs, assign each session its own simulator and result bundle. Build once with `build-for-testing` and use the same compatible `.xctestrun` with `test-without-building` on each destination. Concurrent compilations need separate DerivedData paths. Use an isolated test bundle identifier if the installed app or its state must remain available during testing.

> [!NOTE]
> **Optional External Frameworks:** Run `./scripts/bootstrap_frameworks.sh` to fetch QuickJS-NG and view drop-in instructions for optional `XCFramework` add-ons (`Python.xcframework`, `SwiftFFmpeg-iOS`, `SwiftCurlCffi-iOS`). Dysprosium compiles and runs its native Swift Range, HLS, and MP4 remux engines out of the box without them.

---

## Architecture & Roadmap

The iOS, iPadOS and Mac Catalyst builds share the same resolution, transport and remuxing code.

| Plane | Role |
| --- | --- |
| **Control Plane** | Fast-path probe, optional embedded `yt-dlp` / QuickJS-NG resolution, and immutable transfer plan emission. |
| **Data Plane** | Swift structured concurrency across multi-lane `pwrite` HTTP `Range` and AES-128 HLS transfers with SQLite WAL journaling. |
| **Post-Processing Plane** | Serialized `FFmpegMuxActor` for lossless `-c copy` audio/video remuxing. |

- Full runtime contracts, LiveContainer sandbox invariants, and SQLite WAL `0xdead10cc` suspension hardening live in [`ARCHITECTURE.md`](ARCHITECTURE.md).
- **Planned:** Native non-DRM MPEG-DASH (`.mpd`) manifest parser and paired video/audio fMP4 downloader (currently detected and labeled `DASH · Unsupported` in Media Radar).

---

## License

Dysprosium is released under the [MIT License](LICENSE). See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for bundled third-party components and licenses.

---

## Acknowledgments

⚫⚪🟡 Thanks to the vibrant community at **[Linux.do](https://linux.do)** for the inspiration, technical exchange, and open spirit that helped shape Dysprosium.

Dysprosium also stands on the shoulders of the [LiveContainer](https://github.com/LiveContainer/LiveContainer) project and the open-source maintainers credited in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
