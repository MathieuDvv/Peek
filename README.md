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
| **Keep your usual pages close** | Pins stay in sync across windows. They preload in the first regular window and load on selection in other windows. The new-tab page shows your bookmarks. |
| **Browse side by side** | Drag a tab down onto the page to pair it with the current tab. Drag the pair as a unit, resize the divider, or close either pane from the tab strip. Option-Command-click a link to open it in the other pane. |
| **Follow the page’s color** | The active tab and address bar adapt together as a site’s header changes. Hover over the compact address to reveal the full URL. |
| **Search or ask** | The command bar searches tabs, history, and browser commands. Switch a query between web results and Chat in the same tab, or give the Chat panel several tabs to compare. |
| **Switch contexts** | Use Spaces for sets of unpinned tabs. Quick Peek opens a floating Search or Ask window, and Little Peek can open links from other apps in a smaller window. Both offer **Open in Peek**. |
| **Keep idle tabs light** | Background tabs can sleep after the interval you set. They restore their scroll position when reopened. Peek keeps tabs with drafts or playing media awake. |
| **Read and manage site data** | Find text on the page, open Reader, print, or export a PDF. Private windows keep their browsing history and site data in memory. Reset saved camera and microphone choices or remove stored data by site in Settings. |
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
| Reopen the last closed tab | `⇧⌘T` |
| Open a private window | `⇧⌘N` |
| Find on page | `⌘F` |
| Find the next or previous match | `⌘G` / `⇧⌘G` |
| Print the page | `⌘P` |
| Toggle Reader | `⌥⌘R` |
| Open the command bar | `⌘K` |
| Open a new tab beside the current one | `⌥⌘S` |
| Focus the left or right pane | `⌥⌘←` / `⌥⌘→` |
| Switch Spaces | `⌃1`–`⌃9` |
| Toggle Picture in Picture | `⌥⌘P` |
| Mute or unmute the active tab | `⇧⌘M` |
| Open Ask | `⌘E` |
| Ask about the current page | `⇧⌘E` |
| Open Quick Peek from another app | `⌥⇧Space` by default |
| Switch between Search and Ask in Quick Peek | `Tab` |
| Move a Quick Peek result or Little Peek page into a tab | `⌘O` |
| Clean up unpinned tabs | `⇧⌘K` |

`⌘Q` closes the browser windows and keeps Quick Peek available from its shortcut and the macOS menu bar. Choose **Reopen Peek** in the menu-bar menu to restore the browser session, or **Quit Peek Completely** to exit.

Use `/summarize`, `/tldr`, `/keypoints`, `/explain`, `/translate`, `/compare`, or `/reply` in Chat for common tasks.

## Compatibility notes

- **Blocking.** Peek downloads uBlock Origin’s default filter lists and converts supported filters into native WebKit rules. Scriptlets, procedural cosmetic filters, and some network modifiers fall outside that conversion.
- **Extensions.** Peek runs extensions through `WKWebExtension`. Compatibility depends on the APIs each extension uses. Chrome’s proxy API and system-restricted helpers such as iCloud Passwords are unavailable in Peek.
- **Passkeys.** Browser passkeys require Apple’s browser entitlement and a matching provisioning profile. The build script supports one via `PEEK_PROVISIONING_PROFILE`.

## Source and license

Browser UI and navigation live in [`Sources/Peek/Browser`](Sources/Peek/Browser). [`Ask`](Sources/Peek/Ask), [`Blocker`](Sources/Peek/Blocker), and [`Extensions`](Sources/Peek/Extensions) hold the corresponding integrations. The editable Icon Composer project is in [`Resources/Peek.icon`](Resources/Peek.icon).

[MIT License](LICENSE)
