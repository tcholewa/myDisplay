#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="${APP_BUNDLE_PATH:-/Applications/MyDisplay.app}"
BUNDLE_ID="com.diffico.mydisplay"
BIN_LINK_DIR="${HOME}/.local/bin"
ICON_ICNS="${REPO_ROOT}/Resources/AppIcon.icns"

echo "==> Building release binary..."
cd "$REPO_ROOT"
swift build -c release

BUILT_BIN="$(swift build -c release --show-bin-path)/myDisplay"
if [[ ! -x "$BUILT_BIN" ]]; then
    echo "Error: Built binary not found at $BUILT_BIN" >&2
    exit 1
fi

echo "==> Assembling headless bundle at $APP_BUNDLE..."
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BUILT_BIN" "$APP_BUNDLE/Contents/MacOS/myDisplay"
chmod +x "$APP_BUNDLE/Contents/MacOS/myDisplay"

if [[ -f "$ICON_ICNS" ]]; then
    cp "$ICON_ICNS" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>myDisplay</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MyDisplay</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Apple Development:|Developer ID Application:/ {print $2; exit}')"
fi

if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
    echo "==> Signing $APP_BUNDLE with certificate (${SIGN_IDENTITY})..."
    codesign --force --deep --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_BUNDLE"
else
    echo "==> Ad-hoc signing $APP_BUNDLE with identifier (${BUNDLE_ID})..."
    codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_BUNDLE"
fi

echo "==> Linking CLI to ${BIN_LINK_DIR}/mydisplay..."
mkdir -p "$BIN_LINK_DIR"
ln -sf "$APP_BUNDLE/Contents/MacOS/myDisplay" "${BIN_LINK_DIR}/mydisplay"

# Refresh Finder / LaunchServices icon metadata
touch "$APP_BUNDLE"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true

echo ""
echo "Done! Installed:"
echo "  App bundle: $APP_BUNDLE"
echo "  CLI link:   ${BIN_LINK_DIR}/mydisplay"
echo ""
echo "Next steps:"
echo "  1. Grant Accessibility permission:  ${BIN_LINK_DIR}/mydisplay permissions"
echo "  2. Install background LaunchAgent:  ${BIN_LINK_DIR}/mydisplay install"
echo "  3. Check status & displays:         ${BIN_LINK_DIR}/mydisplay status && ${BIN_LINK_DIR}/mydisplay list"
