#!/bin/zsh
# Builds SunPulseApp in release and wraps it into build/SunPulse.app (ad-hoc signed).
#
#   scripts/make-app.sh                              build only
#   scripts/make-app.sh --install                    also install to /Applications (or ~/Applications)
#   scripts/make-app.sh --install --reset-launchpad  also rebuild the Launchpad database
#                                                    (rearranges your Launchpad layout; off by default)
set -euo pipefail
cd "$(dirname "$0")/.."

INSTALL=0; RESET_LAUNCHPAD=0
for a in "$@"; do
    case "$a" in
        --install) INSTALL=1 ;;
        --reset-launchpad) RESET_LAUNCHPAD=1 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

VERSION="$(tr -d ' \n' < VERSION)"
BUILD="$(date +%Y%m%d%H%M)"
scripts/gen-version.sh
[[ -f Resources/AppIcon/AppIcon.icns ]] || scripts/make-icon.sh

swift build -c release --product SunPulseApp
BIN="$(swift build -c release --show-bin-path)"
APP="build/SunPulse.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SunPulseApp" "$APP/Contents/MacOS/SunPulse"
cp Resources/AppIcon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# SwiftPM resource bundles (String Catalogs) are looked up in Contents/Resources.
for b in "$BIN"/SunPulse_*.bundle; do cp -R "$b" "$APP/Contents/Resources/"; done
# Top-level lproj folders let macOS list the app's languages (per-app language in System Settings).
for l in zh-Hans en; do mkdir -p "$APP/Contents/Resources/$l.lproj"; done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>app.sunpulse</string>
    <key>CFBundleName</key><string>SunPulse</string>
    <key>CFBundleDisplayName</key><string>SunPulse</string>
    <key>CFBundleExecutable</key><string>SunPulse</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
    <key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><false/>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>LSMultipleInstancesProhibited</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 eliliu911 · MIT License</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null
echo "Built $APP ($VERSION, build $BUILD)"

if (( INSTALL )); then
    DEST_DIR=/Applications
    [[ -w "$DEST_DIR" ]] || DEST_DIR="$HOME/Applications"
    mkdir -p "$DEST_DIR"
    DEST="$DEST_DIR/SunPulse.app"
    osascript -e 'quit app id "app.sunpulse"' >/dev/null 2>&1 || true
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
    mdimport "$DEST" 2>/dev/null || true
    echo "Installed $DEST"
    if (( RESET_LAUNCHPAD )); then
        defaults write com.apple.dock ResetLaunchPad -bool true && killall Dock
        echo "Launchpad database reset"
    fi
fi
