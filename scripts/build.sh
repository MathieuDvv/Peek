#!/bin/zsh
# Builds Peek.app into ./build. Usage: scripts/build.sh [--install]
#   --install  copies the app to /Applications and relaunches it.
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --arch arm64
BIN=".build/release/Peek"
APP="build/Peek.app"
ICON="Resources/Peek.icon"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)"
ICON_OUTPUT="$(mktemp -d)"
trap 'rm -rf "$ICON_OUTPUT"' EXIT
xcrun actool --platform macosx --minimum-deployment-target "$MIN_MACOS" \
  --app-icon Peek --output-partial-info-plist "$ICON_OUTPUT/IconInfo.plist" \
  --compile "$ICON_OUTPUT" "$ICON"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Merge '$ICON_OUTPUT/IconInfo.plist'" "$APP/Contents/Info.plist"
# A build number that grows with every commit: macOS caches app icons per bundle version, so an
# unchanged number keeps showing the old icon in the Dock and Finder after an update.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
git diff --quiet HEAD 2>/dev/null || BUILD_NUMBER="$BUILD_NUMBER.$(date +%s)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
MARKETING_VERSION="$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' Mac/project.yml)"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${MARKETING_VERSION:-0.1.0}" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :PeekCloudSync" "$APP/Contents/Info.plist"
cp "$ICON_OUTPUT/Assets.car" "$ICON_OUTPUT/Peek.icns" Resources/PeekMark.svg Resources/PeekGlyph.svg "$APP/Contents/Resources/"
cp "$BIN" "$APP/Contents/MacOS/Peek"
strip -x "$APP/Contents/MacOS/Peek"

# A stable identity keeps Keychain items (the ChatGPT sign-in) readable across rebuilds.
IDENTITY="${PEEK_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"

# Passkeys need Apple's web-browser public-key-credential entitlement. Once Apple grants it to
# app.peek.Peek, download the provisioning profile and set PEEK_PROVISIONING_PROFILE to its path.
# Without a profile the entitlement must not be signed in, or macOS refuses to launch the app.
CLOUD_PROFILE="${PEEK_CLOUDKIT_PROFILE:-build/Peek-cloud.provisionprofile}"
ENTITLEMENTS="$ICON_OUTPUT/Peek.entitlements"
SIGN_OPTIONS=(--force --options runtime)
if [[ -n "${PEEK_PROVISIONING_PROFILE:-}" ]]; then
  cp "$PEEK_PROVISIONING_PROFILE" "$APP/Contents/embedded.provisionprofile"
  cp Resources/Peek-passkeys.entitlements "$ENTITLEMENTS"
  echo "Passkeys: enabled (profile embedded)"
else
  echo "Passkeys: off (set PEEK_PROVISIONING_PROFILE once Apple grants the entitlement)"
fi
if [[ -f "$CLOUD_PROFILE" ]]; then
  # A single profile must cover all the entitlements signed into one app.
  PROFILE="${PEEK_PROVISIONING_PROFILE:-$CLOUD_PROFILE}"
  PROFILE_INFO="$ICON_OUTPUT/Profile.plist"
  security cms -D -i "$PROFILE" > "$PROFILE_INFO"
  PROFILE_CONTAINERS="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.icloud-container-identifiers' "$PROFILE_INFO" 2>/dev/null || true)"
  if [[ "$PROFILE_CONTAINERS" == *iCloud.app.peek.Peek* ]]; then
    cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
    if [[ -f "$ENTITLEMENTS" ]]; then
      /usr/libexec/PlistBuddy -c "Merge Resources/Peek-cloud.entitlements" "$ENTITLEMENTS"
    else
      cp Resources/Peek-cloud.entitlements "$ENTITLEMENTS"
    fi
    APP_IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$PROFILE_INFO")"
    TEAM_IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.team-identifier' "$PROFILE_INFO")"
    /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $APP_IDENTIFIER" "$ENTITLEMENTS"
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM_IDENTIFIER" "$ENTITLEMENTS"
    /usr/libexec/PlistBuddy -c 'Add :PeekCloudSync bool true' "$APP/Contents/Info.plist"
    echo "iCloud sync: enabled"
  fi
fi
if [[ -f "$ENTITLEMENTS" ]]; then SIGN_OPTIONS+=(--entitlements "$ENTITLEMENTS"); fi
codesign "${SIGN_OPTIONS[@]}" --sign "${IDENTITY:--}" "$APP"
echo "Signed with: ${IDENTITY:-ad-hoc}"
du -sh "$APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x Peek 2>/dev/null || true
  # Wait for the old copy to finish quitting (up to 10s): reopening while it's still shutting down makes
  # LaunchServices fail with -600 or -609.
  for _ in {1..50}; do pgrep -x Peek >/dev/null || break; sleep 0.2; done
  rm -rf /Applications/Peek.app
  cp -R "$APP" /Applications/
  open -n -a /Applications/Peek.app
  echo "Installed to /Applications/Peek.app"
fi
