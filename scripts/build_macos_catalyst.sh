#!/bin/zsh
set -euo pipefail

# Builds and verifies the sandboxed Optimize-for-Mac (UIDeviceFamily = 6) Release
# Mac Catalyst bundle, optionally installing it to /Applications/Dysprosium.app
# while cleaning up temporary DerivedData & LaunchServices registrations.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# ~/.zshrc exports SDKROOT pointing to MacOSX.sdk, which breaks Xcode destination resolution.
unset SDKROOT

INSTALL_APP=0
SIGN_IDENTITY=""
OUTPUT_DIR="$ROOT_DIR/build-maccatalyst"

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
TEMP_DERIVED_DATA="${DERIVED_DATA_PATH:-$(mktemp -d "${TMPDIR:-/tmp}/dysprosium-maccatalyst-dd.XXXXXX")}"
OWNED_TEMP_DD=0
if [ -z "${DERIVED_DATA_PATH:-}" ]; then
  OWNED_TEMP_DD=1
fi
mkdir -p "$TEMP_DERIVED_DATA"
touch "$TEMP_DERIVED_DATA/.metadata_never_index"

cleanup() {
  "$LSREG" -u "$TEMP_DERIVED_DATA/Build/Products/Release-maccatalyst/Dysprosium.app" 2>/dev/null || true
  "$LSREG" -u "$TEMP_DERIVED_DATA/Build/Products/Debug-maccatalyst/Dysprosium.app" 2>/dev/null || true
  if [ "$OWNED_TEMP_DD" -eq 1 ]; then
    rm -rf "$TEMP_DERIVED_DATA"
  fi
}
trap cleanup EXIT

echo "==> Building Dysprosium Mac Catalyst Release (sign identity: '$SIGN_IDENTITY')"
xcodebuild \
  -project Dysprosium.xcodeproj \
  -scheme Dysprosium \
  -configuration Release \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath "$TEMP_DERIVED_DATA" \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
  build

BUILT_APP="$TEMP_DERIVED_DATA/Build/Products/Release-maccatalyst/Dysprosium.app"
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
  pkill -x Dysprosium 2>/dev/null || true
  sleep 0.5
  rm -rf /Applications/Dysprosium.app
  ditto "$BUILT_APP" /Applications/Dysprosium.app
  codesign --verify --deep --strict /Applications/Dysprosium.app
  "$LSREG" -f /Applications/Dysprosium.app
  echo "OK: Installed /Applications/Dysprosium.app"
else
  rm -rf "$OUTPUT_DIR"
  mkdir -p "$OUTPUT_DIR"
  touch "$OUTPUT_DIR/.metadata_never_index"
  ditto "$BUILT_APP" "$OUTPUT_DIR/Dysprosium.app"
  "$LSREG" -u "$OUTPUT_DIR/Dysprosium.app" 2>/dev/null || true
  echo "OK: Exported verified Mac Catalyst bundle to $OUTPUT_DIR/Dysprosium.app"
fi
