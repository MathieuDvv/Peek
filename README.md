<p align="center">
  <img src="docs/media/peek-icon.png" alt="Peek’s app icon: a dotted chrome globe tucked into the corner of a black tile" width="128" height="128">
</p>

<h1 align="center">Peek</h1>

<p align="center"><strong>A native macOS browser for keeping your place on the web.</strong></p>

<p align="center"><a href="https://mathieudvv.github.io/Peek/">Peek website and TestFlight</a></p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white">
  <img alt="Swift 6.2" src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white">
  <img alt="AppKit and WebKit" src="https://img.shields.io/badge/AppKit%20%C2%B7%20WebKit-native-0A84FF">
  <img alt="Zero dependencies" src="https://img.shields.io/badge/dependencies-0-30D158">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-8E8E93"></a>
</p>

<p align="center">
  <img src="docs/media/page-color.gif" alt="Switching tabs in Peek: the tab strip and address bar take on each site’s header color, from GitHub’s dark gray to Hacker News orange" width="880">
</p>

Peek brings together persistent pins, side-by-side browsing, and page-aware Chat in a compact window. It wears liquid metal with a few brutalist edges: a dotted chrome globe, mono labels, and its own icon set. It uses the WebKit that ships with macOS and has zero third-party Swift packages.

<p align="center">
  <a href="#build-and-run"><b>Build and run</b></a> ·
  <a href="#what-you-can-do"><b>Features</b></a> ·
  <a href="#keyboard-shortcuts"><b>Shortcuts</b></a> ·
  <a href="#compatibility-notes"><b>Compatibility</b></a> ·
  <a href="bench/README.md"><b>Benchmarks</b></a>
</p>

---

## A closer look

### A look of its own

<table>
  <tr>
    <td width="55%" valign="top">
      <img src="docs/media/new-tab.gif" alt="Peek’s new tab page: a globe drawn in dithered chrome dots turns slowly above a blinking caret" width="100%">
    </td>
    <td width="45%" valign="top">
      <img src="docs/media/profile.png" alt="Settings › Profile: a dark pass card with a liquid metal rim, a chrome pass number up its left edge, the name Ada Lovelace, local browsing stats, a halftone band and a barcode stub" width="100%">
    </td>
  </tr>
</table>

Liquid metal controls, with small brutalist touches. The new tab globe is drawn in dithered chrome dots and turns slowly. Icons are Peek’s own: rounded, but built from straight lines, with a few four-point glints. Favicons are tidied for the tab strip: square logos become small tiles, and one-color marks take the tab’s text color so they never disappear.

Settings opens on **Profile**: a pass for this Mac, printed like a logistics label, with your name and stats counted locally. It tilts in 3D toward the pointer, and **Save Image…** exports it as a PNG.

### Follow the page’s color

The active tab and address bar adapt together as a site’s header changes, so the browser chrome feels like part of the page. Hover over the compact address to reveal the full URL.

### Browse side by side

<img src="docs/media/split-view.png" alt="Peek in split view: Stripe’s homepage on the left and the WebKit article on Wikipedia on the right, each pane with its own toolbar" width="100%">

Drag a tab down onto the page to pair it with the current tab. Drag the pair as a unit, resize the divider, or close either pane from the tab strip. <kbd>⌥</kbd><kbd>⌘</kbd>-click a link to open it in the other pane.

### One bar for tabs, history, and commands

<p align="center">
  <img src="docs/media/command-bar.gif" alt="Typing “webkit” into Peek’s command bar over GitHub: it offers a web search, a switch to the already-open Wikipedia tab, a Chat prompt, and suggestions" width="640">
</p>

Press <kbd>⌘</kbd><kbd>K</kbd> to search open tabs, history, and browser commands. The same query can go to the web or to Chat, and the Chat panel can take several tabs to compare.

### Quick Peek and Little Peek

<p align="center">
  <img src="docs/media/quick-peek.gif" alt="The Quick Peek bar, a black pill with a liquid metal send button, while “how does WebKit render a page?” is typed into it and offered to Chat" width="640">
</p>

