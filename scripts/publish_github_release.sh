#!/usr/bin/env bash
set -euo pipefail

# Formats structured release notes and idempotently publishes or updates a
# GitHub Release containing the unsigned LiveContainer IPA, optional macOS
# Catalyst archive, and SHA-256 digests.
# Pass --dry-run to print the rendered Markdown notes without calling `gh`.

DRY_RUN=false
if [ "${1:-}" = "--dry-run" ]; then
  DRY_RUN=true
fi

: "${RELEASE_TAG:?Missing RELEASE_TAG}"
: "${VERSION:?Missing VERSION}"
: "${BUILD_NUM:?Missing BUILD_NUM}"
: "${IPA_PATH:?Missing IPA_PATH}"
: "${SHA_PATH:?Missing SHA_PATH}"
: "${IPA_NAME:?Missing IPA_NAME}"
: "${IPA_SHA256:?Missing IPA_SHA256}"
: "${IPA_SIZE:?Missing IPA_SIZE}"
: "${SDK_VERSION:?Missing SDK_VERSION}"
: "${XCODE_VERSION:?Missing XCODE_VERSION}"
: "${XCODE_BUILD:?Missing XCODE_BUILD}"
: "${SOURCE_SHA:?Missing SOURCE_SHA}"
: "${RUN_URL:?Missing RUN_URL}"
: "${RUN_NUMBER:?Missing RUN_NUMBER}"

MAC_ZIP_PATH="${MAC_ZIP_PATH:-}"
MAC_SHA_PATH="${MAC_SHA_PATH:-}"
MAC_ZIP_NAME="${MAC_ZIP_NAME:-}"
MAC_ZIP_SHA256="${MAC_ZIP_SHA256:-}"
MAC_ZIP_SIZE="${MAC_ZIP_SIZE:-}"
MAC_SDK_VERSION="${MAC_SDK_VERSION:-$SDK_VERSION}"

EXTRA_NOTES="${EXTRA_NOTES:-}"
PRERELEASE="${PRERELEASE:-false}"
ALLOW_OVERWRITE="${ALLOW_OVERWRITE:-false}"

HAS_MAC_BUNDLE=false
if [ -n "$MAC_ZIP_PATH" ] && [ -n "$MAC_SHA_PATH" ] && [ -n "$MAC_ZIP_NAME" ] && [ -n "$MAC_ZIP_SHA256" ]; then
  HAS_MAC_BUNDLE=true
fi

notes_file="$(mktemp "${TMPDIR:-/tmp}/dysprosium-release-notes.XXXXXX.md")"
trap 'rm -f "$notes_file"' EXIT

{
  if [ -n "$EXTRA_NOTES" ]; then
    printf '%s\n\n' "$EXTRA_NOTES"
  fi
  if [ "$HAS_MAC_BUNDLE" = true ]; then
    cat <<EOF
## Dysprosium v${VERSION} (build ${BUILD_NUM})

Reproducible \`arm64\` builds produced on GitHub Actions (\`xcode-27\`) against **iOS / macOS ${SDK_VERSION} SDK**:
- **iOS & iPadOS**: Unsigned LiveContainer IPA (\`UIDeviceFamily = [1, 2]\`) for [LiveContainer](https://github.com/LiveContainer/LiveContainer).
- **macOS (Apple Silicon)**: Sandboxed Mac Catalyst app (\`Optimize for Mac\`, \`UIDeviceFamily = [6]\`, ad-hoc signed).

### Artifacts

| Platform | Artifact | Size | SDK | SHA-256 |
| --- | --- | --- | --- | --- |
| **iOS / iPadOS** | \`${IPA_NAME}\` | ${IPA_SIZE} | \`iphoneos${SDK_VERSION}\` | \`${IPA_SHA256}\` |
| **macOS (Catalyst)** | \`${MAC_ZIP_NAME}\` | ${MAC_ZIP_SIZE} | \`macosx${MAC_SDK_VERSION}\` | \`${MAC_ZIP_SHA256}\` |

| Build Metadata | Value |
| --- | --- |
| **Toolchain** | Xcode \`${XCODE_VERSION}\` (\`${XCODE_BUILD}\`) |
| **Source Commit** | \`${SOURCE_SHA:0:7}\` |
| **Build Run** | [#${RUN_NUMBER}](${RUN_URL}) |

### Installation

**iPhone & iPad (LiveContainer)**
1. Download \`${IPA_NAME}\` below.
2. Open **LiveContainer**, tap **+**, and import the \`.ipa\`.

**macOS (Apple Silicon, macOS 26.0+)**
1. Download and unzip \`${MAC_ZIP_NAME}\`, then move \`Dysprosium.app\` into \`/Applications\`.
2. Because open-source GitHub Release builds are ad-hoc signed without Apple notarization, clear the download quarantine attribute once before first launch:
   \`\`\`bash
   xattr -cr /Applications/Dysprosium.app
   \`\`\`
EOF
  else
    cat <<EOF
## Dysprosium v${VERSION} (build ${BUILD_NUM})

Unsigned \`arm64\` Release IPA built reproducibly on GitHub Actions (\`xcode-27\`) against **iOS ${SDK_VERSION} SDK** for [LiveContainer](https://github.com/LiveContainer/LiveContainer).

| Field | Value |
| --- | --- |
| **Artifact** | \`${IPA_NAME}\` (${IPA_SIZE}) |
| **SHA-256** | \`${IPA_SHA256}\` |
| **iOS SDK** | \`iphoneos${SDK_VERSION}\` (\`arm64\`) |
| **Toolchain** | Xcode \`${XCODE_VERSION}\` (\`${XCODE_BUILD}\`) |
| **Source Commit** | \`${SOURCE_SHA:0:7}\` |
| **Build Run** | [#${RUN_NUMBER}](${RUN_URL}) |

### Installation
1. Download \`${IPA_NAME}\` below.
2. Open **LiveContainer**, tap **+**, and import the \`.ipa\`.
EOF
  fi
} > "$notes_file"

if [ "$DRY_RUN" = true ]; then
  cat "$notes_file"
  exit 0
fi

upload_files=("$IPA_PATH" "$SHA_PATH")
if [ "$HAS_MAC_BUNDLE" = true ]; then
  upload_files+=("$MAC_ZIP_PATH" "$MAC_SHA_PATH")
fi

if gh release view "$RELEASE_TAG" >/dev/null 2>&1; then
  if [ "$ALLOW_OVERWRITE" != "true" ]; then
    echo "Error: GitHub Release '${RELEASE_TAG}' already exists and ALLOW_OVERWRITE is not enabled." >&2
    exit 1
  fi
  gh release edit "$RELEASE_TAG" \
    --title "Dysprosium v${VERSION} (build ${BUILD_NUM})" \
    --notes-file "$notes_file"
  gh release upload "$RELEASE_TAG" "${upload_files[@]}" --clobber
else
  extra_flags=()
  if [ "$PRERELEASE" = "true" ]; then
    extra_flags+=(--prerelease)
  fi
  gh release create "$RELEASE_TAG" \
    "${upload_files[@]}" \
    --target "$SOURCE_SHA" \
    --title "Dysprosium v${VERSION} (build ${BUILD_NUM})" \
    --notes-file "$notes_file" \
    --generate-notes \
    ${extra_flags[@]+"${extra_flags[@]}"}
fi

echo "Published GitHub Release: ${RELEASE_TAG}"
