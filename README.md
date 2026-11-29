<p align="center">
  <img src="Resources/Peek.icon/Assets/PeekMark.svg" alt="Peek’s grid sphere mark" width="112" height="112">
</p>

<h1 align="center">Peek</h1>

<p align="center"><strong>A native macOS browser for keeping your place on the web.</strong></p>
<p align="center">Swift 6 · AppKit · WebKit · MIT</p>

Peek brings together persistent pins, side-by-side browsing, and page-aware Chat in a compact window. It uses the WebKit that ships with macOS and has zero third-party Swift packages.

## What you can do

| | |
| --- | --- |
| **Keep your usual pages close** | Pinned pages preload in every window. Pin order stays in sync, and inactive unpinned tabs can close automatically. The new-tab page shows your bookmarks. |
| **Browse side by side** | Pair two pages in one tab. Drag the pair as a unit, resize the divider, or close either pane from the tab strip. |
| **Follow the page’s color** | The active tab and address bar adapt together as a site’s header changes. Hover over the compact address to reveal the full URL. |
| **Search or ask** | Suggestions draw on your open tabs, bookmarks, history and past searches, and known addresses complete as you type. Switch a query between web results and Chat in the same tab. Full-page Chat streams answers, and the Ask panel can include the current page and your selection. |
| **Float a video** | Picture in Picture uses the macOS floating player for supported video. |
| **Make it yours** | Install compatible Chrome Web Store or unpacked extensions. Unpinned extensions stay accessible from the toolbar menu. The built-in blocker can be turned off per site. |

## Build and run

Requires **macOS 26+**, **Xcode 26+** with Swift 6.2, and an **Apple silicon** Mac for the bundled build script.

```sh
./scripts/build.sh
open build/Peek.app
```

The script builds and signs a local app bundle, including the layered Liquid Glass icon. Pass `--install` to replace the copy in `/Applications` and launch it. For Chat features, connect your account in **Peek › Settings**. Browsing works independently of Chat sign-in.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Pin or unpin the active tab | `⌘D` |
| Bookmark the current page | `⇧⌘D` |
| Show History | `⌘Y` |
| Open a new tab beside the current one | `⌥⌘S` |
| Toggle Picture in Picture | `⌥⌘P` |
| Open Ask | `⌘E` |
| Ask about the current page | `⇧⌘E` |
| Clean up unpinned tabs | `⇧⌘K` |

## Compatibility notes

- **Blocking.** Peek downloads uBlock Origin’s default filter lists and converts supported filters into native WebKit rules. Scriptlets, procedural cosmetic filters, and some network modifiers fall outside that conversion.
- **Extensions.** Peek runs extensions through `WKWebExtension`. Compatibility depends on the APIs each extension uses. Chrome’s proxy API and system-restricted helpers such as iCloud Passwords are unavailable in Peek.
- **Passkeys.** Browser passkeys require Apple’s browser entitlement and a matching provisioning profile. The build script supports one via `PEEK_PROVISIONING_PROFILE`.

## Source and license

Browser UI and navigation live in [`Sources/Peek/Browser`](Sources/Peek/Browser). [`Ask`](Sources/Peek/Ask), [`Blocker`](Sources/Peek/Blocker), and [`Extensions`](Sources/Peek/Extensions) hold the corresponding integrations. The editable Icon Composer project is in [`Resources/Peek.icon`](Resources/Peek.icon).

[MIT License](LICENSE)
