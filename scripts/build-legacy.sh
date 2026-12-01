#!/bin/zsh
# Builds "Peek Legacy.app", Peek's previous design, into ./build. Usage: scripts/build-legacy.sh [--install]
#   --install  copies the app to /Applications and relaunches it.
# Same code as Peek: the old drawing comes back when the bundle identifier ends in ".legacy" (see Edition).
# It has its own bundle identifier, defaults and support folder ("Peek Legacy"), so it runs next to Peek
# without touching Peek's tabs or settings. On first launch it copies Peek's settings, account, extensions,
# bookmarks and history.
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --arch arm64
BIN=".build/release/Peek"
NAME="Peek Legacy"
EXE="PeekLegacy"
APP="build/$NAME.app"
ICON="Resources/PeekLegacy.icon"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)"
ICON_OUTPUT="$(mktemp -d)"
trap 'rm -rf "$ICON_OUTPUT"' EXIT
xcrun actool --platform macosx --minimum-deployment-target "$MIN_MACOS" \
  --app-icon PeekLegacy --output-partial-info-plist "$ICON_OUTPUT/IconInfo.plist" \
  --compile "$ICON_OUTPUT" "$ICON" >/dev/null

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
PLIST="$APP/Contents/Info.plist"
cp Resources/Info.plist "$PLIST"
/usr/libexec/PlistBuddy -c "Merge '$ICON_OUTPUT/IconInfo.plist'" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.peek.Peek.legacy" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $NAME" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $NAME" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $EXE" "$PLIST"
# macOS caches app icons per bundle version: a new number each build keeps the Dock current.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1).$(date +%s)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
cp "$ICON_OUTPUT/Assets.car" "$ICON_OUTPUT/PeekLegacy.icns" "$APP/Contents/Resources/"
cp Resources/PeekMark.svg Resources/PeekGlyph.svg "$APP/Contents/Resources/"
cp "$BIN" "$APP/Contents/MacOS/$EXE"
strip -x "$APP/Contents/MacOS/$EXE"

IDENTITY="${PEEK_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
codesign --force --options runtime --sign "${IDENTITY:--}" "$APP"
echo "Signed with: ${IDENTITY:-ad-hoc}"
du -sh "$APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x "$EXE" 2>/dev/null || true
  for _ in {1..50}; do pgrep -x "$EXE" >/dev/null || break; sleep 0.2; done
  rm -rf "/Applications/$NAME.app"
  cp -R "$APP" /Applications/
  open "/Applications/$NAME.app"
  echo "Installed to /Applications/$NAME.app"
fi
