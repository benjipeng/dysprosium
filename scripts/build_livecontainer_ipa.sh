#!/bin/zsh
set -euo pipefail

# Builds an unsigned Release IPA linked against the latest iOS 27.2+ SDK for
# direct import into LiveContainer (which handles guest ad-hoc signing / JIT).

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
source "$ROOT_DIR/scripts/local_build_dir.zsh"

# ~/.zshrc exports SDKROOT pointing to MacOSX.sdk, which breaks iOS builds.
unset SDKROOT

PROJECT="Dysprosium.xcodeproj"
SCHEME="Dysprosium"
BUILD_DIR="$ROOT_DIR/build"
DERIVED_DATA="${DERIVED_DATA_PATH:-$(dysprosium_local_build_dir DerivedData)}"

SDK=$(xcodebuild -showsdks | awk '/iphoneos/ {print $NF}' | sort -V | tail -n 1)
if [ -z "$SDK" ]; then
  echo "Error: No iphoneos SDK found." >&2
  exit 1
fi

echo "==> Building Dysprosium against SDK: $SDK (LiveContainer unsigned target)"
mkdir -p "$BUILD_DIR" "$DERIVED_DATA"
STAGE_DIR="$(mktemp -d "$BUILD_DIR/.dysprosium-ipa.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

ARCHIVE_ARGS=(
  archive
  -project "$PROJECT"
  -scheme "$SCHEME"
  -configuration Release
  -archivePath "$STAGE_DIR/Dysprosium.xcarchive"
  -derivedDataPath "$DERIVED_DATA"
  -destination "generic/platform=iOS"
  -sdk "$SDK"
  COMPILER_INDEX_STORE_ENABLE=NO
  CODE_SIGN_IDENTITY=""
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGNING_ALLOWED=NO
  AD_HOC_CODE_SIGNING_ALLOWED=NO
)

xcodebuild "${ARCHIVE_ARGS[@]}"

APP_PATH="$STAGE_DIR/Dysprosium.xcarchive/Products/Applications/Dysprosium.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Error: Missing Dysprosium.app at $APP_PATH" >&2
  exit 1
fi

echo "==> Verifying Mach-O LC_BUILD_VERSION SDK >= 27.2..."
VTOOL_OUT="$(vtool -show-build "$APP_PATH/Dysprosium")"
echo "$VTOOL_OUT" | grep -E "platform|sdk" || true
if ! echo "$VTOOL_OUT" | grep -q "platform IOS"; then
  echo "Error: Binary is not built for platform IOS." >&2
  exit 1
fi
BUILT_SDK="$(echo "$VTOOL_OUT" | awk '/^[[:space:]]*sdk / {print $2; exit}')"
if [ -z "$BUILT_SDK" ] || [ "$(printf '%s\n27.2\n' "$BUILT_SDK" | sort -V | head -n 1)" != "27.2" ]; then
  echo "Error: Binary SDK ($BUILT_SDK) is below required 27.2." >&2
  exit 1
fi
echo "OK: Verified platform=IOS and sdk=$BUILT_SDK"

echo "==> Verifying iOS UIDeviceFamily ([1, 2]) and absence of macOS sandbox entitlements..."
FAMILIES="$(/usr/libexec/PlistBuddy -c 'Print :UIDeviceFamily' "$APP_PATH/Info.plist" 2>/dev/null || true)"
if ! echo "$FAMILIES" | grep -qE '(^|[[:space:]])1($|[[:space:]])' || ! echo "$FAMILIES" | grep -qE '(^|[[:space:]])2($|[[:space:]])'; then
  echo "Error: Expected iOS UIDeviceFamily [1, 2], got: $FAMILIES" >&2
  exit 1
fi
if echo "$FAMILIES" | grep -qE '(^|[[:space:]])6($|[[:space:]])'; then
  echo "Error: iOS binary must not carry Mac idiom UIDeviceFamily 6: $FAMILIES" >&2
  exit 1
fi
if codesign -d --entitlements - --xml "$APP_PATH" 2>/dev/null | grep -q "com.apple.security.app-sandbox"; then
  echo "Error: iOS LiveContainer IPA must not embed macOS App Sandbox entitlements." >&2
  exit 1
fi
echo "OK: Verified iOS UIDeviceFamily=[1, 2] with zero macOS entitlements"

MARKETING_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Info.plist" 2>/dev/null || echo "0.1.0")
BUILD_NUM=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Info.plist" 2>/dev/null || echo "1")
VERSIONED_IPA="Dysprosium-v${MARKETING_VER}_b${BUILD_NUM}.ipa"

(
  cd "$STAGE_DIR"
  # zip follows the link and stores real files under Payload without a staging copy.
  mkdir Payload
  ln -s "$APP_PATH" Payload/Dysprosium.app
  ZIPOPT= zip -qr "$VERSIONED_IPA" Payload
  # macOS cp falls back to a regular copy when cloning is unavailable.
  cp -c "$VERSIONED_IPA" Dysprosium-LiveContainer.ipa
)

# Publish only completed products. Keep unrelated files and older versions intact.
rm -rf "$BUILD_DIR/Dysprosium.xcarchive"
mv "$STAGE_DIR/Dysprosium.xcarchive" "$STAGE_DIR/$VERSIONED_IPA" "$STAGE_DIR/Dysprosium-LiveContainer.ipa" "$BUILD_DIR/"

echo "==> Created LiveContainer IPA: $BUILD_DIR/$VERSIONED_IPA (alias: Dysprosium-LiveContainer.ipa)"
