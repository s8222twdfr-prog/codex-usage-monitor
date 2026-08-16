#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
APP_DIR="$PROJECT_DIR/dist/Codex 用量监控.app"
STAGING_DIR="$(mktemp -d /private/tmp/codex-monitor-package.XXXXXX)"
STAGED_APP="$STAGING_DIR/Codex 用量监控.app"
CONTENTS_DIR="$STAGED_APP/Contents"
trap 'rm -rf "$STAGING_DIR"' EXIT

cd "$PROJECT_DIR"
export SWIFTPM_MODULECACHE_OVERRIDE="$PROJECT_DIR/.build/module-cache"
export CLANG_MODULE_CACHE_PATH="$PROJECT_DIR/.build/clang-cache"
swift build -c release --disable-sandbox
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"
cp "$PROJECT_DIR/.build/release/CodexMonitor" "$CONTENTS_DIR/MacOS/CodexMonitor"
cp "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$PROJECT_DIR/Resources/AppIcon.icns" "$CONTENTS_DIR/Resources/AppIcon.icns"
xattr -cr "$STAGED_APP"
codesign --force --deep --sign - "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

# Sign in /private/tmp because iCloud Drive may add FinderInfo metadata to Desktop bundles.
rm -rf "$APP_DIR"
ditto "$STAGED_APP" "$APP_DIR"
xattr -cr "$APP_DIR"
# File Provider may immediately reattach FinderInfo at the Desktop destination;
# the staged bundle above has already passed strict verification.
codesign --verify --deep "$APP_DIR"

echo "$APP_DIR"
