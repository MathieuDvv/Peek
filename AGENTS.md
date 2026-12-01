# Peek development installs

After each completed Peek implementation pass, verify the changes and install both updated apps locally.

- macOS: run `./scripts/build.sh --install` to replace `/Applications/Peek.app` and relaunch it. For iCloud sync, keep the Mac development profile for `app.peek.Peek` at `build/Peek-cloud.provisionprofile` or set `PEEK_CLOUDKIT_PROFILE` to its path.
- iOS: identify the paired physical iPhone with `xcrun devicectl list devices`. Build the `PeekMobile` scheme in `Mobile/PeekMobile.xcodeproj` for that device with signing enabled, then install the resulting `Peek.app` with `xcrun devicectl device install app`. Keep the existing `app.peek.PeekMobile` bundle identifier so the app updates in place. Once Apple grants the iOS browser capability, use `CODE_SIGN_ENTITLEMENTS=../Resources/Peek-mobile-browser.entitlements` with the updated development profile.

Verify both installations. If one device is unavailable or its install is blocked, finish the other install and report the device-specific blocker.
