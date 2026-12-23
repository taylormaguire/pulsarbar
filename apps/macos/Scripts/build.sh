#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mode="${1:---local}"
case "$mode" in
    --local) ;;
    --distribution)
        [[ "${PULSARBAR_MAC_SIGN_IDENTITY:-}" == "Developer ID Application: "* && -n "${PULSARBAR_MAC_NOTARY_PROFILE:-}" ]] || {
            print -u2 "Set PULSARBAR_MAC_SIGN_IDENTITY to a Developer ID Application identity and PULSARBAR_MAC_NOTARY_PROFILE to a notarytool Keychain profile."
            exit 2
        }
        ;;
    *) print -u2 "Usage: ./Scripts/build.sh [--local|--distribution]"; exit 2 ;;
esac

./Scripts/swiftpm.sh build -c release
OUT="${PULSARBAR_MAC_OUTPUT:-$PWD/../../dist}"
DISTS="${PULSARBAR_DISTS_DIR:-$PWD/../../dists}"
mkdir -p "$OUT" "$DISTS"
stage="$(mktemp -d "$OUT/.pulsarbar.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
APP="$stage/image/PULSARBAR.app"
WIDGET_APPEX="$APP/Contents/PlugIns/PULSARBARWidget.appex"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WIDGET_APPEX/Contents/MacOS" "$WIDGET_APPEX/Contents/Resources"
cp -R .build/release/AIBar_AIBar.bundle "$APP/Contents/Resources/"
cp .build/release/AIBar "$APP/Contents/MacOS/AIBar"
cp .build/release/PulsarWidget "$WIDGET_APPEX/Contents/MacOS/PULSARBARWidget"
cp Sources/AIBar/Resources/Pulsar.icns "$APP/Contents/Resources/Pulsar.icns"
cp Sources/AIBar/Resources/Pulsar.icns "$WIDGET_APPEX/Contents/Resources/Pulsar.icns"
cat > "$WIDGET_APPEX/Contents/Info.plist" <<'WPLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleDisplayName</key><string>PULSARBAR</string>
<key>CFBundleExecutable</key><string>PULSARBARWidget</string>
<key>CFBundleIconFile</key><string>Pulsar</string>
<key>CFBundleIdentifier</key><string>com.taylor.aibar.widget</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>PULSARBARWidget</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleShortVersionString</key><string>0.6.2</string>
<key>CFBundleVersion</key><string>8</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSExtension</key><dict>
<key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
</dict>
</dict></plist>
WPLIST
cat > "$stage/widget.entitlements" <<'WENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
</dict></plist>
WENT
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.taylor.aibar</string>
<key>CFBundleName</key><string>PULSARBAR</string>
<key>CFBundleDisplayName</key><string>PULSARBAR</string>
<key>CFBundleExecutable</key><string>AIBar</string>
<key>CFBundleIconFile</key><string>Pulsar</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.6.2</string>
<key>CFBundleVersion</key><string>8</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleURLName</key><string>com.taylor.aibar.url</string>
<key>CFBundleURLSchemes</key><array><string>pulsarbar</string></array>
</dict></array>
</dict></plist>
PLIST
if [[ -n "${PULSARBAR_GITHUB_OWNER:-}" && "${PULSARBAR_GITHUB_OWNER}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]]; then
    /usr/libexec/PlistBuddy -c "Add :PulsarBarGitHubOwner string ${PULSARBAR_GITHUB_OWNER}" "$APP/Contents/Info.plist"
fi
if [[ "$mode" == --local ]]; then
    version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
    arch="$(lipo -archs "$APP/Contents/MacOS/AIBar")"
    [[ "$arch" == arm64 || "$arch" == x86_64 ]] || { print -u2 "Unexpected Mac architecture: $arch"; exit 1; }
    dmg_name="PULSARBAR-$version-macos-$arch.dmg"
    codesign --force --options runtime --entitlements "$stage/widget.entitlements" --sign - "$WIDGET_APPEX"
    codesign --force --options runtime --sign - "$APP"
    codesign --verify --deep --strict "$APP"
    ln -s /Applications "$stage/image/Applications"
    hdiutil create -volname PULSARBAR -srcfolder "$stage/image" -format UDZO "$stage/$dmg_name" >/dev/null
    mv -f "$stage/$dmg_name" "$DISTS/$dmg_name"
    # Keep stale files from previous builds out of the new signature.
    if [[ -e "$OUT/PULSARBAR.app" || -L "$OUT/PULSARBAR.app" ]]; then
        mv "$OUT/PULSARBAR.app" "$stage/previous.app"
    fi
    if ! mv "$APP" "$OUT/PULSARBAR.app"; then
        if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$OUT/PULSARBAR.app"; fi
        exit 1
    fi
    if command -v node >/dev/null 2>&1 && [[ -f "$PWD/../desktop/scripts/checksums.mjs" ]]; then
        node "$PWD/../desktop/scripts/checksums.mjs" "$DISTS"
    fi
    print "Local build (ad hoc): $OUT/PULSARBAR.app and $DISTS/$dmg_name"
    exit 0
fi

# Only this opt-in path submits a signed archive to Apple for notarization.
identity="$PULSARBAR_MAC_SIGN_IDENTITY"
profile="$PULSARBAR_MAC_NOTARY_PROFILE"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
arch="$(lipo -archs "$APP/Contents/MacOS/AIBar")"
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || { print -u2 "Unexpected Mac architecture: $arch"; exit 1; }
name="PULSARBAR-$version-macos-$arch.dmg"
codesign --force --options runtime --timestamp --entitlements "$stage/widget.entitlements" --sign "$identity" "$WIDGET_APPEX"
codesign --force --options runtime --timestamp --sign "$identity" "$APP"
codesign --verify --deep --strict "$APP"
ditto -c -k --keepParent "$APP" "$stage/app.zip"
xcrun notarytool submit "$stage/app.zip" --keychain-profile "$profile" --wait
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute "$APP"
ln -s /Applications "$stage/image/Applications"
hdiutil create -volname PULSARBAR -srcfolder "$stage/image" -format UDZO "$stage/$name"
codesign --timestamp --sign "$identity" "$stage/$name"
xcrun notarytool submit "$stage/$name" --keychain-profile "$profile" --wait
xcrun stapler staple "$stage/$name"
xcrun stapler validate "$stage/$name"
codesign --verify --strict "$stage/$name"
spctl --assess --type open --context context:primary-signature "$stage/$name"
mv "$stage/$name" "$OUT/$name"
if [[ "$OUT" != "$DISTS" ]]; then
    cp -f "$OUT/$name" "$DISTS/$name"
fi
if command -v node >/dev/null 2>&1 && [[ -f "$PWD/../desktop/scripts/checksums.mjs" ]]; then
    node "$PWD/../desktop/scripts/checksums.mjs" "$DISTS"
fi
(cd "$OUT" && shasum -a 256 "$name")
print "Signed and notarized: $OUT/$name"