<table>
  <tr>
    <td width="50%" valign="top">
      <b>Quick Peek</b> floats a Search or Ask bar over whatever you’re doing. Press <kbd>⌥</kbd><kbd>⇧</kbd><kbd>Space</kbd> from any app, and <kbd>Tab</kbd> to switch between Search and Ask. It stays available from the menu bar after you close the browser.
      <br><br>
      Links from other apps open in the same floating panel, so a link from chat or mail doesn’t pull you out of what you were doing. <b>Open in Peek</b> (<kbd>⌘</kbd><kbd>O</kbd>) moves the page into a tab.
      <br><br>
      <b>Little Peek</b>: hold <kbd>Space</kbd> and click a link to look at it in a card floating over the page. Keep it with <b>Open in New Tab</b> (<kbd>⌘</kbd><kbd>↩</kbd>) or <b>Open Here</b> (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>↩</kbd>), or press <kbd>Esc</kbd> to let it go.
    </td>
    <td width="50%" valign="top">
      <img src="docs/media/little-peek.png" alt="A Little Peek window showing the WebKit repository on GitHub, with an Open in Peek button in its title bar" width="100%">
    </td>
  </tr>
</table>

### Inspect and device mode

Press <kbd>⌥</kbd><kbd>⌘</kbd><kbd>I</kbd> for **Inspect**, Peek's own developer tools, docked below or beside the page:

- **Console** with styled `%c` output, tables, collapsed repeats, expandable objects and a prompt that completes names. Top-level `let` and `await` work, and `$0`, `$`, `$$` and `copy()` exist only in the prompt.
- **Elements**: pick anything on the page (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd>) to see its margin, padding and content drawn over it. The sidebar shows its box, its type with a contrast grade, live `element.style`, matched rules, computed styles, CSS variables and accessibility. Double-click an attribute or text to edit it.
- **Network**: a waterfall of every request with its timing breakdown. Requests made with `fetch` and `XMLHttpRequest` also show headers and bodies, with JSON as a tree.
- **Performance**: live frame rate and memory, DOM size, load milestones and Web Vitals graded against web.dev thresholds.
- **Storage**: local and session storage you can edit, and the site's cookies, including HttpOnly ones.

**Device mode** (<kbd>⇧</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>M</kbd>) shows the page at the size of an iPhone, Pixel, Galaxy, iPad or laptop, in a frame on a dotted stage. The page is laid out at the device's real width and scaled to fit. Phones send their mobile user agent. Rotate it, drag its edges to any size, force light or dark, or take a full-size screenshot to the clipboard and Downloads.

Inspect adds its script to a tab only after you first open it there. While it's closed, that script just keeps the latest console lines. **Open Web Inspector** stays in the page's context menu for Safari's full inspector.

### AI, only if you want it

One switch in **Settings › AI** turns every AI feature on or off. Off, Peek is a plain browser: Chat, Ask, Write with Chat, Peek MCP and the agents menu disappear, with their menus and shortcuts, and nothing AI-related runs or listens.

- **Peek MCP.** Coding agents on your Mac can list your tabs, read pages, take screenshots, and open, switch, or close tabs. Turn on **Let agents use Peek** and add it to Claude Code:

  ```sh
  claude mcp add peek -- /Applications/Peek.app/Contents/MacOS/Peek --mcp
  ```

  Other MCP clients run the same command as a stdio server. Peek listens on this Mac only and requires a key that only your account can read. Private windows are never shared. Letting agents run scripts on pages is a separate switch, off by default.
- **Agents in the toolbar.** A small pill counts the Claude Code and Codex sessions running on your Mac. Its dot is green while one works and amber while one waits for you. Click it to see what each agent is doing and its last few steps.

## What you can do

