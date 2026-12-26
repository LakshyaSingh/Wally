#!/bin/zsh
# Builds Wally, ad-hoc signs it and installs it into /Applications.
#   ./build.sh           build for this Mac and install (replaces /Applications/Wally.app)
#   ./build.sh --dmg     build for Apple silicon and Intel, and make build/Wally-<version>.dmg and
#                        build/appcast.xml; installs nothing
#
# To release: raise VERSION and BUILD, rewrite RELEASE_NOTES.md, run ./build.sh --dmg, then upload BOTH files
# to a GitHub release tagged v<version>. Without appcast.xml in the latest release, nobody can update.
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.3"
BUILD=8   # Sparkle compares this number, so it must go up with every release
FEED="https://github.com/LakshyaSingh/Wally/releases/latest/download/appcast.xml"
# Public half of the key that signs updates. The private half is only in the login keychain ("wally").
UPDATE_KEY="YsaZCLW9CKBBQ5LtfNMQ6DyQwZ2/x/ETDgshGClzXKc="
SPARKLE=".build/artifacts/sparkle/Sparkle"
DMG=0
ARCHS=()
if [[ "${1:-}" == "--dmg" ]]; then
    DMG=1
    ARCHS=(--arch arm64 --arch x86_64)
fi

swift build -c release $ARCHS
BIN="$(swift build -c release $ARCHS --show-bin-path)/Wally"

APP="build/Wally.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -u "$PWD/$APP" 2>/dev/null || true
"$LSREGISTER" -u "$PWD/$APP/Contents/Library/LoginItems/WallyHelper.app" 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Wally"
# Drop the debug records: they hold the full path of every source file, including the home folder's name.
strip -S "$APP/Contents/MacOS/Wally"
if LC_ALL=C grep -aqF "$HOME" "$APP/Contents/MacOS/Wally"; then
    echo "error: the app still contains paths from $HOME"; exit 1
fi
cp "$SPARKLE/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"

