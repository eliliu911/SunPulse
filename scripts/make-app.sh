#!/bin/zsh
# Builds SunPulseApp in release and wraps it into build/SunPulse.app (ad-hoc signed).
#
#   scripts/make-app.sh                              build only
#   scripts/make-app.sh --install                    also install to /Applications (or ~/Applications)
#   scripts/make-app.sh --install --reset-launchpad  also rebuild the Launchpad database
#                                                    (rearranges your Launchpad layout; off by default)
#   scripts/make-app.sh --dev                        optimized "SunPulse Dev.app" in build/dev with
#                                                    bundle id app.sunpulse.dev and its own instance
#                                                    lock, for measurements next to the user's app
#                                                    (never installed)
set -euo pipefail
cd "$(dirname "$0")/.."

INSTALL=0; RESET_LAUNCHPAD=0; DEV=0
for a in "$@"; do
    case "$a" in
        --install) INSTALL=1 ;;
        --dev) DEV=1 ;;
        --reset-launchpad) RESET_LAUNCHPAD=1 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

VERSION="$(tr -d ' \n' < VERSION)"
BUILD="$(date +%Y%m%d%H%M)"

# Every release build that can ship carries a new version with a changelog entry
# (scripts/bump-version.sh patch|minor). Dev builds are exempt.
if (( ! DEV )); then
    LAST_TAG="$(git tag --list 'v*' --sort=-v:refname 2>/dev/null | head -1)"
    if [[ -n "$LAST_TAG" && "${LAST_TAG#v}" == "$VERSION" ]]; then
        echo "VERSION $VERSION is already released ($LAST_TAG): run scripts/bump-version.sh patch|minor" >&2; exit 1
    fi
    if ! grep -q "^## \[$VERSION\] - [0-9]\{4\}-[0-9][0-9]-[0-9][0-9]" CHANGELOG.md; then
        echo "CHANGELOG.md has no dated entry for $VERSION (## [$VERSION] - YYYY-MM-DD)" >&2; exit 1
    fi
    if awk -v v="$VERSION" '$0 ~ "^## \\[" v "\\]" {f=1; next} /^## \[/ {f=0} f && /^- *$/ {bad=1} END {exit !bad}' CHANGELOG.md; then
        echo "CHANGELOG.md entry for $VERSION still has empty bullets" >&2; exit 1
    fi
fi
scripts/gen-version.sh
[[ -f Resources/AppIcon/AppIcon.icns ]] || scripts/make-icon.sh

if (( DEV && INSTALL )); then echo "--dev builds are never installed" >&2; exit 2; fi
if (( DEV )); then
    BUILD_ARGS=(-c release --scratch-path .build/dev -Xswiftc -DSUNPULSE_DEV)
    BUNDLE_ID=app.sunpulse.dev; NAME="SunPulse Dev"; APP="build/dev/SunPulse Dev.app"
else
    BUILD_ARGS=(-c release)
    BUNDLE_ID=app.sunpulse; NAME=SunPulse; APP="build/SunPulse.app"
fi
swift build "${BUILD_ARGS[@]}" --product SunPulseApp
(( DEV )) || swift build "${BUILD_ARGS[@]}" --product sunpulsed
BIN="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SunPulseApp" "$APP/Contents/MacOS/SunPulse"
cp Resources/AppIcon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# What's new (Settings › About, update note).
cp CHANGELOG.md "$APP/Contents/Resources/CHANGELOG.md"
# SwiftPM resource bundles (String Catalogs) are looked up in Contents/Resources.
for b in "$BIN"/SunPulse_*.bundle; do cp -R "$b" "$APP/Contents/Resources/"; done
# Top-level lproj folders let macOS list the app's languages (per-app language in System Settings).
for l in zh-Hans en; do mkdir -p "$APP/Contents/Resources/$l.lproj"; done
# sunpulsed runs from the app as the LaunchAgent app.sunpulse.sunpulsed (release app only; a dev
# build must never register the user's agent).
if (( ! DEV )); then
    mkdir -p "$APP/Contents/Helpers" "$APP/Contents/Library/LaunchAgents"
    cp "$BIN/sunpulsed" "$APP/Contents/Helpers/sunpulsed"
    # In-app update (Settings › About / update banner) runs this with /bin/sh after the app quits.
    # It lives in Resources: anything in Helpers must be signed code, Resources is sealed data.
    install -m 0755 scripts/update.sh "$APP/Contents/Resources/update.sh"
    cat > "$APP/Contents/Library/LaunchAgents/app.sunpulse.sunpulsed.plist" <<AGENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>app.sunpulse.sunpulsed</string>
    <key>BundleProgram</key><string>Contents/Helpers/sunpulsed</string>
    <key>ProgramArguments</key><array><string>sunpulsed</string><string>--launchd</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>ThrottleInterval</key><integer>10</integer>
    <key>LimitLoadToSessionType</key><string>Aqua</string>
    <key>ProcessType</key><string>Standard</string>
    <key>AssociatedBundleIdentifiers</key><array><string>app.sunpulse</string></array>
</dict>
</plist>
AGENT
fi
# Localized Info.plist strings (location permission prompt).
printf '"NSLocationUsageDescription" = "仅在你点击「使用当前位置」时读取一次位置，用来计算日出日落，只保存在本机。";\n' \
    > "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
printf '"NSLocationUsageDescription" = "Your location is read once, only when you click Use Current Location, to compute sunrise and sunset. It stays on this Mac.";\n' \
    > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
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
    <key>NSLocationUsageDescription</key><string>仅在你点击「使用当前位置」时读取一次位置，用来计算日出日落，只保存在本机。</string>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

[[ -f "$APP/Contents/Helpers/sunpulsed" ]] && codesign --force --sign - --identifier app.sunpulse.sunpulsed "$APP/Contents/Helpers/sunpulsed" >/dev/null
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP ($VERSION, build $BUILD)"

if (( INSTALL )); then
    DEST_DIR=/Applications
    [[ -w "$DEST_DIR" ]] || DEST_DIR="$HOME/Applications"
    mkdir -p "$DEST_DIR"
    DEST="$DEST_DIR/SunPulse.app"
    WAS_RUNNING=0
    pgrep -f "$DEST/Contents/MacOS/SunPulse" >/dev/null && WAS_RUNNING=1
    osascript -e 'quit app id "app.sunpulse"' >/dev/null 2>&1 || true
    rm -rf "$DEST"
    ditto "$APP" "$DEST"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
    mdimport "$DEST" 2>/dev/null || true
    echo "Installed $DEST"
    # Reopen it if it was running, so installing never leaves the user without their app.
    if (( WAS_RUNNING )); then sleep 1; open "$DEST"; echo "Reopened $DEST"; fi
    if (( RESET_LAUNCHPAD )); then
        defaults write com.apple.dock ResetLaunchPad -bool true && killall Dock
        echo "Launchpad database reset"
    fi
fi
