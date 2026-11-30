#!/bin/zsh
# Prepares the benchmark work folder: Speedometer 3.1, Chrome for Testing, the window helper, and a
# copy of Peek with its own bundle ID so it never touches your everyday Peek profile.
# Usage: bench/setup.sh [--skip-build]
# The folder defaults to ~/Library/Caches/PeekBench; set PEEK_BENCH_DIR to put it elsewhere.
set -euo pipefail
cd "${0:A:h}/.."
REPO="$PWD"
WORK="${PEEK_BENCH_DIR:-$HOME/Library/Caches/PeekBench}"
mkdir -p "$WORK"

if [[ ! -f "$WORK/speedometer31/index.html" ]]; then
  echo "Fetching Speedometer (release/3.1)…"
  rm -rf "$WORK/speedometer31"
  git clone --quiet --depth 1 --branch release/3.1 https://github.com/WebKit/Speedometer "$WORK/speedometer31"
fi

if [[ ! -d "$WORK/chrome-mac-arm64/Google Chrome for Testing.app" ]]; then
  echo "Fetching Chrome for Testing (Stable)…"
  url=$(curl -fsSL https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json \
    | python3 -c 'import json,sys; d=json.load(sys.stdin)["channels"]["Stable"]; print(next(x["url"] for x in d["downloads"]["chrome"] if x["platform"]=="mac-arm64"))')
  curl -fsSL "$url" -o "$WORK/chrome.zip"
  rm -rf "$WORK/chrome-mac-arm64"
  ditto -x -k "$WORK/chrome.zip" "$WORK"
  rm "$WORK/chrome.zip"
  xattr -dr com.apple.quarantine "$WORK/chrome-mac-arm64" 2>/dev/null || true
fi

xcrun swiftc -O -o "$WORK/window" bench/window.swift

# A bare WKWebView host, to separate WebKit's own costs from Peek's.
HOST="$WORK/MinimalHost.app"
rm -rf "$HOST"
mkdir -p "$HOST/Contents/MacOS"
xcrun swiftc -O -o "$HOST/Contents/MacOS/MinimalHost" bench/MinimalHost.swift
cat > "$HOST/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.peek.MinimalHost</string>
<key>CFBundleExecutable</key><string>MinimalHost</string>
<key>CFBundleName</key><string>MinimalHost</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>http</string></array></dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$HOST" 2>/dev/null

if [[ "${1:-}" != "--skip-build" ]]; then
  scripts/build.sh
fi
APP="$WORK/PeekBenchmark.app"
rm -rf "$APP"
cp -R build/Peek.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.peek.Peek.benchmark" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName PeekBenchmark" "$APP/Contents/Info.plist" 2>/dev/null || true
REV="$(git -C "$REPO" rev-parse --short HEAD)$(git -C "$REPO" diff --quiet HEAD -- Sources Package.swift || echo '+dirty')"
echo "$REV" > "$APP/Contents/Resources/bench-revision.txt"
codesign --force --sign - "$APP" 2>/dev/null
echo "PeekBenchmark built from $REV"
echo "Ready in $WORK"
