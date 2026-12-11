#!/usr/bin/env bash
# End-to-end verification for HoloDisc (macOS):
#   1. Open-source hygiene & community health check (zero private secret managers,
#      Keychain ACL APIs, personal bundle IDs/paths, or leaked API key prefixes)
#   2. Full Swift unit + E2E test suite (`swift test`)
#   3. Release `.app` bundle, Icon Composer Assets.car + v1.0.0 + UTI + codesign check,
#      and isolated live GUI E2E flow (`HOLODISC_E2E_FLOW=1`).
#
# Pass `--live-agents` to also execute live AI Designer Assistant (with Vision) and
# live Multi-Agent Review Council turns against connected local subscriptions.
set -euo pipefail

LIVE_AGENTS=0
for arg in "$@"; do
  case "$arg" in
    --live-agents) LIVE_AGENTS=1 ;;
    *) echo "Usage: $0 [--live-agents]" >&2; exit 2 ;;
  esac
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/dist/HoloDisc.app"
WORK_DIR="$(mktemp -d /tmp/holodisc-e2e.XXXXXX)"
cleanup() { rm -rf "$WORK_DIR"; }
trap cleanup EXIT

echo "▸ [1/4] Open-source hygiene & community health check"
REQUIRED_DOCS=(
  LICENSE
  README.md
  SECURITY.md
  CONTRIBUTING.md
  CODE_OF_CONDUCT.md
  ARCHITECTURE.md
  THIRD_PARTY_NOTICES.md
  CHANGELOG.md
)
for doc in "${REQUIRED_DOCS[@]}"; do
  if [ ! -f "$ROOT_DIR/$doc" ]; then
    echo "✗ Missing required open-source document: $doc" >&2
    exit 1
  fi
done

FORBIDDEN_REGEX='1Password|op://Agents|agent-secrets|SecItemCopyMatching|SecItemAdd|SecItemUpdate|com\.cosmo\.holodisc|Hyperspace|Frisson|gemini-2\.5-flash|/Users/[A-Za-z0-9._-]+/|sk-proj-|sk-ant-|AIzaSy|ghp_|msy_'
if grep -rnE "$FORBIDDEN_REGEX" \
  "$ROOT_DIR/Sources" \
  "$ROOT_DIR/script/build_and_run.sh" \
  "$ROOT_DIR/script/release.sh" \
  "$ROOT_DIR/README.md" \
  "$ROOT_DIR/SECURITY.md" \
  "$ROOT_DIR/CONTRIBUTING.md" \
  "$ROOT_DIR/ARCHITECTURE.md"; then
  echo "✗ Found private, deprecated, or secret-like reference in public sources/docs" >&2
  exit 1
fi
echo "✓ Open-source docs, sources, and release scripts clean"

echo "▸ [2/4] Swift unit + E2E tests"
swift test --package-path "$ROOT_DIR"

echo "▸ [3/4] Release app bundle, Icon Composer Assets.car & GUI launch verification"
"$ROOT_DIR/script/build_and_run.sh" --verify --release
if [ ! -f "$APP_BUNDLE/Contents/Resources/Assets.car" ]; then
  echo "✗ Missing compiled Icon Composer Assets.car in $APP_BUNDLE" >&2
  exit 1
fi
echo "✓ Icon Composer Assets.car verified"

echo "▸ [4/4] Live GUI E2E flow (layers, modals, Metal laser burn queue, Designer + Review wiring)"
REPORT_JSON="$WORK_DIR/e2e-report.json"
HOLODISC_SUPPORT_DIR="$WORK_DIR/support" \
HOLODISC_E2E_FLOW=1 \
HOLODISC_E2E_LIVE_AGENTS="$LIVE_AGENTS" \
HOLODISC_E2E_REPORT="$REPORT_JSON" \
  "$APP_BUNDLE/Contents/MacOS/HoloDisc"

if [ ! -f "$REPORT_JSON" ]; then
  echo "✗ E2E harness did not produce report JSON" >&2
  exit 1
fi

echo "✓ All HoloDisc E2E checks passed"