# Sparkle does the updates. Its XPC services are only for sandboxed apps, and headers are for building.
mkdir -p "$APP/Contents/Frameworks"
FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$SPARKLE/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$FRAMEWORK"
rm -rf "$FRAMEWORK"/{XPCServices,Headers,PrivateHeaders,Modules} "$FRAMEWORK"/Versions/B/{XPCServices,Headers,PrivateHeaders,Modules}
[[ -f Resources/AppIcon.icns ]] || swift scripts/make_icon.swift
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Layered icon (light, dark, clear, tinted) for macOS 26+. Needs Xcode's actool; without it, the
# plain AppIcon.icns above is used everywhere.
#
# Always pass actool the full path. It hands work to a background process shared by every build on the
# Mac, and a relative path can resolve inside another project that is building at the same moment, which
# once gave Wally another app's icon. The layer check below makes sure that can't go unnoticed.
if xcrun --find actool >/dev/null 2>&1; then
    ICON_SRC="$PWD/Resources/AppIcon.icon"
    ICON_OK=0
    for _ in 1 2 3; do
        ICON_TMP="$(mktemp -d)"
        xcrun actool "$ICON_SRC" --compile "$ICON_TMP" --app-icon AppIcon \
            --output-partial-info-plist "$ICON_TMP/icon.plist" --platform macosx --target-device mac \
            --minimum-deployment-target 14.0 --errors --warnings >"$ICON_TMP/log" 2>&1 || true
        [[ -f "$ICON_TMP/Assets.car" ]] || continue
        xcrun assetutil --info "$ICON_TMP/Assets.car" >"$ICON_TMP/info" 2>/dev/null || continue
        ICON_OK=1
        for LAYER in "$ICON_SRC"/Assets/*.svg; do
            grep -q "/$(basename "$LAYER" .svg)\"" "$ICON_TMP/info" || ICON_OK=0
        done
        [[ $ICON_OK = 1 ]] && break
    done
    if [[ $ICON_OK = 1 ]]; then
        cp "$ICON_TMP/Assets.car" "$APP/Contents/Resources/Assets.car"
    else
        echo "warning: layered icon failed to compile correctly, using AppIcon.icns only"; cat "$ICON_TMP/log"
    fi
fi

# Background helper: the same binary run with --agent, inside its own bundle with its own identifier.
# (If it shared Wally.app's identity, macOS would treat the helper as "Wally is already open" and never
# launch the real app.)
HELPER="$APP/Contents/Library/LoginItems/WallyHelper.app"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
cp "$APP/Contents/MacOS/Wally" "$HELPER/Contents/MacOS/Wally"
# Where each copy finds Sparkle.framework (the helper never uses it, but it's the same binary).
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Wally" 2>/dev/null
install_name_tool -add_rpath "@executable_path/../../../../../Frameworks" "$HELPER/Contents/MacOS/Wally" 2>/dev/null
# Same icon as Wally, for the "background item added" notification and System Settings.
cp "$APP/Contents/Resources/AppIcon.icns" "$HELPER/Contents/Resources/"
[[ -f "$APP/Contents/Resources/Assets.car" ]] && cp "$APP/Contents/Resources/Assets.car" "$HELPER/Contents/Resources/"
cat > "$HELPER/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Wally Helper</string>
    <key>CFBundleIdentifier</key><string>local.wally.helper</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundleExecutable</key><string>Wally</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>7</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST


# Inert copy of the old SMAppService agent plist, kept only so Wally can unregister the old
# background item on existing installs. Nothing registers it any more.
mkdir -p "$APP/Contents/Library/LaunchAgents"
cat > "$APP/Contents/Library/LaunchAgents/local.wally.agent.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>local.wally.agent</string>
    <key>BundleProgram</key><string>Contents/MacOS/Wally</string>
    <key>ProgramArguments</key><array><string>Contents/MacOS/Wally</string><string>--agent</string></array>
</dict>
</plist>
PLIST

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Wally</string>
    <key>CFBundleDisplayName</key><string>Wally</string>
    <key>CFBundleIdentifier</key><string>local.wally.app</string>
    <key>CFBundleExecutable</key><string>Wally</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>6</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>SUFeedURL</key><string></string>
    <key>SUPublicEDKey</key><string></string>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUAllowsAutomaticUpdates</key><false/>
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>SURequireSignedFeed</key><true/>
    <key>SUAllowsPackageUpdates</key><false/>
</dict>
</plist>
PLIST

for INFO in "$APP/Contents/Info.plist" "$HELPER/Contents/Info.plist"; do
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$INFO"
done
/usr/libexec/PlistBuddy -c "Set :SUFeedURL $FEED" -c "Set :SUPublicEDKey $UPDATE_KEY" "$APP/Contents/Info.plist"
# From the inside out: each signature covers the ones before it.
for ITEM in "$FRAMEWORK/Versions/B/Autoupdate" "$FRAMEWORK/Versions/B/Updater.app" "$FRAMEWORK" "$HELPER" "$APP"; do
    codesign --force --sign - "$ITEM"
done
codesign --verify --deep --strict "$APP"
echo "Built $PWD/$APP"

if [[ $DMG = 1 ]]; then
    STAGE="$(mktemp -d)"
    ditto "$APP" "$STAGE/Wally.app"
    ln -s /Applications "$STAGE/Applications"
    # The installer window: a background (scripts/make_dmg_background.swift) and Finder's saved layout.
    # The layout only applies to a volume named exactly "Wally", so keep the version out of the name.
    mkdir "$STAGE/.background"
    cp Resources/dmg/background.tiff "$STAGE/.background/"
    cp Resources/dmg/DS_Store "$STAGE/.DS_Store"
    OUT="build/Wally-$VERSION.dmg"
    rm -f "$OUT"
    hdiutil create -volname "Wally" -srcfolder "$STAGE" -format UDZO -fs HFS+ -quiet "$OUT"
    rm -rf "$STAGE" "$APP"   # leave no second copy of Wally for Launch Services to find
    echo "Made $PWD/$OUT"
    scripts/make_appcast.sh "$OUT" "$VERSION" "$BUILD" build/appcast.xml
    exit 0
fi

# Install into /Applications so Wally shows up in the Apps view, Launchpad and Spotlight.
# Only one copy is kept: two apps with the same identity confuse Launch Services and the helper.
INSTALL="/Applications/Wally.app"
WAS_RUNNING=0
if pgrep -f "Wally.app/Contents/MacOS/Wally$" >/dev/null; then
    WAS_RUNNING=1
    osascript -e 'tell application id "local.wally.app" to quit' 2>/dev/null || true
    sleep 1
fi
rm -rf "$INSTALL"
ditto "$APP" "$INSTALL"
rm -rf "$APP"
"$LSREGISTER" -f "$INSTALL" 2>/dev/null || true
echo "Installed $INSTALL"

# Point the background helper at the installed copy and restart it on the new binary.
PLIST="$HOME/Library/LaunchAgents/local.wally.helper.plist"
if [ -f "$PLIST" ]; then
    /usr/libexec/PlistBuddy -c "Set :ProgramArguments:0 $INSTALL/Contents/Library/LoginItems/WallyHelper.app/Contents/MacOS/Wally" "$PLIST"
    launchctl bootout "gui/$(id -u)/local.wally.helper" 2>/dev/null || true
    # bootout returns before the old helper is fully gone, and bootstrap fails until it is, so retry.
    STARTED=0
    for _ in {1..20}; do
        if launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null; then STARTED=1; break; fi
        sleep 0.5
    done
    [ "$STARTED" = 1 ] || echo "warning: the background helper did not start; open Wally to start it"
fi

[ "$WAS_RUNNING" = 1 ] && open "$INSTALL"
true
