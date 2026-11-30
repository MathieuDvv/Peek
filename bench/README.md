# Benchmarks

Compares Peek with Safari and Chrome for Testing on Speedometer 3.1 and on a tab stress run
(open 10, then 30, then 60 tabs of a 12 MiB page, then probe frame times in a new foreground tab).

```bash
bench/setup.sh                         # once, and after every change you want to measure
bench/run.py stress peek safari chrome --rounds 3
bench/run.py speed peek safari chrome --rounds 5
bench/run.py report                    # summarizes every saved run, grouped by power state
bench/run.py speed minimal peek --suites Perf-Dashboard --rounds 5   # one suite, against a bare WKWebView
```

`minimal` is a bare WKWebView host built by setup: when Peek is slower than Safari, it tells whether
the cost comes with WebKit or with Peek. For small differences, interleave runs and repeat an identical
configuration as a control: on one machine, drift over 20 minutes was larger than a 1 ms effect.

- **Clean profiles.** Each browser starts on a new, empty profile with extensions off. Peek runs as
  `PeekBenchmark.app` (its own bundle ID), so your everyday Peek profile is never touched. Quit Safari
  before a run; the harness refuses to start if it's open.
- **Matched settings.** Peek runs with Little Peek and the content blocker off, like the other two.
  Pass `--shipping-defaults` to measure Peek as users get it.
- **Matched viewports.** Each window is resized so the page area is `--viewport` (1280×800 by default).
  Windows are moved to the top-left first so they can grow. This needs Accessibility access for the
  terminal; `bench/run.py viewport peek safari chrome` checks it, and the report warns when viewports differ.
  Quit window managers (tilers, Stage Manager-style tools) first: they resize the windows mid-run.
- **Order.** The browser order rotates every round. Stress rounds start each browser on a fresh profile.
- **Power.** The power source and Low Power Mode are recorded with every run, and the report keeps them
  apart. `--expect-power ac` (or `battery`, `ac-lowpower`, `battery-lowpower`) refuses to run otherwise.
- **Wins.** The report calls Peek ahead or behind only with at least three runs each and no overlap
  between the two browsers' ranges. Anything else is "within noise".

Results and raw page events go to `~/Library/Caches/PeekBench/results` (set `PEEK_BENCH_DIR` to move the
work folder). Speedometer results include per-suite times; stress results include per-process memory.
