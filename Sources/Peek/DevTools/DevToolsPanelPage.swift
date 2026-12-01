/// Peek Inspect's interface: one self-contained page (no network, no dependencies) shown in the panel's
/// own web view. It talks to Peek through `webkit.messageHandlers.peek` (which replies), and Peek pushes
/// page events into it through `DT.receive`.
enum DevToolsPanelPage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="color-scheme" content="light dark">
<style>
:root {
  --bg: #fcfcfd; --bg2: #f5f5f7; --bg3: #ececf0; --hover: rgba(0,0,0,.035); --line: rgba(0,0,0,.075); --line2: rgba(0,0,0,.13);
  --text: #1a1a1f; --dim: #6c6c76; --faint: #a4a4ae;
  --accent: #e2741a; --accent-ink: #b85a0c; --accent-soft: rgba(226,116,26,.11); --sel: rgba(226,116,26,.10);
  --red: #e0434b; --red-soft: rgba(224,67,75,.065); --red-line: rgba(224,67,75,.18);
  --amber: #b77d00; --amber-soft: rgba(255,190,50,.12); --amber-line: rgba(220,160,20,.25);
  --green: #24945a; --blue: #2f74e6; --violet: #7c4ddb; --pink: #d03f87; --teal: #0d8c99;
  --s-tag: #c4500f; --s-attr: #2f63c4; --s-val: #23803f; --s-str: #23803f; --s-num: #6b3fd0; --s-key: #9e2a63; --s-null: #8c8c96; --s-fn: #0d7f8c; --s-punc: #8c8c96;
  --m: rgba(255,166,92,.30); --b: rgba(255,214,110,.45); --p: rgba(126,214,150,.38); --c: rgba(104,160,255,.38);
  --shadow: 0 10px 30px rgba(0,0,0,.12), 0 0 0 .5px rgba(0,0,0,.12);
  --mono: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
  --ui: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
  --ease: cubic-bezier(.22, 1, .36, 1);
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #141416; --bg2: #1a1a1d; --bg3: #232328; --hover: rgba(255,255,255,.035); --line: rgba(255,255,255,.065); --line2: rgba(255,255,255,.11);
    --text: #ececf1; --dim: #9a9aa5; --faint: #5d5d67;
    --accent: #ffa64d; --accent-ink: #ffb870; --accent-soft: rgba(255,166,77,.13); --sel: rgba(255,166,77,.10);
    --red: #ff6b70; --red-soft: rgba(255,92,98,.075); --red-line: rgba(255,92,98,.17);
    --amber: #ffc95c; --amber-soft: rgba(255,201,92,.07); --amber-line: rgba(255,201,92,.16);
    --green: #5ad08f; --blue: #6ea8ff; --violet: #b49cff; --pink: #ff8fc4; --teal: #66d4de;
    --s-tag: #ff9e64; --s-attr: #9cc2ff; --s-val: #b4e2a0; --s-str: #b4e2a0; --s-num: #c5a8ff; --s-key: #f3a6cb; --s-null: #7c7c87; --s-fn: #7fd5df; --s-punc: #6f6f79;
    --shadow: 0 12px 34px rgba(0,0,0,.45), 0 0 0 .5px rgba(255,255,255,.1);
    --m: rgba(255,150,70,.16); --b: rgba(255,205,90,.20); --p: rgba(110,210,140,.17); --c: rgba(100,160,255,.30);
  }
  .bm { color: var(--text); }
  .bm .mg { border-color: rgba(255,150,70,.4); }
}
* { box-sizing: border-box; }
html, body { margin: 0; height: 100%; overflow: hidden; background: var(--bg); color: var(--text); font: 12px/1.45 var(--ui);
  -webkit-font-smoothing: antialiased; -webkit-user-select: none; cursor: default; }
::selection { background: var(--accent-soft); }
button { font: inherit; color: inherit; background: none; border: 0; padding: 0; cursor: default; }
input, textarea { font: inherit; color: inherit; }
.mono, code { font-family: var(--mono); font-size: 11.5px; }
.lbl { font: 600 9.5px/1 var(--mono); letter-spacing: .09em; text-transform: uppercase; color: var(--dim); }
.dim { color: var(--dim); } .faint { color: var(--faint); }
.sel-text { -webkit-user-select: text; cursor: text; }
::-webkit-scrollbar { width: 10px; height: 10px; }
::-webkit-scrollbar-thumb { background: var(--line2); border-radius: 10px; border: 3px solid transparent; background-clip: content-box; }
::-webkit-scrollbar-thumb:hover { background-color: var(--faint); }
::-webkit-scrollbar-corner { background: transparent; }

#app { display: flex; flex-direction: column; height: 100%; }

/* ---- Toolbar ---- */
#bar { height: 38px; flex: none; display: flex; align-items: center; gap: 2px; padding: 0 6px 0 8px; border-bottom: 1px solid var(--line); background: var(--bg); position: relative; }
.ib { width: 28px; height: 28px; display: grid; place-items: center; border-radius: 8px; color: var(--dim); transition: background .15s, color .15s, transform .1s; flex: none; }
.ib:hover { background: var(--hover); color: var(--text); }
.ib:active { transform: scale(.94); }
.ib.on { color: var(--accent); background: var(--accent-soft); }
.ib svg { width: 16px; height: 16px; fill: none; stroke: currentColor; stroke-width: 1.6; stroke-linecap: round; stroke-linejoin: round; }
.sep { width: 1px; height: 16px; background: var(--line2); margin: 0 6px; flex: none; }
#tabs { display: flex; position: relative; height: 28px; align-items: stretch; flex: none; }
#tabs button { position: relative; z-index: 1; padding: 0 11px; border-radius: 8px; color: var(--dim); font-weight: 500; font-size: 12px; display: flex; align-items: center; gap: 6px; transition: color .15s; white-space: nowrap; }
#tabs button:hover { color: var(--text); }
#tabs button.on { color: var(--text); }
#tabs .ti { display: none; width: 15px; height: 15px; fill: none; stroke: currentColor; stroke-width: 1.7; stroke-linecap: round; stroke-linejoin: round; }
#tabs .pip { min-width: 15px; height: 15px; padding: 0 4px; border-radius: 8px; font: 600 9.5px/15px var(--mono); text-align: center; color: #fff; background: var(--red); display: none; }
#tabs .pip.warn { background: var(--amber); color: #1a1a1f; }
#tabs .pip.show { display: inline-block; }
#ind { position: absolute; z-index: 0; top: 0; height: 28px; border-radius: 8px; background: var(--bg3); box-shadow: inset 0 0 0 .5px var(--line2); transition: transform .32s var(--ease), width .32s var(--ease); }
#bar .grow { flex: 1; min-width: 8px; }
#where { font: 500 10.5px var(--mono); color: var(--faint); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; max-width: 32vw; margin-right: 6px; }