| | |
| --- | --- |
| 📌 **Keep your usual pages close** | Pins stay in sync across windows. They preload in the first regular window and load on selection in other windows. The new-tab page shows your bookmarks. |
| 🪟 **Browse side by side** | Pair two tabs in one, move the pair as a unit, and resize or close either pane. |
| 🎨 **Follow the page’s color** | The tab strip and address bar take on each site’s header color as you browse. |
| 💬 **Search or ask** | The command bar searches tabs, history, and browser commands. Switch a query between web results and Chat in the same tab, or give the Chat panel several tabs to compare. |
| 🗂️ **Switch contexts** | Use Spaces for sets of unpinned tabs. Quick Peek and Little Peek keep the web a keystroke away from other apps. |
| 💤 **Keep idle tabs light** | Background tabs can sleep after the interval you set. They restore their scroll position when reopened. Peek keeps tabs with drafts or playing media awake. |
| 📖 **Read and manage site data** | Find text on the page, open Reader, print, or export a PDF. Private windows keep their browsing history and site data in memory. Reset saved camera and microphone choices or remove stored data by site in Settings. |
| 🎬 **Float a video** | Picture in Picture uses the macOS floating player for supported video. |
| 🎟️ **Carry a pass** | Settings › Profile prints a ticket with your name and local stats. It tilts with the pointer and saves as a PNG. |
| 🧩 **Make it yours** | Install compatible Chrome Web Store or unpacked extensions. Unpinned extensions stay accessible from the toolbar menu. The built-in blocker can be turned off per site. |

## Build and run

Requires **macOS 26+**, **Xcode 26+** with Swift 6.2, and an **Apple silicon** Mac for the bundled build script.

```sh
./scripts/build.sh
open build/Peek.app
```

The script builds and signs a local app bundle, including the layered Liquid Glass icon. Pass `--install` to replace the copy in `/Applications` and launch it. For Chat features, connect your account in **Peek › Settings**. Browsing works independently of Chat sign-in.

Prefer the previous design? `./scripts/build-legacy.sh` builds **Peek Legacy**: the same browser with the line globe, Hugeicons and the old icon. It keeps its own tabs and data folder, copies your Peek settings, extensions and bookmarks on first launch, and runs next to Peek.

## Keyboard shortcuts

<details open>
<summary><b>Tabs and windows</b></summary>

| Action | Shortcut |
| --- | --- |
| Open the command bar | <kbd>⌘</kbd><kbd>K</kbd> |
| Pin or unpin the active tab | <kbd>⌘</kbd><kbd>D</kbd> |
| Bookmark the current page | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>D</kbd> |
| Reopen the last closed tab | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>T</kbd> |
| Open a new tab beside the current one | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>S</kbd> |
| Focus the left or right pane | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>←</kbd> / <kbd>⌥</kbd><kbd>⌘</kbd><kbd>→</kbd> |
| Switch Spaces | <kbd>⌃</kbd><kbd>1</kbd>–<kbd>⌃</kbd><kbd>9</kbd> |
| Clean up unpinned tabs | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>K</kbd> |
| Mute or unmute the active tab | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>M</kbd> |
| Open a private window | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>N</kbd> |
| Show History | <kbd>⌘</kbd><kbd>Y</kbd> |

</details>

<details open>
<summary><b>Focus mode and the keyboard</b></summary>

| Action | Shortcut |
| --- | --- |
| Focus mode: hide the tab and address bars | <kbd>⌘</kbd><kbd>\</kbd> |
| Hide or show the tab bar | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>T</kbd> |
| Hide or show the address bar | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>L</kbd> |
| Edit the address (in the command bar when the address bar is hidden) | <kbd>⌘</kbd><kbd>L</kbd> |
| Follow a link or control by its label | <kbd>⌘</kbd><kbd>J</kbd> |
| Open a link in a background tab by its label | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>J</kbd>, or <kbd>⇧</kbd> on the last letter |
| Move focus between address bar, page, and Chat | <kbd>F6</kbd> / <kbd>⇧</kbd><kbd>F6</kbd> |
| Float Chat over the page, or dock it | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>E</kbd> |
| Exit split view | <kbd>⇧</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>S</kbd> |

With the tab bar hidden, the window border is the drag handle and a short label names each tab you switch to.

</details>

<details open>
<summary><b>Pages</b></summary>

