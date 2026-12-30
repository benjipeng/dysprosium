#!/bin/zsh
set -euo pipefail

# Builds and verifies the sandboxed Optimize-for-Mac (UIDeviceFamily = 6) Release
# Mac Catalyst bundle, optionally installing it to /Applications/Dysprosium.app
# while unregistering build products from LaunchServices.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
source "$ROOT_DIR/scripts/local_build_dir.zsh"

# ~/.zshrc exports SDKROOT pointing to MacOSX.sdk, which breaks Xcode destination resolution.
unset SDKROOT

INSTALL_APP=0
SIGN_IDENTITY=""
OUTPUT_DIR=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --install)
      INSTALL_APP=1
      shift
      ;;
    --sign-identity)
      SIGN_IDENTITY="${2:?Missing value for --sign-identity}"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="${2:?Missing value for --output-dir}"
      shift 2
      ;;
    *)
      echo "Usage: $0 [--install] [--sign-identity <IDENTITY>] [--output-dir <PATH>]" >&2
      exit 2
      ;;
  esac
done

if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="${MAC_SIGN_IDENTITY:--}"
fi

LSREG="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
DERIVED_DATA="${DERIVED_DATA_PATH:-$(dysprosium_local_build_dir DerivedData-MacCatalyst)}"
mkdir -p "$DERIVED_DATA"
DERIVED_DATA="${DERIVED_DATA:A}"
BUILT_APP="$DERIVED_DATA/Build/Products/Release-maccatalyst/Dysprosium.app"
STAGE_DIR=""

cleanup() {
  local product
  for product in "$BUILT_APP" "$DERIVED_DATA/Build/Products/Debug-maccatalyst/Dysprosium.app"; do
    if [[ -d "$product" ]]; then
      "$LSREG" -u "$product" 2>/dev/null || true
    fi
  done
  if [ -n "$STAGE_DIR" ]; then
    rm -rf "$STAGE_DIR"
  fi
}
trap cleanup EXIT

echo "==> Building Dysprosium Mac Catalyst Release (sign identity: '$SIGN_IDENTITY')"
xcodebuild \
  -project Dysprosium.xcodeproj \
  -scheme Dysprosium \
  -configuration Release \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath "$DERIVED_DATA" \
  COMPILER_INDEX_STORE_ENABLE=NO \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
  build

if [ ! -d "$BUILT_APP" ]; then
  echo "Error: Missing built Mac Catalyst app at $BUILT_APP" >&2
  exit 1
fi

echo "==> Verifying Mach-O platform=MACCATALYST & sdk >= 27.2..."
VTOOL_OUT="$(vtool -show-build "$BUILT_APP/Contents/MacOS/Dysprosium")"
echo "$VTOOL_OUT" | grep -E "platform|sdk" || true
if ! echo "$VTOOL_OUT" | grep -q "platform MACCATALYST"; then
  echo "Error: Binary is not built for platform MACCATALYST." >&2
  exit 1
fi
BUILT_SDK="$(echo "$VTOOL_OUT" | awk '/^[[:space:]]*sdk / {print $2; exit}')"
if [ -z "$BUILT_SDK" ] || [ "$(printf '%s\n27.2\n' "$BUILT_SDK" | sort -V | head -n 1)" != "27.2" ]; then
  echo "Error: Binary SDK ($BUILT_SDK) is below required 27.2." >&2
  exit 1
fi

echo "==> Verifying Optimize for Mac (UIDeviceFamily = [6]) & App Sandbox entitlements..."
FAMILIES="$(/usr/libexec/PlistBuddy -c 'Print :UIDeviceFamily' "$BUILT_APP/Contents/Info.plist" 2>/dev/null || true)"
if ! echo "$FAMILIES" | grep -qE '(^|[[:space:]])6($|[[:space:]])'; then
  echo "Error: Expected UIDeviceFamily to contain 6 (Optimize for Mac), got: $FAMILIES" >&2
  exit 1
fi

codesign --verify --deep --strict "$BUILT_APP"
ENTS="$(codesign -d --entitlements - --xml "$BUILT_APP" 2>/dev/null || true)"
for required_ent in \
  "com.apple.security.app-sandbox" \
  "com.apple.security.network.client" \
  "com.apple.security.files.downloads.read-write" \
  "com.apple.security.files.user-selected.read-write" \
  "com.apple.security.files.bookmarks.app-scope"
do
  if ! echo "$ENTS" | grep -q "$required_ent"; then
    echo "Error: Missing required App Sandbox entitlement: $required_ent" >&2
    exit 1
  fi
done
echo "OK: Verified MACCATALYST sdk=$BUILT_SDK, UIDeviceFamily=[6], and App Sandbox entitlements."

if [ "$INSTALL_APP" -eq 1 ]; then
  echo "==> Installing to /Applications/Dysprosium.app..."
  # A Simulator or XCTest host can have the same process name as the installed app.
  if pkill -f '^/Applications/Dysprosium\.app/Contents/MacOS/Dysprosium( |$)' 2>/dev/null; then
    sleep 0.5
  fi
  rm -rf /Applications/Dysprosium.app
  ditto --clone "$BUILT_APP" /Applications/Dysprosium.app
  codesign --verify --deep --strict /Applications/Dysprosium.app
  "$LSREG" -f /Applications/Dysprosium.app
  echo "OK: Installed /Applications/Dysprosium.app"
else
  OUTPUT_DIR="${OUTPUT_DIR:-$(dysprosium_local_build_dir build-maccatalyst)}"
  mkdir -p "$OUTPUT_DIR"
  OUTPUT_DIR="${OUTPUT_DIR:A}"
  if [[ "$OUTPUT_DIR" -ef /Applications ]]; then
    echo "Use --install to replace /Applications/Dysprosium.app." >&2
    exit 2
  fi
  # Stage a fresh bundle so removed resources cannot survive a previous export.
  if [[ ! "$BUILT_APP" -ef "$OUTPUT_DIR/Dysprosium.app" ]]; then
    STAGE_DIR="$(mktemp -d "$OUTPUT_DIR/.dysprosium-export.XXXXXX")"
    ditto --clone "$BUILT_APP" "$STAGE_DIR/Dysprosium.app"
    rm -rf "$OUTPUT_DIR/Dysprosium.app"
    mv "$STAGE_DIR/Dysprosium.app" "$OUTPUT_DIR/Dysprosium.app"
  fi
  "$LSREG" -u "$OUTPUT_DIR/Dysprosium.app" 2>/dev/null || true
  echo "OK: Exported verified Mac Catalyst bundle to $OUTPUT_DIR/Dysprosium.app"
fi
