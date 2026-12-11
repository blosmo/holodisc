#!/usr/bin/env bash
# Build, bundle, ad-hoc sign and optionally install / verify HoloDisc.app.
#   ./script/build_and_run.sh [--build-only|--install|--verify] [--debug]
set -euo pipefail

MODE="run"
CONFIG="release"
for arg in "$@"; do
  case "$arg" in
    --build-only|--install|--verify) MODE="${arg#--}" ;;
    --debug) CONFIG="debug" ;;
    --release) CONFIG="release" ;;
    *) echo "Usage: $0 [--build-only|--install|--verify] [--debug|--release]" >&2; exit 2 ;;
  esac
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/HoloDisc.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/HoloDisc"
BUNDLE_ID="org.holodisc.studio"
WORK_DIR="$(mktemp -d /tmp/holodisc-mac-build.XXXXXX)"
cleanup() { rm -rf "$WORK_DIR"; }
trap cleanup EXIT

quit_running() {
  if pgrep -x HoloDisc >/dev/null 2>&1; then
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do pgrep -x HoloDisc >/dev/null 2>&1 || break; sleep 0.25; done
    pkill -x HoloDisc >/dev/null 2>&1 || true
  fi
}

echo "▸ swift build -c $CONFIG"
swift build --package-path "$ROOT_DIR" -c "$CONFIG" --product HoloDiscMac
swift build --package-path "$ROOT_DIR" -c "$CONFIG" --product HoloDiscLiveActivity
swift build --package-path "$ROOT_DIR" -c "$CONFIG" --product holodisc-mcp
BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c "$CONFIG" --show-bin-path)"

quit_running
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/PlugIns"
cp "$BIN_DIR/HoloDiscMac" "$APP_BINARY"
chmod +x "$APP_BINARY"
MCP_BINARY="$APP_BUNDLE/Contents/MacOS/holodisc-mcp"
cp "$BIN_DIR/holodisc-mcp" "$MCP_BINARY"
chmod +x "$MCP_BINARY"

# Embed native macOS WidgetKit Live Activity extension (.appex)
EXT_BUNDLE="$APP_BUNDLE/Contents/PlugIns/HoloDiscLiveActivity.appex"
EXT_BINARY="$EXT_BUNDLE/Contents/MacOS/HoloDiscLiveActivity"
mkdir -p "$EXT_BUNDLE/Contents/MacOS" "$EXT_BUNDLE/Contents/Resources"
cp "$BIN_DIR/HoloDiscLiveActivity" "$EXT_BINARY"
chmod +x "$EXT_BINARY"

HOLODISC_VERSION="${HOLODISC_VERSION:-2.1.0}"
HAS_MONOREPO_FEEDBACK="0"
if [ -f "$ROOT_DIR/../../../packages/feedback-swift/Package.swift" ]; then
  HAS_MONOREPO_FEEDBACK="1"
fi

/usr/bin/python3 - "$EXT_BUNDLE/Contents/Info.plist" "$BUNDLE_ID.LiveActivity" "$HOLODISC_VERSION" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({
        "CFBundleExecutable": "HoloDiscLiveActivity",
        "CFBundleIdentifier": sys.argv[2],
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "HoloDiscLiveActivity",
        "CFBundleDisplayName": "HoloDisc Burn Activity",
        "CFBundlePackageType": "XPC!",
        "CFBundleShortVersionString": sys.argv[3],
        "CFBundleSupportedPlatforms": ["MacOSX"],
        "CFBundleVersion": "2",
        "LSMinimumSystemVersion": "14.0",
        "NSExtension": {
            "NSExtensionPointIdentifier": "com.apple.widgetkit-extension",
        },
    }, f)
PY

cat > "$WORK_DIR/live-activity.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key>
  <true/>
</dict>
</plist>
PLIST