| Action | Shortcut |
| --- | --- |
| Find on page | <kbd>⌘</kbd><kbd>F</kbd> |
| Find the next or previous match | <kbd>⌘</kbd><kbd>G</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>G</kbd> |
| Toggle Reader | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>R</kbd> |
| Print the page | <kbd>⌘</kbd><kbd>P</kbd> |
| Toggle Picture in Picture | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>P</kbd> |

</details>

<details open>
<summary><b>Inspect</b></summary>

| Action | Shortcut |
| --- | --- |
| Show or hide Inspect | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>I</kbd> |
| Open the console | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>J</kbd> |
| Select an element on the page | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd> |
| Device mode | <kbd>⇧</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>M</kbd> |

</details>

<details open>
<summary><b>Ask, Quick Peek, and Little Peek</b></summary>

| Action | Shortcut |
| --- | --- |
| Open Ask | <kbd>⌘</kbd><kbd>E</kbd> |
| Ask about the current page | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>E</kbd> |
| Open Quick Peek from another app | <kbd>⌥</kbd><kbd>⇧</kbd><kbd>Space</kbd> by default |
| Switch between Search and Ask in Quick Peek | <kbd>Tab</kbd> |
| Move a Quick Peek result into a tab | <kbd>⌘</kbd><kbd>O</kbd> |
| Little Peek: look at a link in a floating card | Hold <kbd>Space</kbd> and click |
| Keep a Little Peek page in a new tab, or open it here | <kbd>⌘</kbd><kbd>↩</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>↩</kbd> |

</details>

<kbd>⌘</kbd><kbd>Q</kbd> closes the browser windows and keeps Quick Peek available from its shortcut and the macOS menu bar. Choose **Reopen Peek** in the menu-bar menu to restore the browser session, or **Quit Peek Completely** to exit.

Use `/summarize`, `/tldr`, `/keypoints`, `/explain`, `/translate`, `/compare`, or `/reply` in Chat for common tasks.

## Compatibility notes

- **Blocking.** Peek downloads uBlock Origin’s default filter lists and converts supported filters into native WebKit rules. Scriptlets, procedural cosmetic filters, and some network modifiers fall outside that conversion.
- **Extensions.** Peek runs extensions through `WKWebExtension`. Compatibility depends on the APIs each extension uses. Chrome’s proxy API and system-restricted helpers such as iCloud Passwords are unavailable in Peek.
- **Passkeys.** Browser passkeys require Apple’s browser entitlement and a matching provisioning profile. The build script supports one via `PEEK_PROVISIONING_PROFILE`.

## Benchmarks

[`bench/`](bench) compares Peek with Safari and Chrome on Speedometer 3.1 and a 60-tab stress run, each on a clean profile with matched viewports. A bare `WKWebView` host separates WebKit’s own costs from Peek’s. See [`bench/README.md`](bench/README.md) to run it.

## Source and license

| Path | What’s there |
| --- | --- |
| [`Sources/Peek/Browser`](Sources/Peek/Browser) | Browser UI, tabs, split view, and navigation |
| [`Sources/Peek/Ask`](Sources/Peek/Ask) | Chat and page-aware Ask |
| [`Sources/Peek/Agents`](Sources/Peek/Agents) | Peek MCP and the agents menu |
| [`Sources/Peek/DevTools`](Sources/Peek/DevTools) | Inspect: the panel, the page probe and device mode |
| [`Sources/Peek/Blocker`](Sources/Peek/Blocker) | Filter-list conversion to WebKit content rules |
| [`Sources/Peek/Extensions`](Sources/Peek/Extensions) | `WKWebExtension` hosting and Chrome Web Store installs |
| [`Resources/Peek.icon`](Resources/Peek.icon) | The Icon Composer project; its artwork comes from `scripts/icon-art.py` |
| [`Resources/PeekLegacy.icon`](Resources/PeekLegacy.icon) | Peek Legacy's icon (`scripts/legacy-icon-art.py`) |

Peek is released under the [MIT License](LICENSE).

<sub>Screenshots and recordings were captured from a fresh Peek profile. Site content belongs to its owners.</sub>
