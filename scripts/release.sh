#!/bin/zsh
# Archives Peek and uploads it to App Store Connect for TestFlight.
# Usage: scripts/release.sh [mac|ios|all]   (default: all)
#
# The build number is the commit count, so every release from a new commit goes up. Commit first:
# a dirty tree would upload code that isn't in git under a number that a later commit will reuse.
# Signing is Xcode's automatic signing with the team's cloud-managed distribution certificates, so
# the Xcode account for team PTPP79L5A4 must be signed in (Xcode › Settings › Accounts).
set -euo pipefail
cd "${0:A:h}/.."

which="${1:-all}"
if ! git diff --quiet HEAD; then
  echo "Commit your changes first: TestFlight builds are numbered by commit." >&2
  exit 1
fi
BUILD="$(git rev-list --count HEAD)"
OUT="build/release"
rm -rf "$OUT"
mkdir -p "$OUT"

release() {
  local name="$1" project="$2" platform="$3"
  echo "› $name build $BUILD"
  (cd "${project:h}" && xcodegen generate --quiet)
  xcodebuild -project "$project" -scheme "${project:t:r}" -configuration Release \
    -destination "generic/platform=$platform" -archivePath "$OUT/$name.xcarchive" \
    -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD" archive -quiet
  xcodebuild -exportArchive -archivePath "$OUT/$name.xcarchive" -exportOptionsPlist scripts/ExportOptions.plist \
    -exportPath "$OUT/$name" -allowProvisioningUpdates
  echo "› $name build $BUILD uploaded; it shows up in TestFlight once App Store Connect has processed it."
}

case "$which" in
  mac) release Mac Mac/Peek.xcodeproj macOS ;;
  ios) release iPhone Mobile/PeekMobile.xcodeproj iOS ;;
  all) release Mac Mac/Peek.xcodeproj macOS; release iPhone Mobile/PeekMobile.xcodeproj iOS ;;
  *) echo "Usage: scripts/release.sh [mac|ios|all]" >&2; exit 1 ;;
esac