/* ---- Panels ---- */
main { flex: 1; position: relative; min-height: 0; }
.panel { position: absolute; inset: 0; display: none; flex-direction: column; }
.panel.on { display: flex; animation: in .22s var(--ease); }
@keyframes in { from { opacity: 0; transform: translateY(3px); } to { opacity: 1; transform: none; } }
@media (prefers-reduced-motion: reduce) { .panel.on { animation: none; } #ind { transition: none; } }
.sub { height: 34px; flex: none; display: flex; align-items: center; gap: 6px; padding: 0 8px; border-bottom: 1px solid var(--line); }
.search { display: flex; align-items: center; gap: 6px; height: 24px; padding: 0 8px; border-radius: 7px; background: var(--bg2); box-shadow: inset 0 0 0 .5px var(--line); width: 200px; flex: none; transition: box-shadow .15s, width .25s var(--ease); }
.search:focus-within { box-shadow: inset 0 0 0 1px var(--accent); width: 240px; }
.search svg { width: 12px; height: 12px; stroke: var(--faint); fill: none; stroke-width: 1.8; flex: none; }
.search input { border: 0; outline: 0; background: none; flex: 1; min-width: 0; font-size: 11.5px; }
.search input::placeholder { color: var(--faint); }
.chips { display: flex; gap: 2px; overflow: hidden; }
.chip { height: 22px; padding: 0 8px; border-radius: 6px; color: var(--dim); font-size: 11px; font-weight: 500; display: flex; align-items: center; gap: 5px; white-space: nowrap; transition: background .15s, color .15s; }
.chip:hover { color: var(--text); background: var(--hover); }
.chip.on { color: var(--text); background: var(--bg3); box-shadow: inset 0 0 0 .5px var(--line2); }
.chip .n { font: 500 10px var(--mono); color: var(--faint); }
.chip .dot { width: 6px; height: 6px; border-radius: 3px; }
.toggle { display: flex; align-items: center; gap: 6px; color: var(--dim); font-size: 11px; white-space: nowrap; }
.toggle i { width: 24px; height: 14px; border-radius: 7px; background: var(--bg3); box-shadow: inset 0 0 0 .5px var(--line2); position: relative; transition: background .2s; }
.toggle i::after { content: ''; position: absolute; left: 2px; top: 2px; width: 10px; height: 10px; border-radius: 5px; background: #fff; box-shadow: 0 1px 2px rgba(0,0,0,.3); transition: transform .25s var(--ease); }
.toggle.on i { background: var(--accent); }
.toggle.on i::after { transform: translateX(10px); }
.empty { position: absolute; inset: 0; display: grid; place-items: center; text-align: center; color: var(--dim); pointer-events: none; }
.empty b { display: block; color: var(--text); font-weight: 600; font-size: 13px; margin-bottom: 4px; }
.empty .dots { width: 54px; height: 54px; margin: 0 auto 14px; border-radius: 50%;
  background: radial-gradient(circle, var(--faint) 1.1px, transparent 1.4px) 0 0/6px 6px; -webkit-mask: radial-gradient(circle at 35% 35%, #000 30%, rgba(0,0,0,.25) 72%); opacity: .9; }

/* ---- Console ---- */
#c-list { flex: 1; overflow: auto; font-family: var(--mono); font-size: 11.5px; line-height: 17px; padding-bottom: 4px; }
.cr { display: flex; gap: 8px; padding: 4px 10px 4px 0; border-bottom: 1px solid var(--line); position: relative; content-visibility: auto; contain-intrinsic-size: auto 26px; }
.cr .g { width: 26px; flex: none; display: flex; justify-content: flex-end; padding-top: 1px; }
.cr .g svg { width: 12px; height: 12px; fill: none; stroke: currentColor; stroke-width: 1.9; stroke-linecap: round; stroke-linejoin: round; }
.cr .m { flex: 1; min-width: 0; white-space: pre-wrap; word-break: break-word; -webkit-user-select: text; cursor: text; }
.cr .src { flex: none; color: var(--faint); font-size: 10.5px; max-width: 34%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; text-align: right; }
.cr .src:hover { color: var(--accent); text-decoration: underline; cursor: pointer; }
.cr .cnt { flex: none; align-self: flex-start; min-width: 18px; height: 16px; padding: 0 5px; border-radius: 8px; background: var(--bg3); color: var(--dim); font-size: 10px; line-height: 16px; text-align: center; }
.cr.error { background: var(--red-soft); border-bottom-color: var(--red-line); color: var(--red); }
.cr.error .g { color: var(--red); }
.cr.error .cnt { background: var(--red); color: #fff; }
.cr.warn { background: var(--amber-soft); border-bottom-color: var(--amber-line); }
.cr.warn .g { color: var(--amber); } .cr.warn .cnt { background: var(--amber); color: #1a1a1f; }
.cr.info .g { color: var(--blue); }
.cr.debug { color: var(--dim); } .cr.debug .g { color: var(--faint); }
.cr.echo { color: var(--dim); } .cr.echo .g { color: var(--accent); }
.cr.result .g { color: var(--faint); }
.cr.nav { color: var(--faint); background: linear-gradient(90deg, var(--accent-soft), transparent 60%); padding-top: 5px; padding-bottom: 5px; font-size: 10.5px; }
.cr.nav .g { color: var(--accent); }
.cr.nav a { color: var(--dim); }
.cr.hint { color: var(--dim); font-family: var(--ui); font-size: 11.5px; }
.cr.hint a { color: var(--accent); cursor: pointer; }
.cr.group { font-weight: 600; }
.cr.hidden { display: none; }
.stack { color: var(--dim); margin-top: 3px; padding-left: 10px; border-left: 1px solid var(--line2); font-size: 10.5px; }
#c-prompt { flex: none; display: flex; gap: 8px; align-items: flex-start; padding: 7px 10px 8px 0; border-top: 1px solid var(--line); position: relative; background: var(--bg); }
#c-prompt .g { width: 26px; flex: none; text-align: right; color: var(--accent); font: 700 13px/18px var(--mono); }
#c-input { flex: 1; border: 0; outline: 0; resize: none; background: none; font: 11.5px/18px var(--mono); height: 18px; max-height: 40vh; padding: 0; caret-color: var(--accent); -webkit-user-select: text; }
#c-input::placeholder { color: var(--faint); }
#c-ac { position: absolute; left: 34px; bottom: calc(100% + 4px); min-width: 180px; max-width: 360px; max-height: 220px; overflow: auto; padding: 4px; border-radius: 10px; background: var(--bg2); box-shadow: var(--shadow); font: 11.5px/20px var(--mono); display: none; z-index: 5; }
#c-ac.show { display: block; animation: in .14s var(--ease); }
#c-ac div { padding: 0 8px; border-radius: 6px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
#c-ac div.on { background: var(--accent-soft); color: var(--accent-ink); }
#c-ac b { color: var(--accent); font-weight: 600; }

/* values */
.v-str { color: var(--s-str); } .v-num { color: var(--s-num); } .v-null { color: var(--s-null); } .v-key { color: var(--s-key); }
.v-fn { color: var(--s-fn); font-style: italic; } .v-sym { color: var(--s-key); } .v-err { color: var(--red); } .v-punc { color: var(--s-punc); }
.v-cls { color: var(--dim); }
.obj { display: inline; }
.obj > .oh { cursor: pointer; border-radius: 4px; }
.obj > .oh:hover { background: var(--hover); }
.tw { display: inline-block; width: 10px; height: 10px; margin-right: 3px; vertical-align: -1px; transition: transform .18s var(--ease); }
.tw::before { content: ''; display: block; width: 0; height: 0; margin: 2px 0 0 2px; border-left: 5px solid var(--faint); border-top: 3.5px solid transparent; border-bottom: 3.5px solid transparent; }
.open > .oh .tw, .open > .nr .tw { transform: rotate(90deg); }
.ob { display: none; padding-left: 14px; border-left: 1px solid var(--line); margin-left: 4px; }
.open > .ob { display: block; }
.prop { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.prop .k.ne { opacity: .6; }
.getter { color: var(--accent); cursor: pointer; text-decoration: underline dotted; }
.nodechip { color: var(--s-tag); border-radius: 4px; padding: 0 2px; margin: 0 -2px; cursor: pointer; }
.nodechip:hover { background: var(--accent-soft); }
.nodechip .a { color: var(--s-attr); }
table.ct { border-collapse: collapse; margin: 4px 0; font-size: 11px; }
table.ct th, table.ct td { border: 1px solid var(--line2); padding: 2px 8px; text-align: left; white-space: nowrap; max-width: 260px; overflow: hidden; text-overflow: ellipsis; }
table.ct th { background: var(--bg2); font-weight: 600; color: var(--dim); }

/* ---- Elements ---- */
#p-elements .split { flex: 1; display: flex; min-height: 0; }
#e-left { flex: 1; min-width: 0; display: flex; flex-direction: column; }
#e-tree { flex: 1; overflow: auto; font: 11.5px/20px var(--mono); padding: 4px 0 24px; outline: none; }
.n > .ob { border: 0; padding: 0; margin: 0; }
.nr { padding-left: calc(var(--d) * 14px + 20px); white-space: nowrap; position: relative; border-radius: 0; }
.nr:hover { background: var(--hover); }
.nr.sel { background: var(--sel); }
.nr.sel::before { content: ''; position: absolute; left: 0; top: 2px; bottom: 2px; width: 2px; border-radius: 2px; background: var(--accent); }
.nr.flash { animation: flash .9s ease-out; }
@keyframes flash { 0% { background: var(--amber-soft); box-shadow: inset 0 0 0 1px var(--amber-line); } 100% { background: transparent; } }
.nr .tw { margin-left: -13px; cursor: pointer; }
.nr .tw.none { visibility: hidden; }
.t-tag { color: var(--s-tag); } .t-an { color: var(--s-attr); } .t-av { color: var(--s-val); } .t-p { color: var(--s-punc); }
.t-txt { color: var(--text); } .t-com { color: var(--faint); font-style: italic; } .t-sh { color: var(--dim); font-style: italic; }
.t-av[contenteditable], .t-txt[contenteditable] { outline: 1px solid var(--accent); border-radius: 3px; background: var(--bg); -webkit-user-select: text; padding: 0 2px; }
.ell { display: inline-block; padding: 0 4px; margin: 0 2px; border-radius: 4px; background: var(--bg3); color: var(--dim); line-height: 13px; font-size: 10px; cursor: pointer; }
#e-crumbs { flex: none; height: 26px; border-top: 1px solid var(--line); display: flex; align-items: center; gap: 2px; padding: 0 8px; overflow: hidden; font: 10.5px var(--mono); white-space: nowrap; }
#e-crumbs span { padding: 2px 5px; border-radius: 5px; color: var(--dim); cursor: pointer; }
#e-crumbs span:hover { background: var(--hover); color: var(--text); }
#e-crumbs span.last { color: var(--accent-ink); background: var(--accent-soft); }
#e-crumbs i { color: var(--faint); font-style: normal; }
#e-side { width: 330px; flex: none; border-left: 1px solid var(--line); overflow: auto; background: var(--bg2); padding-bottom: 20px; }
#e-side.narrow { width: 280px; }
.sec { border-bottom: 1px solid var(--line); padding: 10px 12px 12px; }
.sec > .lbl { display: flex; align-items: center; justify-content: space-between; margin-bottom: 9px; }
.sec > .lbl .acts { display: flex; gap: 2px; }
.sec > .lbl .acts button { font: 600 9.5px var(--mono); letter-spacing: .06em; padding: 3px 6px; border-radius: 5px; color: var(--dim); text-transform: uppercase; }
.sec > .lbl .acts button:hover, .sec > .lbl .acts button.on { background: var(--bg3); color: var(--text); }
.who { display: flex; align-items: flex-start; gap: 10px; }
.who .name { font: 600 13px/1.3 var(--mono); color: var(--s-tag); word-break: break-all; flex: 1; -webkit-user-select: text; }
.who .name .i { color: var(--amber); } .who .name .c { color: var(--s-attr); font-weight: 500; }
.who .dims { font: 500 10.5px var(--mono); color: var(--dim); margin-top: 3px; }
.acts2 { display: flex; gap: 2px; margin-top: 8px; }
.acts2 button { height: 24px; padding: 0 8px; border-radius: 6px; font-size: 11px; color: var(--dim); display: flex; align-items: center; gap: 5px; background: var(--bg); box-shadow: inset 0 0 0 .5px var(--line2); }
.acts2 button:hover { color: var(--text); }
.acts2 button svg { width: 12px; height: 12px; fill: none; stroke: currentColor; stroke-width: 1.7; stroke-linecap: round; stroke-linejoin: round; }
.acts2 button.danger:hover { color: var(--red); }

.bm { font: 10px/1 var(--mono); color: var(--dim); text-align: center; -webkit-user-select: text; }
.bm .ly { display: grid; grid-template-columns: 34px 1fr 34px; grid-template-rows: 18px 1fr 18px; align-items: center; border-radius: 9px; position: relative; }
.bm .ly > .t { grid-column: 2; grid-row: 1; } .bm .ly > .b { grid-column: 2; grid-row: 3; }
.bm .ly > .l { grid-column: 1; grid-row: 2; } .bm .ly > .r { grid-column: 3; grid-row: 2; }
.bm .ly > .in { grid-column: 2; grid-row: 2; }
.bm .ly > .nm { position: absolute; left: 7px; top: 5px; font-size: 8.5px; letter-spacing: .08em; text-transform: uppercase; opacity: .75; }
.bm .mg { background: var(--m); border: 1px dashed rgba(200,120,50,.55); }
.bm .bd { background: var(--b); border-radius: 7px; }
.bm .pd { background: var(--p); border-radius: 6px; }
.bm .ct { background: var(--c); border-radius: 5px; padding: 9px 4px; color: var(--text); font-weight: 600; font-size: 10.5px; white-space: nowrap; }
.bm .z { opacity: .45; }

.type { display: flex; gap: 12px; align-items: center; }
.type .aa { width: 54px; height: 54px; border-radius: 10px; display: grid; place-items: center; font-size: 26px; box-shadow: inset 0 0 0 .5px var(--line2); flex: none; overflow: hidden; }
.type .meta { flex: 1; min-width: 0; font: 11px/1.6 var(--mono); }
.type .meta .fam { font: 600 12px var(--ui); color: var(--text); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.badge { display: inline-flex; align-items: center; gap: 4px; height: 18px; padding: 0 6px; border-radius: 5px; font: 600 10px var(--mono); }
.badge.good { color: var(--green); background: color-mix(in srgb, var(--green) 13%, transparent); }
.badge.ok { color: var(--amber); background: color-mix(in srgb, var(--amber) 14%, transparent); }
.badge.bad { color: var(--red); background: color-mix(in srgb, var(--red) 12%, transparent); }

.kv { display: grid; grid-template-columns: minmax(90px, 40%) 1fr; column-gap: 10px; row-gap: 1px; font: 11px/19px var(--mono); }
.kv .k { color: var(--s-key); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.kv .v { color: var(--text); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; -webkit-user-select: text; cursor: text; }
.kv .grp { grid-column: 1 / -1; margin: 8px 0 3px; font: 600 9px var(--mono); letter-spacing: .1em; text-transform: uppercase; color: var(--faint); }
.kv .grp:first-child { margin-top: 0; }
.sw { display: inline-block; width: 10px; height: 10px; border-radius: 3px; vertical-align: -1px; margin-right: 5px; box-shadow: inset 0 0 0 .5px rgba(128,128,128,.6); }
.rule { margin-bottom: 9px; font: 11px/18px var(--mono); }
.rule .sel { color: var(--text); font-weight: 600; word-break: break-word; }
.rule .src { float: right; color: var(--faint); font-size: 10px; font-weight: 400; margin-left: 8px; }
.rule .media { color: var(--violet); font-size: 10px; }
.rule .d { padding-left: 14px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.rule .d .p { color: var(--s-key); }
.rule .d .imp { color: var(--red); }
textarea.inline { width: 100%; min-height: 54px; resize: vertical; border-radius: 8px; border: 0; outline: 0; padding: 7px 9px; background: var(--bg); box-shadow: inset 0 0 0 .5px var(--line2); font: 11px/17px var(--mono); color: var(--text); -webkit-user-select: text; }
textarea.inline:focus { box-shadow: inset 0 0 0 1px var(--accent); }
.filter-in { width: 100%; height: 24px; border: 0; outline: 0; border-radius: 6px; padding: 0 8px; margin-bottom: 8px; background: var(--bg); box-shadow: inset 0 0 0 .5px var(--line2); font: 11px var(--mono); }

/* ---- Network ---- */
#p-network .split { flex: 1; display: flex; min-height: 0; }
#n-main { flex: 1; min-width: 0; display: flex; flex-direction: column; }
#n-head, .nrw { display: grid; grid-template-columns: minmax(160px, 2.4fr) 62px 58px 68px 62px minmax(120px, 2fr); align-items: center; }
#n-head { height: 24px; flex: none; border-bottom: 1px solid var(--line); background: var(--bg2); }
#n-head > div { padding: 0 8px; font: 600 9.5px var(--mono); letter-spacing: .08em; text-transform: uppercase; color: var(--faint); white-space: nowrap; overflow: hidden; }
#n-head > div:not(:first-child), .nrw > div:not(:first-child) { border-left: 1px solid var(--line); }
#n-list { flex: 1; overflow: auto; position: relative; }
.nrw { height: 25px; border-bottom: 1px solid var(--line); font-size: 11.5px; content-visibility: auto; contain-intrinsic-size: auto 25px; }
.nrw:nth-child(even) { background: color-mix(in srgb, var(--bg2) 45%, transparent); }
.nrw:hover { background: var(--hover); }
.nrw.sel { background: var(--sel) !important; }
.nrw.fail .nm b, .nrw.fail .st { color: var(--red); }
.nrw > div { padding: 0 8px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; height: 100%; display: flex; align-items: center; gap: 6px; }
.nrw .nm b { font-weight: 500; overflow: hidden; text-overflow: ellipsis; }
.nrw .nm .h { color: var(--faint); font-size: 10.5px; overflow: hidden; text-overflow: ellipsis; }
.nrw .ty { width: 7px; height: 7px; border-radius: 2px; flex: none; }
.nrw .st, .nrw .sz, .nrw .tm { font: 11px var(--mono); justify-content: flex-end; }
.nrw .sz small { color: var(--faint); }
.nrw .tt { font: 10.5px var(--mono); color: var(--dim); }
.nrw .meth { font: 600 9.5px var(--mono); color: var(--violet); }
.wf { position: relative; height: 100%; padding: 0 !important; }
.wf .bar { position: absolute; top: 8px; height: 9px; border-radius: 3px; min-width: 2px; overflow: hidden; display: flex; }
.wf .bar i { display: block; height: 100%; }
.wf .bar i.w { opacity: .38; }
.marks { position: absolute; top: 0; bottom: 0; right: 0; pointer-events: none; }
.marks .mk { position: absolute; top: 0; bottom: 0; width: 1px; }
#n-foot { flex: none; height: 26px; border-top: 1px solid var(--line); display: flex; align-items: center; gap: 14px; padding: 0 10px; font: 10.5px var(--mono); color: var(--dim); white-space: nowrap; overflow: hidden; }
#n-foot b { color: var(--text); font-weight: 600; }
#n-foot .dcl b { color: var(--blue); } #n-foot .ld b { color: var(--red); }
#n-detail { width: 46%; min-width: 300px; max-width: 620px; flex: none; border-left: 1px solid var(--line); display: none; flex-direction: column; background: var(--bg); }
#n-detail.on { display: flex; animation: slide .24s var(--ease); }
@keyframes slide { from { opacity: 0; transform: translateX(10px); } to { opacity: 1; transform: none; } }
#n-detail .dh { flex: none; padding: 10px 12px 0; border-bottom: 1px solid var(--line); }
#n-detail .dh .u { font: 500 11.5px/1.4 var(--mono); word-break: break-all; -webkit-user-select: text; display: flex; gap: 8px; align-items: flex-start; }
#n-detail .dh .u .x { margin-left: auto; flex: none; }
#n-detail .dh .chips { margin: 8px -4px 0; }
#n-detail .dh .chip { border-radius: 6px 6px 0 0; height: 26px; }
#n-detail .dh .chip.on { box-shadow: none; background: var(--bg2); }
#n-body { flex: 1; overflow: auto; padding: 10px 12px 20px; background: var(--bg2); font: 11px/18px var(--mono); -webkit-user-select: text; }
.hgrp { margin-bottom: 14px; }
.hgrp .lbl { margin-bottom: 6px; display: block; }
.code { white-space: pre-wrap; word-break: break-all; }
.status-pill { display: inline-flex; align-items: center; gap: 5px; font: 600 10.5px var(--mono); padding: 1px 7px; border-radius: 5px; }
.tl { display: grid; grid-template-columns: 92px 1fr 64px; gap: 6px 10px; align-items: center; }
.tl .tb { height: 10px; position: relative; background: var(--bg3); border-radius: 3px; }
.tl .tb i { position: absolute; top: 0; bottom: 0; border-radius: 3px; min-width: 2px; }
.tl .ms { text-align: right; color: var(--dim); }
.jt { font: 11px/18px var(--mono); }
.jt .ob { margin-left: 4px; }
img.pv { max-width: 100%; max-height: 300px; border-radius: 8px; background: repeating-conic-gradient(var(--bg3) 0 25%, transparent 0 50%) 0 0/14px 14px; box-shadow: inset 0 0 0 .5px var(--line2); }

/* ---- Performance ---- */
#p-perf .scroll { flex: 1; overflow: auto; padding: 12px; }
.cards { display: grid; grid-template-columns: repeat(auto-fill, minmax(190px, 1fr)); gap: 10px; }
.card { border-radius: 12px; background: var(--bg2); box-shadow: inset 0 0 0 .5px var(--line2); padding: 11px 12px 10px; position: relative; overflow: hidden; min-height: 96px; }
.card .lbl { display: flex; justify-content: space-between; }
.card .big { font: 600 26px/1.1 var(--ui); letter-spacing: -.02em; margin-top: 8px; font-variant-numeric: tabular-nums; }
.card .big small { font: 500 11px var(--mono); color: var(--dim); letter-spacing: 0; margin-left: 3px; }
.card .note { font: 10.5px var(--mono); color: var(--dim); margin-top: 2px; }
.card canvas { position: absolute; left: 0; right: 0; bottom: 0; width: 100%; height: 38px; }
.card .meter { height: 4px; border-radius: 2px; background: var(--bg3); margin-top: 10px; overflow: hidden; }
.card .meter i { display: block; height: 100%; border-radius: 2px; transition: width .6s var(--ease); }
.grade { width: 7px; height: 7px; border-radius: 4px; display: inline-block; }
h3.sh { margin: 22px 2px 10px; display: flex; align-items: baseline; gap: 10px; }
h3.sh .dim { font: 400 11px var(--ui); letter-spacing: 0; text-transform: none; }
.loadline { position: relative; height: 74px; border-radius: 12px; background: var(--bg2); box-shadow: inset 0 0 0 .5px var(--line2); padding: 0 16px; }
.loadline .track { position: absolute; left: 16px; right: 16px; top: 38px; height: 2px; background: var(--line2); border-radius: 1px; }
.loadline .fill { position: absolute; left: 16px; top: 38px; height: 2px; border-radius: 1px; background: linear-gradient(90deg, var(--accent), var(--violet)); }
.loadline .dot { position: absolute; top: 35px; width: 8px; height: 8px; margin-left: -4px; border-radius: 4px; box-shadow: 0 0 0 3px var(--bg2); }
.loadline .tag { position: absolute; font: 600 9.5px/12px var(--mono); letter-spacing: .06em; white-space: nowrap; transform: translateX(-50%); text-align: center; }
.loadline .tag.up { top: 8px; } .loadline .tag.down { top: 47px; }
.loadline .tag.start { transform: none; text-align: left; } .loadline .tag.end { transform: translateX(-100%); text-align: right; }
.loadline .tag span { display: block; font-weight: 400; color: var(--dim); letter-spacing: 0; }
.loadline .tag.down span { display: inline; margin-left: 5px; }
.weight { display: flex; height: 10px; border-radius: 5px; overflow: hidden; background: var(--bg3); }
.weight i { display: block; height: 100%; transition: width .5s var(--ease); }
.legend { display: flex; flex-wrap: wrap; gap: 6px 16px; margin-top: 10px; font: 10.5px var(--mono); color: var(--dim); }
.legend span { display: flex; align-items: center; gap: 6px; }
.legend b { color: var(--text); font-weight: 600; }

/* ---- Storage ---- */
#p-storage .split { flex: 1; display: flex; min-height: 0; }
#s-nav { width: 180px; flex: none; border-right: 1px solid var(--line); padding: 8px 6px; background: var(--bg2); }
#s-nav button { width: 100%; height: 28px; border-radius: 7px; display: flex; align-items: center; gap: 8px; padding: 0 8px; color: var(--dim); font-size: 12px; }
#s-nav button:hover { background: var(--hover); color: var(--text); }
#s-nav button.on { background: var(--bg3); color: var(--text); box-shadow: inset 0 0 0 .5px var(--line2); }
#s-nav button .n { margin-left: auto; font: 10px var(--mono); color: var(--faint); }
#s-nav svg { width: 14px; height: 14px; fill: none; stroke: currentColor; stroke-width: 1.6; stroke-linecap: round; stroke-linejoin: round; }
#s-main { flex: 1; min-width: 0; display: flex; flex-direction: column; }
#s-table { flex: 1; overflow: auto; }
.srow { display: grid; grid-template-columns: minmax(120px, 32%) 1fr auto; align-items: center; min-height: 25px; border-bottom: 1px solid var(--line); font: 11px var(--mono); }
.srow > div { padding: 3px 10px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.srow .k { color: var(--s-key); }
.srow:hover { background: var(--hover); }
.srow.sel { background: var(--sel); }
.srow.head { position: sticky; top: 0; background: var(--bg2); z-index: 1; min-height: 24px; }
.srow.head > div { font: 600 9.5px var(--mono); letter-spacing: .08em; text-transform: uppercase; color: var(--faint); }
.flags { display: flex; gap: 3px; }
.flag { font: 600 9px var(--mono); padding: 1px 5px; border-radius: 4px; background: var(--bg3); color: var(--dim); }
#s-edit { flex: none; border-top: 1px solid var(--line); padding: 10px; display: none; gap: 8px; flex-direction: column; background: var(--bg2); max-height: 50%; }
#s-edit.on { display: flex; }
#s-edit .row { display: flex; gap: 8px; align-items: center; }
#s-edit input { flex: 1; height: 26px; border: 0; outline: 0; border-radius: 7px; padding: 0 9px; background: var(--bg); box-shadow: inset 0 0 0 .5px var(--line2); font: 11px var(--mono); -webkit-user-select: text; }
#s-edit textarea { flex: 1; min-height: 70px; }
.btn { height: 26px; padding: 0 12px; border-radius: 7px; font-size: 11.5px; font-weight: 500; background: var(--bg); box-shadow: inset 0 0 0 .5px var(--line2); color: var(--text); white-space: nowrap; }
.btn:hover { background: var(--bg3); }
.btn.primary { background: var(--accent); color: #fff; box-shadow: none; }
.btn.primary:hover { filter: brightness(1.06); }
.btn.danger { color: var(--red); }

/* Unavailable page */
#off { position: absolute; inset: 38px 0 0; background: var(--bg); display: none; z-index: 10; }
#off.on { display: block; }
.toast { position: fixed; left: 50%; bottom: 14px; transform: translate(-50%, 10px); opacity: 0; padding: 6px 12px; border-radius: 9px; background: var(--text); color: var(--bg); font-size: 11.5px; font-weight: 500; transition: opacity .2s, transform .25s var(--ease); pointer-events: none; z-index: 20; }
.toast.on { opacity: 1; transform: translate(-50%, 0); }
@media (max-width: 760px) {
  #e-side { width: 240px; }
  #where, .hide-narrow { display: none; }
  #tabs button { padding: 0 8px; }
  #n-head, .nrw { grid-template-columns: minmax(140px, 2fr) 52px 52px 60px minmax(80px, 1fr); }
  #n-head > .c-tm, .nrw > .tm { display: none; }
}
@media (max-width: 540px) {
  #tabs .lt { display: none; }
  #tabs .ti { display: block; }
  #tabs button { padding: 0 8px; gap: 4px; }
  #tabs .pip { min-width: 13px; height: 13px; line-height: 13px; font-size: 9px; }
  #p-elements .split { flex-direction: column; }
  #e-side { width: auto; height: 48%; flex: none; border-left: 0; border-top: 1px solid var(--line); }
  .search { width: 130px; } .search:focus-within { width: 160px; }
}
</style>
</head>
<body>
<div id="app">
  <header id="bar">
    <button class="ib" id="b-pick" title="Select an element in the page (⇧⌘C)"><svg viewBox="0 0 24 24"><path d="M5 9V5h4M19 9V5h-4M5 15v4h4"/><path d="M12.5 12.5l7 2.6-3 1.2-1.3 3z"/></svg></button>
    <button class="ib" id="b-device" title="Device mode (⇧⌥⌘M)"><svg viewBox="0 0 24 24"><rect x="6.5" y="3" width="11" height="18" rx="2.5"/><path d="M10.5 6h3"/></svg></button>
    <div class="sep"></div>
    <nav id="tabs">
      <div id="ind"></div>
      <button data-tab="console" title="Console"><svg class="ti" viewBox="0 0 24 24"><path d="M5 8l4 4-4 4M11 16h8"/></svg><span class="lt">Console</span><span class="pip" id="pip-err"></span><span class="pip warn" id="pip-warn"></span></button>
      <button data-tab="elements" title="Elements"><svg class="ti" viewBox="0 0 24 24"><path d="M8.5 7L3.5 12l5 5M15.5 7l5 5-5 5"/></svg><span class="lt">Elements</span></button>
      <button data-tab="network" title="Network"><svg class="ti" viewBox="0 0 24 24"><path d="M8 19V5M4.5 8.5L8 5l3.5 3.5M16 5v14M12.5 15.5L16 19l3.5-3.5"/></svg><span class="lt">Network</span></button>
      <button data-tab="perf" title="Performance"><svg class="ti" viewBox="0 0 24 24"><path d="M3 12h4l2.5-6 5 12 2.5-6h4"/></svg><span class="lt">Performance</span></button>
      <button data-tab="storage" title="Storage"><svg class="ti" viewBox="0 0 24 24"><ellipse cx="12" cy="6.5" rx="7" ry="2.5"/><path d="M5 6.5v11c0 1.4 3.1 2.5 7 2.5s7-1.1 7-2.5v-11M5 12c0 1.4 3.1 2.5 7 2.5s7-1.1 7-2.5"/></svg><span class="lt">Storage</span></button>
    </nav>
    <div class="grow"></div>
    <div id="where" class="hide-narrow"></div>
    <button class="ib" id="b-reload" title="Reload page (⌘R)"><svg viewBox="0 0 24 24"><path d="M19.5 12A7.5 7.5 0 1 1 17.3 6.7"/><path d="M19.5 3.5v4h-4"/></svg></button>
    <button class="ib" id="b-dock" title="Dock to the right"><svg viewBox="0 0 24 24"><rect x="3.5" y="5" width="17" height="14" rx="2.5"/><path id="dock-line" d="M3.5 14h17"/></svg></button>
    <button class="ib" id="b-close" title="Close Inspect (⌥⌘I)"><svg viewBox="0 0 24 24"><path d="M7 7l10 10M17 7L7 17"/></svg></button>
  </header>
  <main>
    <section class="panel" id="p-console">
      <div class="sub">
        <label class="search"><svg viewBox="0 0 24 24"><circle cx="10.5" cy="10.5" r="6"/><path d="M15 15l5 5"/></svg><input id="c-q" placeholder="Filter" spellcheck="false"></label>
        <div class="chips" id="c-levels">
          <button class="chip on" data-l="all">All</button>
          <button class="chip" data-l="error"><span class="dot" style="background:var(--red)"></span>Errors<span class="n" id="n-error"></span></button>
          <button class="chip" data-l="warn"><span class="dot" style="background:var(--amber)"></span>Warnings<span class="n" id="n-warn"></span></button>
          <button class="chip" data-l="info"><span class="dot" style="background:var(--blue)"></span>Info</button>
          <button class="chip" data-l="debug"><span class="dot" style="background:var(--faint)"></span>Verbose</button>
        </div>
        <div class="grow" style="flex:1"></div>
        <button class="toggle" id="c-preserve"><i></i>Preserve log</button>
        <button class="ib" id="c-clear" title="Clear console (⌃L)"><svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="7.5"/><path d="M6.7 17.3L17.3 6.7"/></svg></button>
      </div>
      <div id="c-list"></div>
      <div id="c-prompt"><div class="g">›</div><textarea id="c-input" rows="1" spellcheck="false" autocomplete="off" placeholder="Run JavaScript on the page.  $0 is the selected element"></textarea><div id="c-ac"></div></div>
    </section>

    <section class="panel" id="p-elements">
      <div class="split">
        <div id="e-left">
          <div id="e-tree" tabindex="0"></div>
          <div id="e-crumbs"></div>
        </div>
        <aside id="e-side"></aside>
      </div>
    </section>

    <section class="panel" id="p-network">
      <div class="sub">
        <label class="search"><svg viewBox="0 0 24 24"><circle cx="10.5" cy="10.5" r="6"/><path d="M15 15l5 5"/></svg><input id="n-q" placeholder="Filter URLs" spellcheck="false"></label>
        <div class="chips" id="n-types"></div>
        <div style="flex:1"></div>
        <button class="toggle" id="n-preserve"><i></i>Preserve log</button>
        <button class="ib" id="n-clear" title="Clear requests"><svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="7.5"/><path d="M6.7 17.3L17.3 6.7"/></svg></button>
      </div>
      <div class="split">
        <div id="n-main">
          <div id="n-head"><div>Name</div><div>Status</div><div>Type</div><div>Size</div><div class="c-tm">Time</div><div>Waterfall</div></div>
          <div id="n-list"></div>
          <div id="n-foot"></div>
        </div>
        <div id="n-detail"></div>
      </div>
    </section>

    <section class="panel" id="p-perf"><div class="scroll" id="perf"></div></section>

    <section class="panel" id="p-storage">
      <div class="split">
        <nav id="s-nav">
          <button data-s="local"><svg viewBox="0 0 24 24"><ellipse cx="12" cy="6.5" rx="7" ry="2.5"/><path d="M5 6.5v11c0 1.4 3.1 2.5 7 2.5s7-1.1 7-2.5v-11M5 12c0 1.4 3.1 2.5 7 2.5s7-1.1 7-2.5"/></svg>Local Storage<span class="n" id="sn-local"></span></button>
          <button data-s="session"><svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8"/><path d="M12 7.5V12l3 2"/></svg>Session Storage<span class="n" id="sn-session"></span></button>
          <button data-s="cookies"><svg viewBox="0 0 24 24"><path d="M12 3.5a8.5 8.5 0 1 0 8.5 8.6 3 3 0 0 1-3.4-3 3 3 0 0 1-3-3.4 2.4 2.4 0 0 1-2.1-2.2z"/><circle cx="9" cy="10" r=".6"/><circle cx="14" cy="15" r=".6"/><circle cx="9" cy="15.5" r=".6"/></svg>Cookies<span class="n" id="sn-cookies"></span></button>
        </nav>
        <div id="s-main">
          <div class="sub">
            <label class="search"><svg viewBox="0 0 24 24"><circle cx="10.5" cy="10.5" r="6"/><path d="M15 15l5 5"/></svg><input id="s-q" placeholder="Filter keys" spellcheck="false"></label>
            <div style="flex:1"></div>
            <button class="btn" id="s-add">Add Item</button>
            <button class="btn danger" id="s-clearall">Clear All</button>
            <button class="ib" id="s-refresh" title="Refresh"><svg viewBox="0 0 24 24"><path d="M19.5 12A7.5 7.5 0 1 1 17.3 6.7"/><path d="M19.5 3.5v4h-4"/></svg></button>
          </div>
          <div id="s-table"></div>
          <div id="s-edit"></div>
        </div>
      </div>
    </section>
  </main>
  <div id="off"><div class="empty"><div><div class="dots"></div><b>Nothing to inspect here</b>Open a web page in this tab to see its console, elements and requests.</div></div></div>
</div>
<div class="toast" id="toast"></div>
<script>
'use strict';
// ---------------------------------------------------------------------------------------------
// Plumbing
// ---------------------------------------------------------------------------------------------
const $ = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => [...r.querySelectorAll(s)];
const h = (tag, props, ...kids) => {
  const el = document.createElement(tag);
  if (props) for (const k in props) {
    const v = props[k];
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k === 'text') el.textContent = v;
    else if (k === 'html') el.innerHTML = v;
    else if (k === 'style') el.style.cssText = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat()) if (c != null && c !== false) el.append(c.nodeType ? c : String(c));
  return el;
};
const native = (cmd, args = {}) => {
  try { return window.webkit.messageHandlers.peek.postMessage({ cmd, ...args }); } catch (e) { return Promise.resolve(null); }
};
const page = (fn, ...args) => native('call', { fn, args }).catch(() => null);
const debounce = (fn, ms) => { let t; return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); }; };
const raf = (fn) => { let q = false; return () => { if (q) return; q = true; requestAnimationFrame(() => { q = false; fn(); }); }; };
const fmtBytes = (b) => b == null ? '—' : b < 1024 ? b + ' B' : b < 1048576 ? (b / 1024).toFixed(b < 10240 ? 1 : 0) + ' kB' : (b / 1048576).toFixed(b < 10485760 ? 2 : 1) + ' MB';
const fmtMs = (ms) => ms == null || isNaN(ms) ? '—' : ms < 1 ? ms.toFixed(2) + ' ms' : ms < 1000 ? Math.round(ms) + ' ms' : (ms / 1000).toFixed(ms < 10000 ? 2 : 1) + ' s';
const shortURL = (u) => { try { const x = new URL(u); const f = x.pathname.split('/').filter(Boolean).pop(); return { file: decodeURIComponent(f || x.host) + (x.search.length > 1 ? x.search.slice(0, 40) : ''), host: x.host, path: x.pathname }; } catch (e) { return { file: u.slice(0, 80), host: '', path: '' }; } };
const where = (u) => { try { const x = new URL(u); return x.host + (x.pathname.length > 1 ? x.pathname : ''); } catch (e) { return u; } };
let toastTimer;
const toast = (t) => { const el = $('#toast'); el.textContent = t; el.classList.add('on'); clearTimeout(toastTimer); toastTimer = setTimeout(() => el.classList.remove('on'), 1600); };
const copy = (t) => { native('copy', { text: String(t) }); toast('Copied'); };

const ICON = {
  error: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8.5"/><path d="M9 9l6 6M15 9l-6 6"/></svg>',
  warn: '<svg viewBox="0 0 24 24"><path d="M12 4l9 15.5H3z"/><path d="M12 10v4M12 16.8v.2"/></svg>',
  info: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="8.5"/><path d="M12 11v5M12 8v.2"/></svg>',
  echo: '<svg viewBox="0 0 24 24"><path d="M9 6l6 6-6 6"/></svg>',
  result: '<svg viewBox="0 0 24 24"><path d="M15 6l-6 6 6 6"/></svg>',
  nav: '<svg viewBox="0 0 24 24"><path d="M5 12h12M13 7l5 5-5 5"/></svg>',
  copy: '<svg viewBox="0 0 24 24"><rect x="8" y="8" width="11" height="11" rx="2"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"/></svg>',
  scroll: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="3"/><path d="M12 3v4M12 17v4M3 12h4M17 12h4"/></svg>',
  trash: '<svg viewBox="0 0 24 24"><path d="M4.5 7h15M9.5 7V4.5h5V7M6.5 7l1 12.5h9l1-12.5"/></svg>',
  code: '<svg viewBox="0 0 24 24"><path d="M8.5 7L3.5 12l5 5M15.5 7l5 5-5 5"/></svg>',
};

const S = { tab: 'console', url: '', attached: false, live: false, errors: 0, warns: 0 };

// ---------------------------------------------------------------------------------------------
// Tabs
// ---------------------------------------------------------------------------------------------
const panels = {};
const show = (name) => {
  if (!panels[name]) return;
  const prev = S.tab;
  S.tab = name;
  $$('#tabs button').forEach(b => b.classList.toggle('on', b.dataset.tab === name));
  $$('.panel').forEach(p => p.classList.toggle('on', p.id === 'p-' + name));
  moveIndicator();
  if (prev !== name) panels[prev] && panels[prev].hide && panels[prev].hide();
  panels[name].show && panels[name].show();
  native('tab', { tab: name });
};
const moveIndicator = () => {
  const b = $(`#tabs button[data-tab="${S.tab}"]`), ind = $('#ind');
  if (!b) return;
  ind.style.width = b.offsetWidth + 'px';
  ind.style.transform = `translateX(${b.offsetLeft}px)`;
};
$$('#tabs button').forEach(b => b.addEventListener('click', () => show(b.dataset.tab)));
new ResizeObserver(moveIndicator).observe($('#tabs'));

// ---------------------------------------------------------------------------------------------
// Values
// ---------------------------------------------------------------------------------------------
const esc = (s) => String(s).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const quote = (s, max = 200) => '"' + (s.length > max ? s.slice(0, max) + '…' : s) + '"';
const inline = (v) => {
  if (!v) return h('span', { class: 'v-null' }, 'undefined');
  switch (v.t) {
    case 'string': return h('span', { class: 'v-str' }, quote(v.v, 60));
    case 'number': case 'boolean': case 'bigint': return h('span', { class: 'v-num' }, v.v);
    case 'null': case 'undefined': return h('span', { class: 'v-null' }, v.t);
    case 'symbol': return h('span', { class: 'v-sym' }, v.v);
    case 'function': return h('span', { class: 'v-fn' }, 'ƒ');
    case 'array': return h('span', null, v.cls && v.cls !== 'Array' ? v.cls : 'Array', h('span', { class: 'v-punc' }, `(${v.len})`));
    case 'map': case 'set': return h('span', null, `${v.cls}(${v.len})`);
    case 'object': return h('span', null, v.cls === 'Object' ? '{…}' : v.cls);
    case 'node': return nodeChip(v);
    case 'error': return h('span', { class: 'v-err' }, v.name);
    case 'date': case 'regexp': return h('span', { class: 'v-str' }, v.v);
    case 'getter': return h('span', { class: 'getter' }, '(…)');
    default: return h('span', null, String(v.v));
  }
};
const summary = (v) => {
  const frag = h('span');
  const sep = () => frag.append(h('span', { class: 'v-punc' }, ', '));
  if (v.t === 'array') {
    if (v.cls && v.cls !== 'Array') frag.append(h('span', { class: 'v-cls' }, v.cls + ' '));
    frag.append(h('span', { class: 'v-punc' }, `(${v.len}) [`));
    (v.items || []).slice(0, 8).forEach((x, i) => { if (i) sep(); frag.append(inline(x)); });
    if (v.len > 8 || !v.items && v.len) frag.append(h('span', { class: 'v-punc' }, v.items ? ', …' : '…'));
    frag.append(h('span', { class: 'v-punc' }, ']'));
  } else if (v.t === 'map' || v.t === 'set') {
    frag.append(h('span', { class: 'v-cls' }, `${v.cls}(${v.len}) `), h('span', { class: 'v-punc' }, '{'));
    (v.items || []).slice(0, 5).forEach((x, i) => { if (i) sep(); if (v.t === 'map') frag.append(inline(x.k), h('span', { class: 'v-punc' }, ' => '), inline(x.v)); else frag.append(inline(x)); });
    if (v.len > 5) frag.append(h('span', { class: 'v-punc' }, ', …'));
    frag.append(h('span', { class: 'v-punc' }, '}'));
  } else {
    if (v.cls && v.cls !== 'Object') frag.append(h('span', { class: 'v-cls' }, v.cls + ' '));
    frag.append(h('span', { class: 'v-punc' }, '{'));
    const props = v.props || [];
    props.slice(0, 6).forEach((p, i) => { if (i) sep(); frag.append(h('span', { class: 'v-key' }, p.k), h('span', { class: 'v-punc' }, ': '), inline(p.v)); });
    if (props.length > 6 || v.more || !v.props) frag.append(h('span', { class: 'v-punc' }, props.length ? ', …' : '…'));
    frag.append(h('span', { class: 'v-punc' }, '}'));
  }
  return frag;
};
const nodeChip = (v) => {
  if (v.text != null) return h('span', { class: 'v-str' }, quote(v.text, 60));
  const el = h('span', { class: 'nodechip', title: 'Reveal in Elements' }, v.tag || '');
  if (v.id) el.append(h('span', { class: 'a' }, '#' + v.id));
  (v.cls || []).forEach(c => el.append(h('span', { class: 'a' }, '.' + c)));
  el.addEventListener('mouseenter', () => page('highlight', v.node));
  el.addEventListener('mouseleave', () => page('unhighlight'));
  el.addEventListener('click', (e) => { e.stopPropagation(); page('unhighlight'); show('elements'); E.reveal(v.node); });
  return el;
};
const render = (v, top) => {
  if (!v) return h('span', { class: 'v-null' }, 'undefined');
  switch (v.t) {
    case 'string': return top ? h('span', null, v.v) : h('span', { class: 'v-str' }, quote(v.v, 2000));
    case 'error': {
      const el = h('span', { class: 'obj' });
      const head = h('span', { class: 'oh' }, h('i', { class: 'tw' }), h('span', { class: 'v-err' }, `${v.name}: ${v.v}`));
      el.append(head);
      const stack = (v.stack || '').split('\n').filter(Boolean).map(l => l.trim());
      if (stack.length) {
        el.append(h('div', { class: 'ob stack' }, stack.join('\n')));
        head.addEventListener('click', (e) => { e.stopPropagation(); el.classList.toggle('open'); });
        if (top) el.classList.add('open');
      } else head.firstChild.remove();
      return el;
    }
    case 'function': {
      const el = h('span', { class: 'v-fn', title: v.src || '' }, `${v.cls ? 'class' : (v.async ? 'async ƒ' : 'ƒ')} ${v.name || ''}${v.cls ? '' : '()'}`);
      return el;
    }
    case 'array': case 'object': case 'map': case 'set': return objectView(v);
    default: return inline(v);
  }
};
const objectView = (v) => {
  const wrap = h('span', { class: 'obj' });
  const head = h('span', { class: 'oh' }, h('i', { class: 'tw' }), summary(v));
  wrap.append(head);
  let body;
  head.addEventListener('click', async (e) => {
    e.stopPropagation();
    wrap.classList.toggle('open');
    if (body) return;
    body = h('div', { class: 'ob' }, h('div', { class: 'faint' }, 'Loading…'));
    wrap.append(body);
    const props = await page('props', v.id);
    body.textContent = '';
    if (!props) { body.append(h('div', { class: 'faint' }, 'This value is no longer available.')); return; }
    if (!props.length) body.append(h('div', { class: 'faint' }, 'No properties'));
    for (const p of props) body.append(propRow(p));
  });
  return wrap;
};
const propRow = (p) => {
  const row = h('div', { class: 'prop' }, h('span', { class: 'v-key k' + (p.e === false ? ' ne' : '') }, p.k), h('span', { class: 'v-punc' }, ': '));
  if (p.v && p.v.t === 'getter' && p.v.id) {
    const g = h('span', { class: 'getter', title: 'Run the getter' }, '(…)');
    g.addEventListener('click', async (e) => { e.stopPropagation(); const r = await page('getter', p.v.id); g.replaceWith(render(r, false)); });
    row.append(g);
  } else row.append(render(p.v, false));
  if (p.v2) row.append(h('span', { class: 'v-punc' }, ' → '), render(p.v2, false));
  if (['object', 'array', 'map', 'set', 'error'].includes(p.v && p.v.t)) row.style.whiteSpace = 'normal';
  return row;
};
const safeCSS = (css) => String(css).split(';').filter(d => !/url\(|position|expression|@import|behavior|z-index/i.test(d)).join(';');
const formatArgs = (args) => {
  const out = h('span');
  let i = 0;
  if (args[0] && args[0].t === 'string' && /%[sdifoOc]/.test(args[0].v)) {
    const fmt = args[0].v; i = 1;
    let span = h('span'); out.append(span);
    const re = /%([sdifoOc%])/g; let last = 0, m;
    while ((m = re.exec(fmt))) {
      span.append(fmt.slice(last, m.index)); last = re.lastIndex;
      const c = m[1];
      if (c === '%') { span.append('%'); continue; }
      if (c === 'c') { const style = i < args.length ? (args[i++].v || '') : ''; span = h('span', { style: safeCSS(style) }); out.append(span); continue; }
      if (i >= args.length) { span.append(m[0]); continue; }
      const a = args[i++];
      if (c === 's') span.append(a.t === 'string' ? a.v : render(a, false));
      else if (c === 'd' || c === 'i') span.append(h('span', { class: 'v-num' }, String(parseInt(a.v, 10))));
      else if (c === 'f') span.append(h('span', { class: 'v-num' }, String(parseFloat(a.v))));
      else span.append(render(a, false));
    }
    span.append(fmt.slice(last));
  }
  for (; i < args.length; i++) { if (out.childNodes.length) out.append(' '); out.append(render(args[i], true)); }
  return out;
};
const tableView = (v) => {
  const rows = v.t === 'array' ? (v.items || []).map((x, i) => [String(i), x]) : (v.props || []).map(p => [p.k, p.v]);
  const cols = [];
  for (const [, x] of rows) for (const p of (x && x.props) || []) if (!cols.includes(p.k) && cols.length < 12) cols.push(p.k);
  const valueCol = rows.some(([, x]) => !x || !x.props);
  const t = h('table', { class: 'ct' }, h('tr', null, h('th', null, '(index)'), cols.map(c => h('th', null, c)), valueCol ? h('th', null, 'Value') : null));
  for (const [k, x] of rows) {
    const map = new Map(((x && x.props) || []).map(p => [p.k, p.v]));
    t.append(h('tr', null, h('td', null, k), cols.map(c => h('td', null, map.has(c) ? inline(map.get(c)) : '')), valueCol ? h('td', null, x && x.props ? '' : inline(x)) : null));
  }
  return t;
};

// ---------------------------------------------------------------------------------------------
// Console
// ---------------------------------------------------------------------------------------------
const C = {
  list: $('#c-list'), input: $('#c-input'), ac: $('#c-ac'), level: 'all', q: '', last: null, count: 0, preserve: false,
  history: [], hi: -1, draft: '', counts: { error: 0, warn: 0 },
  stick() { const l = this.list; return l.scrollHeight - l.scrollTop - l.clientHeight < 40; },
  add(row, level, text) {
    row.dataset.level = level;
    row._text = text || '';
    this.apply(row);
    const stick = this.stick();
    this.list.append(row);
    this.count++;
    if (this.count > 2500) { this.list.firstElementChild && this.list.firstElementChild.remove(); this.count--; }
    if (stick) this.scrollDown();
  },
  scrollDown: raf(() => { C.list.scrollTop = C.list.scrollHeight; }),
  apply(row) {
    const lv = row.dataset.level;
    let ok = this.level === 'all' || lv === this.level || (this.level === 'info' && lv === 'log') || ['echo', 'result', 'nav', 'hint'].includes(lv);
    if (ok && this.q) ok = (row._text || row.textContent).toLowerCase().includes(this.q);
    row.classList.toggle('hidden', !ok);
  },
  refilter() { for (const r of this.list.children) this.apply(r); },
  entry(e) {
    if (e.level === 'groupEnd') { this.last = null; return; }
    const level = e.level === 'warn' ? 'warn' : e.level === 'error' ? 'error' : e.level === 'info' ? 'info' : e.level === 'debug' ? 'debug' : 'log';
    const key = JSON.stringify([e.level, e.args, e.src && e.src.line, e.depth]);
    if (this.last && this.last.key === key && this.last.row.isConnected) {
      const r = this.last;
      r.n++;
      (r.cnt || (r.cnt = r.row.insertBefore(h('span', { class: 'cnt' }), r.row.querySelector('.src')))).textContent = r.n;
      this.bump(level);
      return;
    }
    const msg = h('div', { class: 'm' });
    if (e.level === 'table' && e.args[0] && (e.args[0].items || e.args[0].props)) msg.append(tableView(e.args[0]));
    else msg.append(formatArgs(e.args || []));
    if (e.stack) msg.append(h('div', { class: 'stack' }, e.stack.split('\n').map(s => s.trim()).filter(Boolean).join('\n')));
    if (e.depth) msg.style.paddingLeft = (e.depth * 14) + 'px';
    const row = h('div', { class: 'cr ' + level + (e.level.startsWith('group') ? ' group' : '') },
      h('span', { class: 'g', html: ICON[level] || (e.level.startsWith('group') ? ICON.echo : '') }), msg);
    if (e.src && e.src.url) {
      const name = shortURL(e.src.url).file + ':' + e.src.line;
      row.append(h('span', { class: 'src', title: e.src.url + ':' + e.src.line + ':' + e.src.col, onclick: () => native('open', { url: e.src.url }) }, name));
    }
    this.last = { key, row, n: 1 };
    this.add(row, level, msg.textContent);
    this.bump(level);
  },
  bump(level) {
    if (level !== 'error' && level !== 'warn') return;
    this.counts[level]++;
    this.badges();
  },
  badges() {
    const e = this.counts.error, w = this.counts.warn;
    $('#n-error').textContent = e || ''; $('#n-warn').textContent = w || '';
    const pe = $('#pip-err'), pw = $('#pip-warn');
    pe.textContent = e > 99 ? '99+' : e; pe.classList.toggle('show', e > 0);
    pw.textContent = w > 99 ? '99+' : w; pw.classList.toggle('show', w > 0 && e === 0);
    native('badge', { errors: e, warnings: w });
    requestAnimationFrame(moveIndicator);
  },
  line(level, content, extra) {
    this.last = null;
    const row = h('div', { class: 'cr ' + level }, h('span', { class: 'g', html: ICON[level] || '' }), h('div', { class: 'm' }, content));
    if (extra) row.append(extra);
    this.add(row, level, row.textContent);
    return row;
  },
  clear(keepCounts) {
    this.list.textContent = ''; this.count = 0; this.last = null;
    if (!keepCounts) { this.counts = { error: 0, warn: 0 }; this.badges(); }
  },
  navigated(url) {
    if (this.preserve) this.line('nav', h('span', null, 'Navigated to ', h('a', null, url)));
    else { this.clear(); }
  },
  async run(code) {
    if (!code.trim()) return;
    this.history = this.history.filter(x => x !== code); this.history.push(code);
    if (this.history.length > 200) this.history.shift();
    this.hi = -1; native('history', { code });
    this.line('echo', h('span', { class: 'sel-text' }, code));
    this.scrollDown();
    const r = await native('eval', { code });
    if (!r) { this.line('error', 'Couldn’t run that on this page.'); return; }
    if (r.syntax) { this.line('error', h('span', { class: 'v-err' }, 'SyntaxError: ' + r.syntax)); return; }
    if (r.thrown) { const row = this.line('error', render(r.v, true)); row.querySelector('.m').prepend('Uncaught '); this.bump('error'); return; }
    this.line('result', render(r, false));
    this.scrollDown();
  },
};
const growInput = () => { C.input.style.height = '18px'; C.input.style.height = Math.min(C.input.scrollHeight, innerHeight * .4) + 'px'; };
C.input.addEventListener('input', () => { growInput(); complete(); });
C.input.addEventListener('keydown', (e) => {
  if (AC.items.length && C.ac.classList.contains('show')) {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); AC.move(e.key === 'ArrowDown' ? 1 : -1); return; }
    if (e.key === 'Tab' || (e.key === 'ArrowRight' && C.input.selectionStart === C.input.value.length)) { e.preventDefault(); AC.accept(); return; }
    if (e.key === 'Escape') { AC.hide(); e.preventDefault(); return; }
  }
  if (e.key === 'Enter' && !e.shiftKey) {
    e.preventDefault();
    const code = C.input.value; C.input.value = ''; growInput(); AC.hide();
    C.run(code);
  } else if (e.key === 'ArrowUp' && !C.input.value.slice(0, C.input.selectionStart).includes('\n')) {
    if (!C.history.length) return;
    e.preventDefault();
    if (C.hi === -1) { C.draft = C.input.value; C.hi = C.history.length; }
    C.hi = Math.max(0, C.hi - 1); C.input.value = C.history[C.hi]; growInput();
  } else if (e.key === 'ArrowDown' && C.hi !== -1 && !C.input.value.slice(C.input.selectionEnd).includes('\n')) {
    e.preventDefault();
    C.hi++;
    if (C.hi >= C.history.length) { C.hi = -1; C.input.value = C.draft; } else C.input.value = C.history[C.hi];
    growInput();
  } else if (e.key === 'l' && e.ctrlKey) { e.preventDefault(); C.clear(); }
});
const AC = {
  items: [], i: 0, token: '',
  show(items, token) {
    this.items = items; this.i = 0; this.token = token;
    const partial = token.split('.').pop();
    C.ac.textContent = '';
    items.forEach((it, i) => C.ac.append(h('div', { class: i === 0 ? 'on' : '', onmousedown: (e) => { e.preventDefault(); this.i = i; this.accept(); } }, h('b', null, partial), it.slice(partial.length))));
    C.ac.classList.toggle('show', items.length > 0);
  },
  hide() { this.items = []; C.ac.classList.remove('show'); },
  move(d) { this.i = (this.i + d + this.items.length) % this.items.length; [...C.ac.children].forEach((c, i) => c.classList.toggle('on', i === this.i)); C.ac.children[this.i].scrollIntoView({ block: 'nearest' }); },
  accept() {
    const it = this.items[this.i]; if (!it) return;
    const partial = this.token.split('.').pop();
    const pos = C.input.selectionStart;
    C.input.setRangeText(it.slice(partial.length), pos, pos, 'end');
    this.hide();
  },
};
const complete = debounce(async () => {
  const before = C.input.value.slice(0, C.input.selectionStart);
  const m = before.match(/[\w$.]+$/);
  if (!m || /^\d/.test(m[0]) || C.input.selectionStart !== C.input.selectionEnd) { AC.hide(); return; }
  const token = m[0];
  const partial = token.split('.').pop();
  if (!partial && !token.endsWith('.')) { AC.hide(); return; }
  const items = (await page('complete', token)) || [];
  const now = C.input.value.slice(0, C.input.selectionStart).match(/[\w$.]+$/);
  if (!now || now[0] !== token) return;
  const filtered = items.filter(x => x !== partial);
  if (filtered.length) AC.show(filtered, token); else AC.hide();
}, 60);
C.input.addEventListener('blur', () => setTimeout(() => AC.hide(), 100));
$('#c-q').addEventListener('input', debounce((e) => { C.q = e.target.value.toLowerCase(); C.refilter(); }, 80));
$$('#c-levels .chip').forEach(b => b.addEventListener('click', () => {
  C.level = b.dataset.l; $$('#c-levels .chip').forEach(x => x.classList.toggle('on', x === b)); C.refilter();
}));
$('#c-clear').addEventListener('click', () => C.clear());
$('#c-preserve').addEventListener('click', (e) => { C.preserve = !C.preserve; e.currentTarget.classList.toggle('on', C.preserve); });
panels.console = { show() { setTimeout(() => C.input.focus(), 30); } };
C.list.addEventListener('mousedown', (e) => { if (e.target === C.list) setTimeout(() => C.input.focus(), 0); });

// ---------------------------------------------------------------------------------------------
// Elements
// ---------------------------------------------------------------------------------------------
const E = {
  tree: $('#e-tree'), side: $('#e-side'), crumbs: $('#e-crumbs'), nodes: new Map(), sel: 0, loaded: false, stale: true,
  hoverId: 0, allStyles: false, styleQ: '',
  async load() {
    this.loaded = true; this.stale = false;
    const r = await page('root');
    this.tree.textContent = ''; this.nodes.clear();
    if (!r) return;
    for (const d of r.children) this.tree.append(this.make(d, 0));
    const html = r.children.find(d => d.tag === 'html');
    if (html) {
      await this.expand(html.id);
      const kids = this.nodes.get(html.id).children || [];
      const body = kids.find(d => d.tag === 'body');
      if (body) await this.expand(body.id);
      if (!this.sel) this.select(body ? body.id : html.id, false);
      else if (this.nodes.has(this.sel)) this.select(this.sel, false);
    }
  },
  make(d, depth) {
    const wrap = h('div', { class: 'n' });
    const row = h('div', { class: 'nr', style: `--d:${depth}` });
    const rec = { d, wrap, row, depth, open: false, kids: null, children: null, close: null };
    this.nodes.set(d.id, rec);
    this.paint(rec);
    wrap.append(row);
    row.addEventListener('click', (e) => {
      if (e.target.classList.contains('tw') || e.target.classList.contains('ell')) { this.toggle(d.id); return; }
      this.select(d.id, true);
    });
    row.addEventListener('dblclick', (e) => this.edit(e, rec));
    row.addEventListener('mouseenter', () => { this.hoverId = d.id; this.hl(); });
    return wrap;
  },
  hl: debounce(() => { if (E.hoverId) page('highlight', E.hoverId); }, 16),
  paint(rec) {
    const d = rec.d, row = rec.row;
    row.textContent = '';
    const tw = h('i', { class: 'tw' + (d.count > 0 ? '' : ' none') });
    row.append(tw);
    if (d.type === 1) {
      row.append(h('span', { class: 't-p' }, '<'), h('span', { class: 't-tag' }, d.tag));
      for (const [k, v] of d.attrs) {
        const an = h('span', { class: 't-an', 'data-attr': k }, k);
        row.append(' ', an);
        if (v !== '') row.append(h('span', { class: 't-p' }, '="'), h('span', { class: 't-av', 'data-attr': k }, v.length > 120 ? v.slice(0, 120) + '…' : v), h('span', { class: 't-p' }, '"'));
      }
      row.append(h('span', { class: 't-p' }, '>'));
      if (d.inline != null) row.append(h('span', { class: 't-txt', 'data-text': '1' }, d.inline), h('span', { class: 't-p' }, '</'), h('span', { class: 't-tag' }, d.tag), h('span', { class: 't-p' }, '>'));
      else if (d.count > 0 && !rec.open) row.append(h('span', { class: 'ell' }, '…'), h('span', { class: 't-p' }, '</'), h('span', { class: 't-tag' }, d.tag), h('span', { class: 't-p' }, '>'));
      else if (d.count === 0 && !/^(area|base|br|col|embed|hr|img|input|link|meta|source|track|wbr)$/.test(d.tag)) row.append(h('span', { class: 't-p' }, '</'), h('span', { class: 't-tag' }, d.tag), h('span', { class: 't-p' }, '>'));
    } else if (d.type === 3) row.append(h('span', { class: 't-txt', 'data-text': '1' }, d.text));
    else if (d.type === 8) row.append(h('span', { class: 't-com' }, `<!-- ${d.text} -->`));
    else if (d.type === 11) row.append(h('span', { class: 't-sh' }, `#shadow-root (${d.mode})`));
    else row.append(h('span', { class: 't-com' }, d.text || ''));
    if (d.id === this.sel) row.classList.add('sel');
  },
  async expand(id) {
    const rec = this.nodes.get(id);
    if (!rec || rec.open || !(rec.d.count > 0)) return;
    const kids = await page('children', id);
    if (!kids) return;
    rec.open = true;
    rec.wrap.classList.add('open');
    this.fill(rec, kids);
    this.paint(rec);
    if (this.sel === id) rec.row.classList.add('sel');
  },
  fill(rec, kids) {
    rec.children = kids;
    const old = rec.kids;
    const box = h('div', { class: 'ob' });
    for (const k of kids) {
      const prev = this.nodes.get(k.id);
      if (prev && old && prev.wrap.parentNode === old) { prev.d = k; prev.depth = rec.depth + 1; prev.row.style.setProperty('--d', prev.depth); this.paint(prev); box.append(prev.wrap); }
      else box.append(this.make(k, rec.depth + 1));
    }
    if (rec.d.type === 1) box.append(h('div', { class: 'nr', style: `--d:${rec.depth}` }, h('i', { class: 'tw none' }), h('span', { class: 't-p' }, '</'), h('span', { class: 't-tag' }, rec.d.tag), h('span', { class: 't-p' }, '>')));
    if (old) old.replaceWith(box); else rec.wrap.append(box);
    rec.kids = box;
  },
  collapse(id) {
    const rec = this.nodes.get(id);
    if (!rec || !rec.open) return;
    rec.open = false; rec.wrap.classList.remove('open'); this.paint(rec);
  },
  toggle(id) { const r = this.nodes.get(id); if (r) r.open ? this.collapse(id) : this.expand(id); },
  select(id, user) {
    const prev = this.nodes.get(this.sel);
    if (prev) prev.row.classList.remove('sel');
    this.sel = id;
    const rec = this.nodes.get(id);
    if (!rec) return;
    rec.row.classList.add('sel');
    if (user !== false) rec.row.scrollIntoView({ block: 'nearest' });
    page('keepNode', id);
    this.crumbsFor(id);
    this.inspect();
  },
  async reveal(id) {
    if (!id) return;
    if (!this.loaded || this.stale) await this.load();
    const path = await page('path', id);
    if (!path) return;
    for (const pid of path.slice(0, -1)) {
      if (!this.nodes.has(pid)) break;
      await this.expand(pid);
    }
    if (this.nodes.has(id)) {
      this.select(id);
      const r = this.nodes.get(id).row;
      r.scrollIntoView({ block: 'center' });
      r.classList.remove('flash'); void r.offsetWidth; r.classList.add('flash');
    }
  },
  crumbsFor(id) {
    this.crumbs.textContent = '';
    page('path', id).then(path => {
      if (!path) return;
      const items = path.map(p => this.nodes.get(p)).filter(r => r && r.d.type === 1);
      items.forEach((r, i) => {
        if (i) this.crumbs.append(h('i', null, '›'));
        const d = r.d;
        const idAttr = (d.attrs.find(a => a[0] === 'id') || [])[1];
        const cls = ((d.attrs.find(a => a[0] === 'class') || [])[1] || '').trim().split(/\s+/).filter(Boolean)[0];
        this.crumbs.append(h('span', { class: i === items.length - 1 ? 'last' : '', onclick: () => this.select(d.id), onmouseenter: () => page('highlight', d.id), onmouseleave: () => page('unhighlight') },
          d.tag + (idAttr ? '#' + idAttr : cls ? '.' + cls : '')));
      });
      this.crumbs.scrollLeft = this.crumbs.scrollWidth;
    });
  },
  inspect: debounce(async () => {
    const id = E.sel;
    const info = await page('inspect', id);
    if (id !== E.sel) return;
    E.renderSide(info);
  }, 40),
  renderSide(info) {
    const side = this.side, top = side.scrollTop;
    side.textContent = '';
    if (!info) { side.append(h('div', { class: 'sec dim' }, 'Select an element to see its box, type and styles.')); return; }
    const b = info.box;
    // Identity
    const name = h('div', { class: 'name' }, info.tag, info.id ? h('span', { class: 'i' }, '#' + info.id) : null, info.cls.slice(0, 6).map(c => h('span', { class: 'c' }, '.' + c)));
    const acts = h('div', { class: 'acts2' },
      h('button', { html: ICON.scroll + 'Scroll to', onclick: () => page('scrollTo', this.sel) }),
      h('button', { html: ICON.copy + 'Selector', onclick: async () => copy(await page('selector', this.sel)) }),
      h('button', { html: ICON.code + 'HTML', onclick: async () => copy(await page('outerHTML', this.sel)) }),
      h('button', { class: 'danger', html: ICON.trash + 'Delete', onclick: () => this.removeSelected() }));
    side.append(h('div', { class: 'sec' }, h('div', { class: 'who' }, h('div', { style: 'flex:1;min-width:0' }, name, h('div', { class: 'dims' }, `${r1(b.w)} × ${r1(b.h)}  ·  ${b.position}  ·  at ${r1(b.x)}, ${r1(b.y)}`))), acts));
    // Box model
    const n = (v) => { const x = parseFloat(v); return h('span', { class: x ? '' : 'z' }, x ? r1(x) : '–'); };
    const layer = (cls, label, vals, inner) => h('div', { class: 'ly ' + cls }, h('span', { class: 'nm' }, label), h('span', { class: 't' }, n(vals[0])), h('span', { class: 'r' }, n(vals[1])), h('span', { class: 'b' }, n(vals[2])), h('span', { class: 'l' }, n(vals[3])), h('div', { class: 'in' }, inner));
    side.append(h('div', { class: 'sec' }, h('div', { class: 'lbl' }, 'Box'), h('div', { class: 'bm' },
      layer('mg', 'margin', b.margin, layer('bd', 'border', b.border, layer('pd', 'padding', b.padding, h('div', { class: 'ct' }, `${r1(b.cw)} × ${r1(b.ch)}`)))))));
    // Type
    const f = info.font;
    const ratio = contrast(f.color, f.bg);
    const grade = ratio >= 7 ? ['good', 'AAA'] : ratio >= 4.5 ? ['good', 'AA'] : ratio >= 3 ? ['ok', 'AA Large'] : ['bad', 'Fail'];
    side.append(h('div', { class: 'sec' }, h('div', { class: 'lbl' }, 'Type'), h('div', { class: 'type' },
      h('div', { class: 'aa', style: `font-family:${esc(info.font.family)},system-ui;font-weight:${f.weight};color:${f.color};background:${f.bg}` }, 'Aa'),
      h('div', { class: 'meta' }, h('div', { class: 'fam' }, f.family || 'System'), h('div', { class: 'dim' }, `${px(f.size)} / ${px(f.lh)} · ${f.weight}`),
        h('div', null, h('span', { class: 'badge ' + grade[0] }, ratio ? ratio.toFixed(2) + ' : 1' : '—'), ' ', h('span', { class: 'badge ' + grade[0] }, grade[1]))))));
    // Inline style
    const ta = h('textarea', { class: 'inline', spellcheck: 'false', placeholder: 'color: tomato; gap: 12px;' });
    ta.value = info.inline.replace(/;\s*/g, ';\n').trim();
    ta.addEventListener('input', debounce(() => page('setInline', this.sel, ta.value.replace(/\n/g, ' ')).then(() => this.inspectQuiet()), 120));
    side.append(h('div', { class: 'sec' }, h('div', { class: 'lbl' }, 'element.style', h('span', { class: 'faint', style: 'text-transform:none;letter-spacing:0;font-weight:400' }, 'live')), ta));
    // Matched rules
    if (info.rules.length) {
      const box = h('div');
      for (const r of info.rules.slice().reverse()) {
        box.append(h('div', { class: 'rule' }, r.media ? h('div', { class: 'media' }, '@media ' + r.media) : null,
          h('div', { class: 'sel' }, h('span', { class: 'src' }, r.src), r.sel, h('span', { class: 't-p' }, ' {')),
          r.decls.map(([p, v, imp]) => h('div', { class: 'd', title: `${p}: ${v}` }, h('span', { class: 'p' }, p), ': ', swatch(v), v, imp ? h('span', { class: 'imp' }, ' !important') : '', ';')),
          h('div', { class: 't-p' }, '}')));
      }
      side.append(h('div', { class: 'sec' }, h('div', { class: 'lbl' }, 'Rules', h('span', { class: 'faint', style: 'text-transform:none;letter-spacing:0;font-weight:400' }, 'same-origin sheets')), box));
    }
    // Computed
    const comp = h('div', { class: 'kv' });
    const filter = h('input', { class: 'filter-in', placeholder: 'Filter properties', value: this.styleQ, spellcheck: 'false' });
    const fill = () => {
      comp.textContent = '';
      const q = filter.value.toLowerCase();
      this.styleQ = filter.value;
      if (this.allStyles || q) {
        for (const [p, v] of info.all) if (!q || p.includes(q) || v.toLowerCase().includes(q)) comp.append(h('div', { class: 'k', title: p }, p), h('div', { class: 'v', title: v }, swatch(v), v));
      } else {
        for (const [g, rows] of info.groups) {
          comp.append(h('div', { class: 'grp' }, g));
          for (const [p, v] of rows) comp.append(h('div', { class: 'k', title: p }, p), h('div', { class: 'v', title: v }, swatch(v), v));
        }
      }
    };
    filter.addEventListener('input', fill);
    const allBtn = h('button', { class: this.allStyles ? 'on' : '' }, 'All');
    allBtn.addEventListener('click', () => { this.allStyles = !this.allStyles; allBtn.classList.toggle('on', this.allStyles); fill(); });
    fill();
    side.append(h('div', { class: 'sec' }, h('div', { class: 'lbl' }, 'Computed', h('span', { class: 'acts' }, allBtn)), filter, comp));
    if (info.vars.length) {
      const kv = h('div', { class: 'kv' });
      for (const [p, v] of info.vars) kv.append(h('div', { class: 'k', title: p }, p), h('div', { class: 'v', title: v }, swatch(v), v));
      side.append(h('div', { class: 'sec' }, h('div', { class: 'lbl' }, 'Variables'), kv));
    }
    const a = info.a11y;
    side.append(h('div', { class: 'sec' }, h('div', { class: 'lbl' }, 'Accessibility'), h('div', { class: 'kv' },
      h('div', { class: 'k' }, 'role'), h('div', { class: 'v' }, a.role),
      h('div', { class: 'k' }, 'name'), h('div', { class: 'v', title: a.name }, a.name || h('span', { class: 'faint' }, 'none')),
      h('div', { class: 'k' }, 'focusable'), h('div', { class: 'v' }, a.focusable ? 'yes' : 'no'),
      a.hidden ? [h('div', { class: 'k' }, 'aria-hidden'), h('div', { class: 'v' }, 'true')] : null)));
    side.scrollTop = top;
  },
  async inspectQuiet() { const info = await page('inspect', this.sel); if (!info) return; const box = this.side.querySelector('.bm'); if (box) { const top = this.side.scrollTop; const ta = document.activeElement; if (ta && ta.tagName === 'TEXTAREA') return; this.renderSide(info); this.side.scrollTop = top; } },
  async removeSelected() {
    const rec = this.nodes.get(this.sel);
    if (!rec || rec.d.tag === 'html' || rec.d.tag === 'body' || rec.d.tag === 'head') return;
    const next = rec.wrap.nextElementSibling || rec.wrap.previousElementSibling;
    await page('remove', this.sel);
    rec.wrap.remove(); this.nodes.delete(this.sel);
    const nid = next && [...this.nodes.values()].find(r => r.wrap === next);
    if (nid) this.select(nid.d.id);
  },
  edit(e, rec) {
    const t = e.target;
    if (t.classList.contains('t-av') || t.classList.contains('t-txt')) {
      e.preventDefault();
      t.contentEditable = 'plaintext-only';
      t.focus();
      const range = document.createRange(); range.selectNodeContents(t); const s = getSelection(); s.removeAllRanges(); s.addRange(range);
      const done = async (save) => {
        t.removeEventListener('blur', onBlur); t.removeEventListener('keydown', onKey);
        t.contentEditable = 'false'; t.removeAttribute('contenteditable');
        if (!save) { this.paint(rec); return; }
        const value = t.textContent;
        if (t.dataset.attr) await page('setAttr', rec.d.id, t.dataset.attr, value);
        else if (rec.d.type === 3) await page('setText', rec.d.id, value);
        else await page('setText', rec.d.id, value);
        const fresh = await page('children', rec.d.id);
        if (t.dataset.attr) { const a = rec.d.attrs.find(x => x[0] === t.dataset.attr); if (a) a[1] = value; }
        else if (rec.d.type === 3) rec.d.text = value; else rec.d.inline = value;
        this.paint(rec);
        this.inspect();
      };
      const onBlur = () => done(true);
      const onKey = (k) => { if (k.key === 'Enter') { k.preventDefault(); t.blur(); } else if (k.key === 'Escape') { k.preventDefault(); done(false); } };
      t.addEventListener('blur', onBlur); t.addEventListener('keydown', onKey);
    } else if (rec.d.count > 0) this.toggle(rec.d.id);
  },
  mutated(list) {
    for (const n of list) {
      const rec = this.nodes.get(n.id);
      if (!rec) continue;
      if (n.gone) continue;
      const attrsChanged = JSON.stringify(rec.d.attrs) !== JSON.stringify(n.attrs);
      const { children, ...d } = n;
      rec.d = d;
      if (rec.open && children) { if (children.length === 0) { rec.open = false; rec.wrap.classList.remove('open'); rec.kids && rec.kids.remove(); rec.kids = null; } else this.fill(rec, children); }
      this.paint(rec);
      if (attrsChanged) { rec.row.classList.remove('flash'); void rec.row.offsetWidth; rec.row.classList.add('flash'); }
      if (n.id === this.sel) this.inspectQuiet();
    }
  },
  visibleRows() { return $$('.nr', this.tree).filter(r => r.offsetParent && [...this.nodes.values()].some(x => x.row === r)); },
  key(e) {
    if (document.activeElement !== this.tree) return;
    const rec = this.nodes.get(this.sel);
    if (!rec) return;
    if (e.key === 'ArrowRight') { e.preventDefault(); if (rec.d.count > 0 && !rec.open) this.expand(rec.d.id); else this.step(1); }
    else if (e.key === 'ArrowLeft') { e.preventDefault(); if (rec.open) this.collapse(rec.d.id); else { const parent = rec.wrap.parentNode && rec.wrap.parentNode.parentNode; const pr = [...this.nodes.values()].find(r => r.wrap === parent); if (pr) this.select(pr.d.id); } }
    else if (e.key === 'ArrowDown') { e.preventDefault(); this.step(1); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); this.step(-1); }
    else if (e.key === 'Backspace' || e.key === 'Delete') { e.preventDefault(); this.removeSelected(); }
    else if (e.key === 'h') { e.preventDefault(); page('setInline', this.sel, toggleHidden(rec)).then(() => this.inspectQuiet()); }
  },
  step(d) {
    const rows = [...this.nodes.values()].filter(r => r.row.offsetParent).sort((a, b) => a.row.compareDocumentPosition(b.row) & 4 ? -1 : 1);
    const i = rows.findIndex(r => r.d.id === this.sel);
    const next = rows[i + d];
    if (next) { this.select(next.d.id); page('highlight', next.d.id); }
  },
};
const toggleHidden = (rec) => {
  const style = ((rec.d.attrs.find(a => a[0] === 'style') || [])[1] || '');
  return /visibility:\s*hidden\s*!important/.test(style) ? style.replace(/;?\s*visibility:\s*hidden\s*!important/, '') : (style ? style.replace(/;?\s*$/, '; ') : '') + 'visibility: hidden !important';
};
const r1 = (v) => Math.round(v * 10) / 10;
const px = (v) => /^-?[\d.]+px$/.test(v) ? r1(parseFloat(v)) + 'px' : v;
const parseRGB = (s) => { const m = String(s).match(/rgba?\(([^)]+)\)/); if (!m) return null; const p = m[1].split(/[\s,\/]+/).filter(Boolean).map(Number); return { r: p[0], g: p[1], b: p[2], a: p[3] == null ? 1 : p[3] }; };
const lum = (c) => { const f = (v) => { v /= 255; return v <= .03928 ? v / 12.92 : Math.pow((v + .055) / 1.055, 2.4); }; return .2126 * f(c.r) + .7152 * f(c.g) + .0722 * f(c.b); };
const contrast = (fg, bg) => { const a = parseRGB(fg), b = parseRGB(bg); if (!a || !b) return 0; const l1 = lum(a), l2 = lum(b); return (Math.max(l1, l2) + .05) / (Math.min(l1, l2) + .05); };
const swatch = (v) => {
  const m = String(v).match(/(rgba?\([^)]+\)|#[0-9a-f]{3,8}\b|hsla?\([^)]+\)|oklch\([^)]+\)|color\([^)]+\))/i);
  return m && !/^rgba\(0, 0, 0, 0\)$/.test(m[1]) ? h('span', { class: 'sw', style: `background:${m[1]}` }) : null;
};
E.tree.addEventListener('mouseleave', () => { E.hoverId = 0; page('unhighlight'); });
E.tree.addEventListener('keydown', (e) => E.key(e));
panels.elements = {
  show() { page('watch', true); if (!E.loaded || E.stale) E.load(); else if (E.sel) E.inspect(); },
  hide() { page('watch', false); page('unhighlight'); },
};

// ---------------------------------------------------------------------------------------------
// Network
// ---------------------------------------------------------------------------------------------
const TYPES = [
  ['all', 'All'], ['fetch', 'Fetch/XHR', 'var(--violet)'], ['doc', 'Doc', 'var(--blue)'], ['js', 'JS', 'var(--amber)'], ['css', 'CSS', 'var(--pink)'],
  ['img', 'Img', 'var(--green)'], ['font', 'Font', 'var(--teal)'], ['media', 'Media', 'var(--red)'], ['other', 'Other', 'var(--faint)'],
];
const TYPE_COLOR = Object.fromEntries(TYPES.map(t => [t[0], t[2]]));
const classify = (r) => {
  const t = r.type, u = (r.path || '').toLowerCase();
  if (t === 'document' || t === 'navigation' || t === 'iframe') return 'doc';
  if (t === 'fetch' || t === 'xmlhttprequest' || t === 'beacon' || r.api) return 'fetch';
  if (t === 'script' || /\.m?js$/.test(u)) return 'js';
  if (t === 'css' || /\.css$/.test(u) || (t === 'link' && /css/.test(r.mime))) return 'css';
  if (/\.(woff2?|ttf|otf|eot)$/.test(u) || /font/.test(r.mime)) return 'font';
  if (t === 'img' || t === 'image' || /\.(png|jpe?g|gif|webp|avif|svg|ico)$/.test(u) || /^image\//.test(r.mime)) return 'img';
  if (t === 'video' || t === 'audio' || /\.(mp4|webm|m3u8|mp3|m4a|ogg)$/.test(u)) return 'media';
  return 'other';
};
const N = {
  list: $('#n-list'), foot: $('#n-foot'), detail: $('#n-detail'), recs: [], api: new Map(), type: 'all', q: '', sel: null, preserve: false,
  max: 0, dcl: null, load: null, dirty: false, tab: 'headers',
  init() {
    const box = $('#n-types');
    for (const [k, label, color] of TYPES) box.append(h('button', { class: 'chip' + (k === 'all' ? ' on' : ''), 'data-t': k, onclick: (e) => { this.type = k; $$('#n-types .chip').forEach(c => c.classList.toggle('on', c.dataset.t === k)); this.filterAll(); } }, color ? h('span', { class: 'dot', style: `background:${color}` }) : null, label));
    $('#n-q').addEventListener('input', debounce((e) => { this.q = e.target.value.toLowerCase(); this.filterAll(); }, 80));
    $('#n-clear').addEventListener('click', () => this.clear());
    $('#n-preserve').addEventListener('click', (e) => { this.preserve = !this.preserve; e.currentTarget.classList.toggle('on', this.preserve); });
  },
  clear() { this.recs = []; this.api.clear(); this.list.textContent = ''; this.max = 0; this.dcl = this.load = null; this.close(); this.footer(); this.empty(); },
  navigated() { if (!this.preserve) this.clear(); },
  res(e) {
    if (e.type === 'fetch' || e.type === 'xmlhttprequest') {
      const match = [...this.api.values()].find(r => r.url === e.name && !r.timed);
      if (match) { Object.assign(match, { start: e.start, dur: e.dur, transfer: e.transfer, encoded: e.encoded, decoded: e.decoded, timing: e, proto: e.proto, timed: true }); this.touch(match); return; }
    }
    if (e.type === 'document') { this.dcl = e.dcl || null; this.load = e.load || null; }
    const u = shortURL(e.name);
    const rec = { url: e.name, file: u.file, host: u.host, path: u.path, type: e.type, mime: e.mime, start: e.start, dur: e.dur, transfer: e.transfer, encoded: e.encoded, decoded: e.decoded,
                  status: e.status, cached: e.cached, timing: e, proto: e.proto, method: e.type === 'document' ? 'GET' : '' };
    rec.kind = classify(rec);
    this.push(rec);
  },
  apiEvent(e) {
    let rec = this.api.get(e.id);
    if (e.phase === 'start') {
      const u = shortURL(e.url);
      rec = { url: e.url, file: u.file, host: u.host, path: u.path, type: e.kind, api: true, method: e.method, reqHeaders: e.reqHeaders, reqBody: e.reqBody, start: e.t, pending: true, initiator: e.initiator, kind: 'fetch' };
      this.api.set(e.id, rec); this.push(rec); return;
    }
    if (!rec) return;
    if (e.phase === 'response') Object.assign(rec, { status: e.status, statusText: e.statusText, resHeaders: e.resHeaders, mime: e.mime, pending: false, end: e.t });
    else if (e.phase === 'body') Object.assign(rec, { body: e.body, truncated: e.truncated, size: e.size, end: Math.max(rec.end || 0, e.t) });
    else if (e.phase === 'fail') Object.assign(rec, { failed: e.error, pending: false, end: e.t });
    if (!rec.timed && rec.end) rec.dur = rec.end - rec.start;
    this.touch(rec);
  },
  push(rec) {
    this.recs.push(rec);
    if (this.recs.length > 1500) { const old = this.recs.shift(); old.el && old.el.remove(); }
    this.touch(rec);
  },
  touch(rec) {
    rec.changed = true;
    this.dirty = true;
    if (S.tab === 'network') this.paintSoon();
    if (this.sel === rec) this.detailSoon();
  },
  paintSoon: raf(() => N.paint()),
  detailSoon: debounce(() => N.showDetail(N.sel, true), 120),
  span() { let m = 0; for (const r of this.recs) m = Math.max(m, (r.start || 0) + (r.dur || 0)); if (this.load) m = Math.max(m, this.load); return Math.max(m, 1); },
  paint() {
    this.dirty = false;
    const max = this.span();
    const rescale = Math.abs(max - this.max) > 0.5;
    this.max = max;
    const stick = this.list.scrollHeight - this.list.scrollTop - this.list.clientHeight < 30;
    for (const r of this.recs) {
      if (!r.el) { r.el = this.row(r); this.filter(r); this.list.append(r.el); }
      else if (r.changed) { const el = this.row(r); el.className = r.el.className; r.el.replaceWith(el); r.el = el; this.filter(r); }
      else if (rescale) this.bar(r);
      r.changed = false;
    }
    this.marks();
    this.footer();
    this.empty();
    if (stick) this.list.scrollTop = this.list.scrollHeight;
  },
  row(r) {
    const status = r.failed ? 'Failed' : r.pending ? '…' : r.status ? String(r.status) : (r.cached ? 'cache' : '—');
    const stColor = r.failed || r.status >= 500 ? 'var(--red)' : r.status >= 400 ? 'var(--amber)' : r.status >= 300 ? 'var(--blue)' : r.status >= 200 ? 'var(--green)' : 'var(--faint)';
    const size = r.cached ? h('small', null, 'cached') : r.transfer ? fmtBytes(r.transfer) : r.size != null ? fmtBytes(r.size) : r.encoded ? fmtBytes(r.encoded) : '—';
    const el = h('div', { class: 'nrw' + (r.failed || r.status >= 400 ? ' fail' : '') + (this.sel === r ? ' sel' : ''), title: r.url },
      h('div', { class: 'nm' }, h('span', { class: 'ty', style: `background:${TYPE_COLOR[r.kind]}` }), r.method && r.method !== 'GET' ? h('span', { class: 'meth' }, r.method) : null, h('b', null, r.file || r.url), h('span', { class: 'h' }, r.host)),
      h('div', { class: 'st', style: `color:${stColor}` }, status),
      h('div', { class: 'tt' }, r.kind === 'fetch' ? (r.type === 'xhr' || r.type === 'xmlhttprequest' ? 'xhr' : 'fetch') : r.kind),
      h('div', { class: 'sz' }, size),
      h('div', { class: 'tm' }, r.pending ? '…' : fmtMs(r.dur)),
      h('div', { class: 'wf' }));
    el.addEventListener('click', () => this.select(r));
    r.el = el;
    this.bar(r);
    return el;
  },
  bar(r) {
    const wf = r.el && r.el.lastElementChild; if (!wf) return;
    wf.textContent = '';
    if (r.start == null) return;
    const max = this.max || 1;
    const left = (r.start / max) * 100, width = Math.max(((r.dur || 0) / max) * 100, .3);
    const t = r.timing;
    const color = TYPE_COLOR[r.kind];
    const bar = h('div', { class: 'bar', style: `left:${left}%;width:${width}%` });
    if (t && t.res && t.res[0] > 0 && r.dur > 0) {
      const wait = Math.max(0, Math.min(1, (t.res[0] - r.start) / r.dur));
      bar.append(h('i', { class: 'w', style: `width:${wait * 100}%;background:${color}` }), h('i', { style: `flex:1;background:${color}` }));
    } else bar.append(h('i', { style: `flex:1;background:${color};opacity:${r.pending ? .4 : 1}` }));
    wf.append(bar);
  },
  marks() {
    let m = this.list.querySelector('.marks');
    const wfHead = $('#n-head').lastElementChild;
    if (!m) { m = h('div', { class: 'marks' }); this.list.append(m); }
    m.style.left = wfHead.offsetLeft + 'px';
    m.style.top = 0; m.style.height = Math.max(this.list.scrollHeight, this.list.clientHeight) + 'px';
    m.textContent = '';
    const max = this.max || 1;
    if (this.dcl) m.append(h('div', { class: 'mk', style: `left:${this.dcl / max * 100}%;background:var(--blue);opacity:.55` }));
    if (this.load) m.append(h('div', { class: 'mk', style: `left:${this.load / max * 100}%;background:var(--red);opacity:.55` }));
  },
  filter(r) {
    let ok = this.type === 'all' || r.kind === this.type;
    if (ok && this.q) ok = r.url.toLowerCase().includes(this.q);
    r.el.style.display = ok ? '' : 'none';
    r.visible = ok;
  },
  filterAll() { for (const r of this.recs) if (r.el) this.filter(r); this.footer(); },
  footer() {
    const vis = this.recs.filter(r => r.visible !== false);
    let bytes = 0, res = 0; for (const r of vis) { bytes += r.transfer || 0; res += r.decoded || r.size || 0; }
    this.foot.textContent = '';
    this.foot.append(h('span', null, h('b', null, vis.length), this.recs.length !== vis.length ? ` / ${this.recs.length}` : '', ' requests'),
      h('span', null, h('b', null, fmtBytes(bytes)), ' transferred'), h('span', null, h('b', null, fmtBytes(res)), ' resources'),
      h('span', null, 'finish ', h('b', null, fmtMs(this.max))),
      this.dcl ? h('span', { class: 'dcl' }, 'DOMContentLoaded ', h('b', null, fmtMs(this.dcl))) : null,
      this.load ? h('span', { class: 'ld' }, 'Load ', h('b', null, fmtMs(this.load))) : null);
  },
  empty() {
    let e = this.list.querySelector('.empty');
    if (this.recs.length) { e && e.remove(); return; }
    if (!e) this.list.append(h('div', { class: 'empty' }, h('div', null, h('div', { class: 'dots' }), h('b', null, 'Listening for requests'), 'Reload to see everything the page loads.')));
  },
  select(r) {
    if (this.sel && this.sel.el) this.sel.el.classList.remove('sel');
    if (this.sel === r) { this.close(); return; }
    this.sel = r; r.el && r.el.classList.add('sel');
    this.showDetail(r);
  },
  close() { if (this.sel && this.sel.el) this.sel.el.classList.remove('sel'); this.sel = null; this.detail.classList.remove('on'); },
  showDetail(r, refresh) {
    if (!r) return;
    const d = this.detail;
    const tabs = [['headers', 'Headers'], ['preview', 'Preview'], ['response', 'Response'], ['timing', 'Timing']];
    const scroll = refresh ? ($('#n-body') || {}).scrollTop : 0;
    d.textContent = '';
    const head = h('div', { class: 'dh' },
      h('div', { class: 'u' }, h('span', null, h('b', { class: 'meth' }, (r.method || 'GET') + ' '), r.url), h('button', { class: 'ib x', html: ICON.copy, title: 'Copy URL', onclick: () => copy(r.url) }), h('button', { class: 'ib x', title: 'Close', html: '<svg viewBox="0 0 24 24"><path d="M7 7l10 10M17 7L7 17"/></svg>', onclick: () => this.close() })),
      h('div', { class: 'chips' }, tabs.map(([k, l]) => h('button', { class: 'chip' + (this.tab === k ? ' on' : ''), onclick: () => { this.tab = k; this.showDetail(r); } }, l))));
    const body = h('div', { id: 'n-body' });
    d.append(head, body);
    d.classList.add('on');
    const grp = (label, ...kids) => h('div', { class: 'hgrp' }, h('span', { class: 'lbl' }, label), ...kids);
    const kv = (pairs) => { const g = h('div', { class: 'kv' }); for (const [k, v] of pairs) g.append(h('div', { class: 'k', title: k }, k), h('div', { class: 'v', title: v, style: 'white-space:normal;word-break:break-all' }, v)); return g; };
    if (this.tab === 'headers') {
      const stColor = r.failed || r.status >= 400 ? 'var(--red)' : r.status >= 300 ? 'var(--blue)' : 'var(--green)';
      body.append(grp('General', kv([['URL', r.url], ['Method', r.method || 'GET'], ['Status', r.failed ? 'Failed · ' + r.failed : r.status ? `${r.status} ${r.statusText || ''}` : (r.cached ? 'Served from cache' : 'Unknown')],
        ['Type', r.mime || r.kind], ['Protocol', r.proto || '—'], ['Transferred', fmtBytes(r.transfer)], ['Size', fmtBytes(r.decoded || r.size)],
        r.initiator ? ['Initiator', `${shortURL(r.initiator.url).file}:${r.initiator.line}`] : null].filter(Boolean))));
      body.querySelector('.kv .v:nth-child(6)') && (body.querySelector('.kv .v:nth-child(6)').style.color = stColor);
      if (r.resHeaders) body.append(grp('Response Headers', kv(r.resHeaders)));
      if (r.reqHeaders && r.reqHeaders.length) body.append(grp('Request Headers', kv(r.reqHeaders)));
      if (r.reqBody) body.append(grp('Request Body', jsonOr(r.reqBody)));
      if (!r.api) body.append(h('div', { class: 'faint', style: 'font-family:var(--ui)' }, 'WebKit shares timing and sizes for this request, not its headers. Requests made with fetch or XMLHttpRequest show headers and bodies.'));
    } else if (this.tab === 'preview') {
      if (r.kind === 'img') body.append(h('img', { class: 'pv', src: r.url }), h('div', { class: 'faint', style: 'margin-top:8px' }, r.file));
      else if (r.body != null) body.append(jsonOr(r.body, true));
      else if (r.kind === 'font') { const fam = 'pv' + Math.random().toString(36).slice(2); const st = h('style', null, `@font-face{font-family:${fam};src:url("${r.url}")}`); body.append(st, h('div', { style: `font-family:${fam};font-size:34px;line-height:1.3;color:var(--text)` }, 'Aa Bb Cc 0123', h('br'), h('span', { style: 'font-size:18px' }, 'The quick brown fox jumps over the lazy dog'))); }
      else body.append(h('div', { class: 'faint', style: 'font-family:var(--ui)' }, r.pending ? 'Waiting for the response…' : 'No preview for this request.'));
    } else if (this.tab === 'response') {
      if (r.body != null) body.append(h('div', { class: 'code' }, r.body), r.truncated ? h('div', { class: 'faint' }, `… truncated (${fmtBytes(r.size)})`) : null);
      else body.append(h('div', { class: 'faint', style: 'font-family:var(--ui)' }, r.api ? (r.pending ? 'Waiting for the response…' : 'The body isn’t text.') : 'Only fetch and XMLHttpRequest bodies are captured.'));
    } else {
      const t = r.timing;
      if (!t) { body.append(h('div', { class: 'faint', style: 'font-family:var(--ui)' }, r.pending ? 'Waiting…' : `Took ${fmtMs(r.dur)}.`)); }
      else {
        const s = t.start, total = Math.max(t.dur, .01);
        const seg = [
          ['Redirect', t.redirect[0], t.redirect[1], 'var(--faint)'], ['DNS', t.dns[0], t.dns[1], 'var(--teal)'],
          ['Connect', t.connect[0], t.tls || t.connect[1], 'var(--amber)'], ['TLS', t.tls, t.tls ? t.connect[1] : 0, 'var(--violet)'],
          ['Waiting', t.req || t.res[0], t.res[0], 'var(--green)'], ['Download', t.res[0], t.res[1], 'var(--blue)'],
        ];
        const tl = h('div', { class: 'tl' });
        for (const [name, a, b, c] of seg) {
          if (!a || !b || b < a) continue;
          tl.append(h('span', { class: 'dim' }, name), h('div', { class: 'tb' }, h('i', { style: `left:${(a - s) / total * 100}%;width:${(b - a) / total * 100}%;background:${c}` })), h('span', { class: 'ms' }, fmtMs(b - a)));
        }
        tl.append(h('span', null, h('b', null, 'Total')), h('div', { class: 'tb' }, h('i', { style: `left:0;width:100%;background:linear-gradient(90deg,var(--accent),var(--violet))` })), h('span', { class: 'ms' }, h('b', null, fmtMs(t.dur))));
        body.append(grp(`Started at ${fmtMs(s)}`, tl));
        if (!t.req) body.append(h('div', { class: 'faint', style: 'font-family:var(--ui)' }, 'This server doesn’t share a detailed breakdown with other sites (Timing-Allow-Origin).'));
      }
    }
    if (refresh) body.scrollTop = scroll;
  },
};
const jsonOr = (text, tree) => {
  try {
    const v = JSON.parse(text);
    if (tree) return jsonTree(v, null, true);
    return h('div', { class: 'code' }, JSON.stringify(v, null, 2));
  } catch (e) { return h('div', { class: 'code' }, text); }
};
const jsonTree = (v, key, open) => {
  const k = key != null ? [h('span', { class: 'v-key' }, key), h('span', { class: 'v-punc' }, ': ')] : [];
  if (v === null || typeof v !== 'object') {
    const cls = typeof v === 'string' ? 'v-str' : v === null ? 'v-null' : 'v-num';
    return h('div', { class: 'prop', style: 'white-space:normal;word-break:break-all' }, k, h('span', { class: cls }, typeof v === 'string' ? quote(v, 5000) : String(v)));
  }
  const isArr = Array.isArray(v), entries = isArr ? v.map((x, i) => [i, x]) : Object.entries(v);
  const wrap = h('div', { class: 'obj jt' + (open ? ' open' : '') });
  const head = h('span', { class: 'oh' }, h('i', { class: 'tw' }), k, h('span', { class: 'v-punc' }, isArr ? `Array(${v.length})` : `{${entries.length > 0 ? '…' : ''}}`));
  let body;
  const fill = () => { body = h('div', { class: 'ob' }); for (const [kk, vv] of entries.slice(0, 1000)) body.append(jsonTree(vv, kk, false)); if (entries.length > 1000) body.append(h('div', { class: 'faint' }, `… ${entries.length - 1000} more`)); wrap.append(body); };
  head.addEventListener('click', (e) => { e.stopPropagation(); if (!body) fill(); wrap.classList.toggle('open'); });
  wrap.append(head);
  if (open) fill();
  return wrap;
};
N.init();
panels.network = { show() { if (N.dirty || !N.list.children.length) N.paint(); } };
new ResizeObserver(() => N.marks()).observe($('#n-list'));

// ---------------------------------------------------------------------------------------------
// Performance
// ---------------------------------------------------------------------------------------------
const P = {
  root: $('#perf'), fps: [], mem: [], timer: 0, built: false, last: null,
  build() {
    this.built = true;
    const card = (id, label, unit, note) => h('div', { class: 'card', id: 'pc-' + id }, h('div', { class: 'lbl' }, h('span', null, label), h('span', { class: 'grade' })), h('div', { class: 'big' }, '—', unit ? h('small', null, unit) : null), h('div', { class: 'note' }, note || ''), h('canvas'));
    const vital = (id, label, note) => h('div', { class: 'card', id: 'pv-' + id, style: 'min-height:84px' }, h('div', { class: 'lbl' }, h('span', null, label), h('span', { class: 'grade' })), h('div', { class: 'big' }, '—'), h('div', { class: 'note' }, note), h('div', { class: 'meter' }, h('i')));
    this.root.append(
      h('div', { class: 'cards' }, card('fps', 'Frame rate', 'fps', 'live'), card('mem', 'Memory', 'MB', 'this site’s web process'), card('nodes', 'DOM nodes', '', ''), card('jank', 'Slowest frame', 'ms', 'last half second')),
      h('h3', { class: 'lbl sh' }, 'Loading', h('span', { class: 'dim' }, 'from this page’s navigation')),
      h('div', { class: 'loadline', id: 'p-line' }),
      h('h3', { class: 'lbl sh' }, 'Web Vitals', h('span', { class: 'dim' }, 'green is good, per web.dev thresholds')),
      h('div', { class: 'cards' }, vital('ttfb', 'TTFB', 'Time to first byte'), vital('fcp', 'FCP', 'First contentful paint'), vital('lcp', 'LCP', 'Largest contentful paint'), vital('cls', 'CLS', 'Cumulative layout shift'), vital('inp', 'INP', 'Slowest interaction')),
      h('h3', { class: 'lbl sh' }, 'Page weight', h('span', { class: 'dim', id: 'p-weight-note' })),
      h('div', { class: 'card', style: 'min-height:0' }, h('div', { class: 'weight', id: 'p-weight' }), h('div', { class: 'legend', id: 'p-legend' })),
    );
  },
  show() {
    if (!this.built) this.build();
    page('perf', true);
    this.poll();
    clearInterval(this.timer);
    this.timer = setInterval(() => this.poll(), 1000);
  },
  hide() { page('perf', false); clearInterval(this.timer); this.timer = 0; },
  async poll() {
    const [v, m] = await Promise.all([page('vitals'), native('memory')]);
    if (m && m.bytes) { this.mem.push(m.bytes / 1048576); if (this.mem.length > 60) this.mem.shift(); this.set('mem', Math.round(m.bytes / 1048576), this.mem); }
    if (v) this.vitals(v);
  },
  sample(e) {
    if (!this.built) return;
    this.fps.push(e.fps); if (this.fps.length > 60) this.fps.shift();
    this.set('fps', e.fps, this.fps, 60, e.fps >= 55 ? 'var(--green)' : e.fps >= 30 ? 'var(--amber)' : 'var(--red)');
    this.set('nodes', e.nodes.toLocaleString(), null, null, null, e.nodes > 3000 ? 'large DOM: over 3,000 elements' : 'elements in the document');
    this.set('jank', e.worst, null, null, e.worst > 50 ? 'var(--red)' : e.worst > 25 ? 'var(--amber)' : 'var(--green)');
  },
  set(id, value, series, cap, grade, note) {
    const c = $('#pc-' + id); if (!c) return;
    const big = c.querySelector('.big'); big.firstChild.textContent = value;
    if (grade) c.querySelector('.grade').style.background = grade;
    if (note) c.querySelector('.note').textContent = note;
    if (series) spark(c.querySelector('canvas'), series, cap);
  },
  vitals(v) {
    const grade = (val, good, poor) => val == null ? null : val <= good ? 'var(--green)' : val <= poor ? 'var(--amber)' : 'var(--red)';
    const put = (id, val, text, good, poor, supported) => {
      const c = $('#pv-' + id); if (!c) return;
      const g = grade(val, good, poor);
      c.querySelector('.big').textContent = val == null ? '—' : text;
      c.querySelector('.grade').style.background = g || 'var(--bg3)';
      const meter = c.querySelector('.meter i');
      meter.style.width = val == null ? '0' : Math.min(100, (val / (poor * 1.25)) * 100) + '%';
      meter.style.background = g || 'transparent';
      if (supported === false) c.querySelector('.note').textContent = 'Not reported by WebKit';
    };
    put('ttfb', v.ttfb, fmtMs(v.ttfb), 800, 1800);
    put('fcp', v.fcp, fmtMs(v.fcp), 1800, 3000, v.support.fcp);
    put('lcp', v.lcp, fmtMs(v.lcp), 2500, 4000, v.support.lcp);
    put('cls', v.cls, v.cls == null ? '—' : v.cls.toFixed(3), .1, .25, v.support.cls);
    put('inp', v.inp, fmtMs(v.inp), 200, 500, v.support.inp);
    // Load line
    const line = $('#p-line');
    const marks = [['TTFB', v.ttfb, 'var(--teal)'], ['FCP', v.fcp, 'var(--green)'], ['DCL', v.dcl, 'var(--blue)'], ['LCP', v.lcp, 'var(--violet)'], ['LOAD', v.load, 'var(--red)']].filter(m => m[1] != null && m[1] > 0);
    const max = Math.max(...marks.map(m => m[1]), 1);
    const key = JSON.stringify(marks.map(m => Math.round(m[1])));
    if (key !== this.lineKey) {
      this.lineKey = key;
      line.textContent = '';
      line.append(h('div', { class: 'track' }), h('div', { class: 'fill', style: `width:calc((100% - 32px) * ${v.load ? 1 : marks.length ? marks[marks.length - 1][1] / max : 0})` }));
      // Milestones close together take turns above and below the line, so their labels never collide.
      let lastUp = -1, lastDown = -1;
      marks.sort((a, b) => a[1] - b[1]).forEach(([name, t, c]) => {
        const pct = t / max;
        const pos = `calc(16px + (100% - 32px) * ${pct})`;
        const side = pct - lastUp > .14 || pct - lastDown <= .14 ? 'up' : 'down';
        if (side === 'up') lastUp = pct; else lastDown = pct;
        const edge = pct < .06 ? ' start' : pct > .94 ? ' end' : '';
        line.append(h('div', { class: 'dot', style: `left:${pos};background:${c}` }),
          h('div', { class: `tag ${side}${edge}`, style: `left:${pos};color:${c}` }, name, h('span', null, fmtMs(t))));
      });
    }
    // Weight by type, from the network panel's records.
    const by = {}; let total = 0;
    for (const r of N.recs) { const b = r.transfer || r.encoded || r.size || 0; by[r.kind] = (by[r.kind] || 0) + b; total += b; }
    const w = $('#p-weight'), lg = $('#p-legend');
    w.textContent = ''; lg.textContent = '';
    for (const [k, label, color] of TYPES.slice(1)) {
      if (!by[k]) continue;
      w.append(h('i', { style: `width:${by[k] / total * 100}%;background:${color}`, title: `${label} ${fmtBytes(by[k])}` }));
      lg.append(h('span', null, h('span', { class: 'grade', style: `background:${color}` }), label, h('b', null, fmtBytes(by[k]))));
    }
    $('#p-weight-note').textContent = `${v.requests} requests · ${fmtBytes(v.bytes)} over the network · ${v.scripts} scripts · ${v.sheets} stylesheets · ${v.images} images · viewport ${v.viewport[0]}×${v.viewport[1]} @${(+v.dpr).toFixed(2)}x`;
  },
};
const spark = (cv, data, cap) => {
  const dpr = devicePixelRatio || 2, w = cv.clientWidth, hgt = cv.clientHeight;
  if (!w) return;
  cv.width = w * dpr; cv.height = hgt * dpr;
  const ctx = cv.getContext('2d'); ctx.scale(dpr, dpr);
  const max = cap || Math.max(...data) * 1.15 || 1, min = cap ? 0 : Math.min(...data) * .9;
  const n = Math.max(data.length, 30);
  const x = (i) => (i + (n - data.length)) / (n - 1) * w, y = (v) => hgt - 4 - ((v - min) / (max - min || 1)) * (hgt - 10);
  const accent = getComputedStyle(document.documentElement).getPropertyValue('--accent').trim();
  ctx.beginPath(); data.forEach((v, i) => i ? ctx.lineTo(x(i), y(v)) : ctx.moveTo(x(i), y(v)));
  ctx.strokeStyle = accent; ctx.lineWidth = 1.5; ctx.lineJoin = 'round'; ctx.stroke();
  ctx.lineTo(x(data.length - 1), hgt); ctx.lineTo(x(0), hgt); ctx.closePath();
  const g = ctx.createLinearGradient(0, 0, 0, hgt); g.addColorStop(0, accent + '40'); g.addColorStop(1, accent + '00');
  ctx.fillStyle = g; ctx.fill();
};
panels.perf = { show() { P.show(); }, hide() { P.hide(); } };

// ---------------------------------------------------------------------------------------------
// Storage
// ---------------------------------------------------------------------------------------------
const ST = {
  kind: 'local', items: [], sel: null, q: '',
  async load() {
    const [l, s, c] = await Promise.all([page('storage', 'local'), page('storage', 'session'), native('cookies')]);
    this.data = { local: (l && l.items) || [], session: (s && s.items) || [], cookies: (c && c.cookies) || [] };
    this.errors = { local: l && l.error, session: s && s.error };
    $('#sn-local').textContent = this.data.local.length; $('#sn-session').textContent = this.data.session.length; $('#sn-cookies').textContent = this.data.cookies.length;
    this.render();
  },
  pick(kind) { this.kind = kind; this.sel = null; $$('#s-nav button').forEach(b => b.classList.toggle('on', b.dataset.s === kind)); $('#s-add').style.display = kind === 'cookies' ? 'none' : ''; this.render(); },
  render() {
    const t = $('#s-table'); t.textContent = '';
    const edit = $('#s-edit'); edit.classList.remove('on');
    if (!this.data) return;
    const q = this.q;
    if (this.kind === 'cookies') {
      t.append(h('div', { class: 'srow head', style: 'grid-template-columns:minmax(110px,24%) 1fr 130px auto' }, h('div', null, 'Name'), h('div', null, 'Value'), h('div', null, 'Domain'), h('div', null, 'Flags')));
      for (const c of this.data.cookies) {
        if (q && !c.name.toLowerCase().includes(q)) continue;
        const row = h('div', { class: 'srow' + (this.sel === c ? ' sel' : ''), style: 'grid-template-columns:minmax(110px,24%) 1fr 130px auto' },
          h('div', { class: 'k', title: c.name }, c.name), h('div', { title: c.value }, c.value), h('div', { class: 'dim', title: c.domain + c.path }, c.domain),
          h('div', { class: 'flags' }, c.httpOnly ? h('span', { class: 'flag' }, 'HTTP') : null, c.secure ? h('span', { class: 'flag' }, 'SEC') : null, c.sameSite ? h('span', { class: 'flag' }, c.sameSite.toUpperCase()) : null, c.session ? h('span', { class: 'flag' }, 'SESSION') : null));
        row.addEventListener('click', () => { this.sel = c; this.render(); });
        t.append(row);
      }
      if (this.sel) {
        const c = this.sel;
        edit.textContent = '';
        edit.append(h('div', { class: 'kv', style: 'font-size:11px' }, ...[['Name', c.name], ['Value', c.value], ['Domain', c.domain], ['Path', c.path], ['Expires', c.expires || 'Session'], ['Size', fmtBytes(c.name.length + c.value.length)]].flatMap(([k, v]) => [h('div', { class: 'k' }, k), h('div', { class: 'v', style: 'white-space:normal;word-break:break-all' }, v)])),
          h('div', { class: 'row' }, h('div', { style: 'flex:1' }), h('button', { class: 'btn', onclick: () => copy(c.value) }, 'Copy Value'), h('button', { class: 'btn danger', onclick: async () => { await native('deleteCookie', { name: c.name, domain: c.domain, path: c.path }); this.sel = null; this.load(); } }, 'Delete')));
        edit.classList.add('on');
      }
    } else {
      if (this.errors[this.kind]) { t.append(h('div', { class: 'empty' }, h('div', null, h('b', null, 'Storage isn’t available'), this.errors[this.kind]))); return; }
      t.append(h('div', { class: 'srow head' }, h('div', null, 'Key'), h('div', null, 'Value'), h('div')));
      for (const [k, v] of this.data[this.kind]) {
        if (q && !k.toLowerCase().includes(q) && !String(v).toLowerCase().includes(q)) continue;
        const row = h('div', { class: 'srow' + (this.sel && this.sel[0] === k ? ' sel' : '') }, h('div', { class: 'k', title: k }, k), h('div', { title: v }, v.length > 300 ? v.slice(0, 300) + '…' : v), h('div', { class: 'faint' }, fmtBytes(k.length + v.length)));
        row.addEventListener('click', () => { this.sel = [k, v]; this.render(); });
        t.append(row);
      }
      if (!this.data[this.kind].length) t.append(h('div', { class: 'empty' }, h('div', null, h('div', { class: 'dots' }), h('b', null, 'Empty'), 'Nothing stored here for this site.')));
      if (this.sel) this.editor(this.sel[0], this.sel[1], false);
    }
  },
  editor(k, v, isNew) {
    const edit = $('#s-edit'); edit.textContent = '';
    const key = h('input', { value: k, placeholder: 'Key', spellcheck: 'false' });
    let pretty = v; try { pretty = JSON.stringify(JSON.parse(v), null, 2); } catch (e) {}
    const val = h('textarea', { class: 'inline', spellcheck: 'false', placeholder: 'Value' }); val.value = pretty;
    const save = async () => {
      let out = val.value; try { if (pretty !== v) out = JSON.stringify(JSON.parse(val.value)); } catch (e) {}
      if (!isNew && key.value !== k) await page('removeStorage', this.kind, k);
      await page('setStorage', this.kind, key.value, out); this.sel = [key.value, out]; this.load(); toast('Saved');
    };
    edit.append(h('div', { class: 'row' }, key), val, h('div', { class: 'row' }, h('div', { style: 'flex:1' }),
      isNew ? null : h('button', { class: 'btn danger', onclick: async () => { await page('removeStorage', this.kind, k); this.sel = null; this.load(); } }, 'Delete'),
      h('button', { class: 'btn', onclick: () => copy(v) }, 'Copy'), h('button', { class: 'btn primary', onclick: save }, 'Save')));
    edit.classList.add('on');
    if (isNew) key.focus();
  },
};
$$('#s-nav button').forEach(b => b.addEventListener('click', () => ST.pick(b.dataset.s)));
$('#s-refresh').addEventListener('click', () => ST.load());
$('#s-add').addEventListener('click', () => { ST.sel = null; ST.render(); ST.editor('', '', true); });
$('#s-clearall').addEventListener('click', async () => {
  if (ST.kind === 'cookies') { for (const c of ST.data.cookies) await native('deleteCookie', { name: c.name, domain: c.domain, path: c.path }); }
  else await page('removeStorage', ST.kind, null);
  ST.sel = null; ST.load(); toast('Cleared');
});
$('#s-q').addEventListener('input', debounce((e) => { ST.q = e.target.value.toLowerCase(); ST.render(); }, 80));
ST.pick('local');
panels.storage = { show() { ST.load(); } };

// ---------------------------------------------------------------------------------------------
// Toolbar
// ---------------------------------------------------------------------------------------------
const picker = { on: false, set(v) { this.on = v; $('#b-pick').classList.toggle('on', v); } };
$('#b-pick').addEventListener('click', () => { picker.set(!picker.on); page('pick', picker.on); if (picker.on) native('focusPage'); });
$('#b-device').addEventListener('click', () => native('device'));
$('#b-reload').addEventListener('click', () => native('reload'));
$('#b-dock').addEventListener('click', () => native('dock'));
$('#b-close').addEventListener('click', () => native('close'));
document.addEventListener('keydown', (e) => {
  if (e.metaKey && e.shiftKey && e.key.toLowerCase() === 'c') { e.preventDefault(); $('#b-pick').click(); }
  else if (e.key === 'Escape' && picker.on) { picker.set(false); page('pick', false); }
});

// ---------------------------------------------------------------------------------------------
// From Peek
// ---------------------------------------------------------------------------------------------
window.DT = {
  receive(events) {
    for (const e of events) {
      switch (e.k) {
        case 'console': C.entry(e); break;
        case 'clear': C.clear(); C.line('hint', 'Console was cleared by the page'); break;
        case 'res': N.res(e); break;
        case 'api': N.apiEvent(e); break;
        case 'picked': picker.set(false); if (e.node) { show('elements'); E.reveal(e.node); } native('focusPanel'); break;
        case 'dom': if (S.tab === 'elements') E.mutated(e.nodes); else E.stale = true; break;
        case 'perf': P.sample(e); break;
        case 'copy': copy(e.text); break;
        case 'boot': this.navigated(e); break;
      }
    }
  },
  navigated(e) {
    S.url = e.url;
    $('#where').textContent = where(e.url);
    C.navigated(e.url); N.navigated();
    E.stale = true; E.sel = 0; P.lineKey = null;
    picker.set(false);
    if (S.tab === 'elements') { page('watch', true); E.load(); }
    if (S.tab === 'perf') page('perf', true);
    if (S.tab === 'storage') ST.load();
  },
  // Called when the panel (re)connects to a page: after opening, or when the tab's page changes.
  async connected(info) {
    const off = !info || !info.web;
    $('#off').classList.toggle('on', off);
    if (off) return;
    const r = await page('attach');
    if (!r) return;
    const fresh = r.url !== S.url;
    S.url = r.url;
    $('#where').textContent = where(r.url);
    if (fresh) { C.clear(); N.clear(); E.stale = true; E.sel = 0; }
    if (info.late && S.hinted !== r.url) {
      S.hinted = r.url;
      C.line('hint', h('span', null, 'Inspect started after this page loaded, so earlier messages aren’t shown. ', h('a', { onclick: () => native('reload') }, 'Reload'), ' to capture everything.'));
    }
    if (S.tab === 'elements') { page('watch', true); if (E.stale) E.load(); }
    if (S.tab === 'perf') P.show();
    if (S.tab === 'storage') ST.load();
  },
  disconnected() { picker.set(false); },
  state(s) {
    if ('device' in s) $('#b-device').classList.toggle('on', !!s.device);
    if ('dock' in s) {
      $('#dock-line').setAttribute('d', s.dock === 'right' ? 'M3.5 14h17' : 'M14 5v14');
      $('#b-dock').title = s.dock === 'right' ? 'Dock to the bottom' : 'Dock to the right';
    }
    if (s.history) C.history = s.history.slice();
    if (s.tab) show(s.tab);
  },
  inspectAt(x, y) { page('at', x, y).then(id => { if (id) { show('elements'); E.reveal(id); } }); },
  show(name) { show(name); },
  focusConsole() { show('console'); C.input.focus(); },
};
show('console');
native('ready');
</script>
</body>
</html>
"""#
}