echo "▸ icon (Icon Composer actool → Assets.car + HoloDisc.icns)"
APP_ICONS_SRC="$ROOT_DIR/Sources/HoloDiscMac/Resources/AppIcons"
ICON_COMPOSER_SRC="$ROOT_DIR/Design/AppIcons/04-Cute-Cat-Scan-BDR.icon"
if [ -d "$APP_ICONS_SRC" ]; then
  mkdir -p "$APP_BUNDLE/Contents/Resources/AppIcons"
  cp "$APP_ICONS_SRC"/*.png "$APP_BUNDLE/Contents/Resources/AppIcons/"
fi
if [ -d "$ICON_COMPOSER_SRC" ] && command -v actool >/dev/null 2>&1; then
  cp -R "$ICON_COMPOSER_SRC" "$WORK_DIR/HoloDisc.icon"
  actool "$WORK_DIR/HoloDisc.icon" \
    --compile "$APP_BUNDLE/Contents/Resources" \
    --output-format human-readable-text \
    --output-partial-info-plist "$WORK_DIR/icon-partial.plist" \
    --app-icon HoloDisc \
    --include-all-app-icons \
    --enable-on-demand-resources NO \
    --development-region en \
    --target-device mac \
    --minimum-deployment-target 14.0 \
    --platform macosx >/dev/null
else
  DEFAULT_ICON_PNG="$APP_ICONS_SRC/cat-scan.png"
  if [ -f "$DEFAULT_ICON_PNG" ]; then
    cp "$DEFAULT_ICON_PNG" "$WORK_DIR/icon_1024.png"
  else
    swift "$ROOT_DIR/script/make_icon.swift" "$WORK_DIR/icon_1024.png"
  fi
  ICONSET="$WORK_DIR/HoloDisc.iconset"
  mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z "$s" "$s" "$WORK_DIR/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$WORK_DIR/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/HoloDisc.icns"
fi

/usr/bin/python3 - "$APP_BUNDLE/Contents/Info.plist" "$BUNDLE_ID" "$HOLODISC_VERSION" "$HAS_MONOREPO_FEEDBACK" <<'PY'
import plistlib, sys
def doc(name, exts, role="Viewer"):
    return {"CFBundleTypeName": name, "CFBundleTypeExtensions": exts, "CFBundleTypeRole": role,
            "LSHandlerRank": "Alternate"}
info = {
    "CFBundleExecutable": "HoloDisc",
    "CFBundleIdentifier": sys.argv[2],
    "CFBundleName": "HoloDisc",
    "CFBundleDisplayName": "HoloDisc",
    "CFBundleIconFile": "HoloDisc",
    "CFBundleIconName": "HoloDisc",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": sys.argv[3],
    "CFBundleVersion": "2",
    "LSMinimumSystemVersion": "14.0",
    "LSApplicationCategoryType": "public.app-category.graphics-design",
    "NSPrincipalClass": "NSApplication",
    "NSHighResolutionCapable": True,
    "NSSupportsAutomaticGraphicsSwitching": True,
    "NSSupportsLiveActivities": True,
    "NSSupportsLiveActivitiesFrequentUpdates": True,
    "CFBundleDocumentTypes": [
        # HoloDisc owns its project packages; models and artwork are only imported.
        {"CFBundleTypeName": "HoloDisc Project", "CFBundleTypeRole": "Editor", "LSHandlerRank": "Owner",
         "LSTypeIsPackage": True, "CFBundleTypeExtensions": ["holodisc"],
         "LSItemContentTypes": ["org.holodisc.project"]},
        doc("3D Model", ["usdz", "usd", "usda", "usdc", "obj", "stl", "ply", "splat", "dae", "abc"]),
        doc("Artwork", ["png", "jpg", "jpeg", "heic", "tiff", "webp", "pdf", "svg"]),
    ],
    "UTExportedTypeDeclarations": [
        {"UTTypeIdentifier": "org.holodisc.project", "UTTypeDescription": "HoloDisc Project",
         "UTTypeConformsTo": ["com.apple.package", "public.composite-content"],
         "UTTypeTagSpecification": {"public.filename-extension": ["holodisc"]}},
    ],
}
if sys.argv[4] == "1":
    info["NSMicrophoneUsageDescription"] = (
        "HoloDisc uses the microphone only when you record an optional voice memo in Send Feedback."
    )
with open(sys.argv[1], "wb") as f:
    plistlib.dump(info, f)
PY

# Host app stays unsandboxed (IOKit SCSITask authoring access needs an unsandboxed process);
# the embedded WidgetKit Live Activity extension signs with App Sandbox enabled.
# Prefer a real Apple signing identity (Developer ID → Apple Development) when available so
# macOS 27.3 ActivityKit Live Activities and UserNotifications get a real Team ID; fall back
# cleanly to ad-hoc signing for open-source contributors without an Apple certificate.
SIGN_ID="${HOLODISC_SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/{print $2; exit}' || true)"
fi
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/{print $2; exit}' || true)"
fi
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="-"
fi

if [ "$SIGN_ID" = "-" ]; then
  echo "▸ codesign (ad-hoc)"
  codesign --force --sign - "$MCP_BINARY"
  codesign --force --sign - --entitlements "$WORK_DIR/live-activity.entitlements" "$EXT_BUNDLE"
  codesign --force --sign - "$APP_BUNDLE"
else
  SIGN_FLAGS=(--force --sign "$SIGN_ID")
  APP_EXTRA_FLAGS=()
  if [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
    SIGN_FLAGS+=(--options runtime --timestamp)
    if [ "$HAS_MONOREPO_FEEDBACK" = "1" ] && [ -f "$ROOT_DIR/script/HoloDisc.entitlements" ]; then
      APP_EXTRA_FLAGS+=(--entitlements "$ROOT_DIR/script/HoloDisc.entitlements")
    fi
  fi
  echo "▸ codesign ($SIGN_ID)"
  codesign "${SIGN_FLAGS[@]}" "$MCP_BINARY"
  codesign "${SIGN_FLAGS[@]}" --entitlements "$WORK_DIR/live-activity.entitlements" "$EXT_BUNDLE"
  codesign "${SIGN_FLAGS[@]}" "${APP_EXTRA_FLAGS[@]}" "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"
echo "✓ $APP_BUNDLE"

case "$MODE" in
  build-only) ;;
  install)
    quit_running
    rm -rf /Applications/HoloDisc.app
    cp -R "$APP_BUNDLE" /Applications/HoloDisc.app
    echo "✓ installed /Applications/HoloDisc.app"
    ;;
  verify)
    PLIST="$APP_BUNDLE/Contents/Info.plist"
    UTI="$(/usr/bin/plutil -extract UTExportedTypeDeclarations.0.UTTypeIdentifier raw "$PLIST")"
    DOC_EXT="$(/usr/bin/plutil -extract CFBundleDocumentTypes.0.CFBundleTypeExtensions.0 raw "$PLIST")"
    DOC_UTI="$(/usr/bin/plutil -extract CFBundleDocumentTypes.0.LSItemContentTypes.0 raw "$PLIST")"
    if [ "$UTI" != "org.holodisc.project" ] || [ "$DOC_EXT" != "holodisc" ] || [ "$DOC_UTI" != "$UTI" ]; then
      echo "✗ Info.plist does not declare the .holodisc project document type" >&2; exit 1
    fi
    echo "✓ .holodisc project document type ($UTI)"
    quit_running
    # A throw-away data folder: verifying a build must never open, autosave
    # into or archive the user's real projects.
    /usr/bin/open -n --env "HOLODISC_SUPPORT_DIR=$WORK_DIR/support" "$APP_BUNDLE"
    PID=""
    for _ in $(seq 1 40); do PID="$(pgrep -x HoloDisc | head -1 || true)"; [ -n "$PID" ] && break; sleep 0.25; done
    [ -n "$PID" ] || { echo "✗ HoloDisc did not start" >&2; exit 1; }
    cat > "$WORK_DIR/windows.swift" <<'SWIFT'
import CoreGraphics
import Foundation
let pid = Int32(CommandLine.arguments[1])!
for _ in 0..<40 {
    let list = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
    let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    if let w = mine.first, let b = w[kCGWindowBounds as String] as? [String: Any],
       let width = b["Width"] as? Double, width > 400 {
        print("window \(Int(width))x\(Int(b["Height"] as? Double ?? 0))")
        exit(0)
    }
    Thread.sleep(forTimeInterval: 0.25)
}
print("no window"); exit(1)
SWIFT
    WINDOW="$(swift "$WORK_DIR/windows.swift" "$PID")" || { echo "✗ no HoloDisc window" >&2; quit_running; exit 1; }
    echo "✓ HoloDisc running (pid $PID, $WINDOW)"
    sleep 1
    kill -0 "$PID" 2>/dev/null || { echo "✗ HoloDisc exited early" >&2; exit 1; }
    quit_running
    if pgrep -x HoloDisc >/dev/null 2>&1; then echo "✗ HoloDisc still running" >&2; exit 1; fi
    echo "✓ HoloDisc quit cleanly"
    ;;
  run)
    /usr/bin/open -n "$APP_BUNDLE"
    ;;
esac
