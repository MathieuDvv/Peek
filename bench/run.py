#!/usr/bin/env python3
"""Peek vs Safari vs Chrome: Speedometer 3.1 and a 10/30/60-tab stress run.

Run bench/setup.sh once first. Typical use:

    bench/run.py speed peek safari chrome --rounds 5
    bench/run.py stress peek safari chrome --rounds 3
    bench/run.py report                      # every saved run
    bench/run.py report results/stress-*.json

Every invocation starts each browser on a fresh, empty profile with extensions off, matches their
page viewports (needs Accessibility access for the terminal), rotates the browser order each round,
and records the power source and Low Power Mode so the two can be compared separately.
"""
import argparse
import ctypes
from functools import partial
import glob
import http.server
import json
import math
import os
from pathlib import Path
import shutil
import signal
import statistics
import subprocess
import sys
import threading
import time
from urllib.parse import parse_qs, urlencode, urlsplit

BENCH = Path(__file__).resolve().parent
WORK = Path(os.environ.get('PEEK_BENCH_DIR', Path.home() / 'Library/Caches/PeekBench'))
RESULTS = WORK / 'results'
APPS = {
    'peek': WORK / 'PeekBenchmark.app',
    'chrome': WORK / 'chrome-mac-arm64/Google Chrome for Testing.app',
    'safari': Path('/Applications/Safari.app'),
    'minimal': WORK / 'MinimalHost.app',
}
EVENTS = []
EVENT_LOG = None  # raw page reports for the current invocation, next to its results
LOCK = threading.Lock()
PORT = 45771

# Injected into Speedometer's page: reports the score, the per-suite times and what the page saw.
MONITOR = """<script>
const benchRun = new URLSearchParams(location.search).get('run');
const benchStarted = performance.now();
let hiddenTransitions = 0;
let sentResult = false;
document.addEventListener('visibilitychange', () => { if (document.hidden) hiddenTransitions++; });
function postBench(data) {
  navigator.sendBeacon('/report', JSON.stringify({kind:'speedometer', run:benchRun,
    viewport:[innerWidth,innerHeight], hidden:document.hidden, hiddenTransitions,
    wallMs:Math.round(performance.now()-benchStarted), ua:navigator.userAgent, ...data}));
}
function suiteTimes() {
  const metrics = Object.values(globalThis.benchmarkClient?.metrics || {});
  return Object.fromEntries(metrics.filter(m => !m.name.includes('/') && !m.name.startsWith('Iteration-'))
    .map(m => [m.name, Math.round(m.mean * 100) / 100]));
}
window.addEventListener('load', () => {
  postBench({phase:'loaded'});
  const number = document.querySelector('#result-number');
  new MutationObserver(() => {
    const score = number.textContent.trim();
    if (!score || sentResult) return;
    sentResult = true;
    postBench({phase:'result', score, suites:suiteTimes(),
               confidence:document.querySelector('#confidence-number').textContent.trim()});
  }).observe(number, {childList:true, subtree:true, characterData:true});
});
</script>"""


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, fmt, *values):
        if ' 404 ' in ' '.join(str(v) for v in values) and not any('favicon.ico' in str(v) for v in values):
            print('HTTP', fmt % values, flush=True)

    def send_bytes(self, data, kind):
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', len(data))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == '/viewport.html':
            self.send_bytes((BENCH / 'viewport.html').read_bytes(), 'text/html; charset=utf-8')
        elif path == '/stress.html':
            params = parse_qs(urlsplit(self.path).query)
            record({'kind': 'stress', 'run': params['run'][0], 'tab': params['tab'][0], 'phase': 'request'})
            self.send_bytes((BENCH / 'stress.html').read_bytes(), 'text/html; charset=utf-8')
        elif path == '/speedometer31/':
            page = (WORK / 'speedometer31/index.html').read_text().replace('</head>', MONITOR + '</head>')
            self.send_bytes(page.encode(), 'text/html; charset=utf-8')
        else:
            super().do_GET()

    def do_POST(self):
        if self.path != '/report':
            self.send_error(404)
            return
        n = int(self.headers['Content-Length'])
        if not 0 < n < 262144:
            self.send_error(400)
            return
        record(json.loads(self.rfile.read(n)))
        self.send_response(204)
        self.end_headers()


class Server(http.server.ThreadingHTTPServer):
    request_queue_size = 200


def record(data):
    data['received'] = time.monotonic()
    with LOCK:
        EVENTS.append(data)
        if EVENT_LOG:
            with EVENT_LOG.open('a') as log:
                log.write(json.dumps(data) + '\n')


def events(run, phase):
    with LOCK:
        return [e for e in EVENTS if e.get('run') == run and e.get('phase') == phase]


def wait_for(predicate, timeout=15):
    end = time.monotonic() + timeout
    while True:
        result = predicate()
        if result or time.monotonic() > end:
            return result or None
        time.sleep(.05)


def url(path, **qs):
    return f'http://127.0.0.1:{PORT}/{path}?' + urlencode(qs)


def stress_url(run, tab, probe=False):
    return url('stress.html', run=run, tab=tab, **({'probe': 1} if probe else {}))


# MARK: Environment

def power_state():
    batt = subprocess.run(['/usr/bin/pmset', '-g', 'batt'], capture_output=True, text=True).stdout
    settings = subprocess.run(['/usr/bin/pmset', '-g'], capture_output=True, text=True).stdout
    low = next((line.split()[-1] == '1' for line in settings.splitlines() if 'lowpowermode' in line), False)
    return {'source': 'ac' if 'AC Power' in batt else 'battery', 'lowPower': low}


def power_label(power):
    return f"{power['source']}{'-lowpower' if power['lowPower'] else ''}"


def environment():
    def out(*cmd):
        return subprocess.run(cmd, capture_output=True, text=True).stdout.strip()
    rev = APPS['peek'] / 'Contents/Resources/bench-revision.txt'
    chrome_plist = APPS['chrome'] / 'Contents/Info.plist'
    return {
        'macOS': out('/usr/bin/sw_vers', '-productVersion'),
        'machine': out('/usr/sbin/sysctl', '-n', 'hw.model'),
        'peekRevision': rev.read_text().strip() if rev.exists() else None,
        'safari': out('/usr/bin/defaults', 'read', '/Applications/Safari.app/Contents/Info', 'CFBundleShortVersionString'),
        'chrome': out('/usr/bin/defaults', 'read', str(chrome_plist.with_suffix('')), 'CFBundleShortVersionString')
                  if chrome_plist.exists() else None,
        'power': power_state(),
    }


# MARK: Browsers

def is_browser(app, command):
    if app == 'peek':
        return 'PeekBenchmark.app/Contents/MacOS/' in command
    if app == 'minimal':
        return 'MinimalHost.app/Contents/MacOS/' in command
    if app == 'safari':
        return command.endswith('/Safari.app/Contents/MacOS/Safari')
    return command.endswith('/Contents/MacOS/Google Chrome for Testing')


def process_rows():
    rows = []
    for line in subprocess.check_output(['/bin/ps', '-axo', 'pid=,ppid=,rss=,comm='], text=True).splitlines():
        if line.strip():
            pid, ppid, rss, command = line.strip().split(None, 3)
            rows.append((int(pid), int(ppid), int(rss), command))
    return rows


def browser_pid(app):
    roots = [pid for pid, _, _, command in process_rows() if is_browser(app, command)]
    return roots[0] if len(roots) == 1 else None


class Session:
    """One browser on a fresh profile for the length of this invocation."""

    def __init__(self, app, stamp, args):
        self.app, self.args = app, args
        self.profile = WORK / 'profiles' / stamp / app
        if self.profile.exists():
            shutil.rmtree(self.profile)
        self.profile.mkdir(parents=True)
        self.started = False
        self.viewport = None

    def launch_command(self, urls, initial):
        command = ['/usr/bin/open']
        if initial and self.app != 'safari':
            command += ['-n']
        command += ['-a', str(APPS[self.app])]
        if initial and self.app in ('peek', 'safari', 'minimal'):
            command += ['--env', 'CFFIXED_USER_HOME=' + str(self.profile)]
        if initial and self.app == 'chrome':
            return command + ['--args', '--user-data-dir=' + str(self.profile), '--no-first-run',
                              '--no-default-browser-check', '--disable-extensions',
                              '--disable-background-networking',
                              # Chrome for Testing puts an "only for automated testing" bar on some tabs
                              # and not others, which changes the page height from tab to tab.
                              '--disable-infobars',
                              f'--window-size={self.args.viewport[0]},{self.args.viewport[1] + 100}'] + urls
        command += urls
        if initial and self.app == 'peek':
            command += ['--args', '-quickPeekShortcut', 'off']
            if not self.args.shipping_defaults:
                # Match the other two: links open as tabs and no content blocker.
                command += ['-littlePeek', 'NO', '-blockerEnabled', 'NO']
        if initial and self.app == 'safari':
            command += ['--args', '-ApplePersistenceIgnoreState', 'YES']
        return command

    def open(self, urls):
        urls = urls if isinstance(urls, list) else [urls]
        subprocess.run(self.launch_command(urls, initial=not self.started), check=True, timeout=30)
        self.started = True

    def ensure_ready(self, stamp):
        if self.started:
            return
        if browser_pid(self.app):
            sys.exit(f'{self.app} is already running. Quit it first so it starts on a clean profile.')
        probe = f'{stamp}-{self.app}-startup'
        self.open(stress_url(probe, 'startup', probe=True))
        if not wait_for(lambda: events(probe, 'frames'), 30):
            sys.exit(f'{self.app} did not load the startup page')
        self.viewport = self.match_viewport(stamp)
        time.sleep(2)
        self.idle_frames = events(probe, 'frames')[-1]['frames']

    def match_viewport(self, stamp):
        """Resizes the window so the page area is the target size, whatever the browser chrome takes.

        Measures with a page that reports its size after every resize, in a second tab so every
        browser shows its tab bar from here on (Safari hides it with one tab). A bar can belong to one
        tab only, so the result is confirmed in a fresh tab."""
        width, height = self.args.viewport
        helper, pid = WORK / 'window', browser_pid(self.app)
        final = None
        for check in range(3):
            run = f'{stamp}-{self.app}-viewport-{time.monotonic_ns()}'
            self.open(url('viewport.html', run=run))
            latest = lambda: (events(run, 'viewport') or [{}])[-1].get('viewport')
            if not wait_for(latest, 15):
                print(f'VIEWPORT {self.app}: the viewport page did not report', flush=True)
                return None
            if latest() == [width, height] and check > 0:
                return latest()
            for _ in range(4):
                vw, vh = latest()
                if (vw, vh) == (width, height):
                    break
                # The window may not be visible to Accessibility for a moment after launch.
                current = wait_for(lambda: (r := subprocess.run([str(helper), str(pid)], capture_output=True,
                                                               text=True)).returncode == 0 and r.stdout, 10)
                if not current:
                    print(f'VIEWPORT {self.app}: cannot read the window size; page is {vw}x{vh}', flush=True)
                    return [vw, vh]
                ww, wh = map(int, current.split())
                subprocess.run([str(helper), str(pid), str(ww + width - vw), str(wh + height - vh)],
                               capture_output=True)
                wait_for(lambda: latest() != [vw, vh], 3)
                time.sleep(.3)
            final = latest()
        print(f'VIEWPORT {self.app}: page is {final[0]}x{final[1]}, wanted {width}x{height}', flush=True)
        return final

    def quit(self):
        if not self.started:
            return
        if self.app == 'safari':
            subprocess.run(['/usr/bin/osascript', '-e', 'quit app "Safari"'], capture_output=True)
        elif pid := browser_pid(self.app):
            os.kill(pid, signal.SIGTERM)
        wait_for(lambda: browser_pid(self.app) is None, 20)
        self.started = False


# MARK: Memory

def sample(app, phase):
    rows = process_rows()
    roots = {pid for pid, _, _, command in rows if is_browser(app, command)}
    if len(roots) != 1:
        raise RuntimeError(f'Expected exactly one benchmark process for {app}, got {roots}')
    api = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
    responsible = api.responsibility_get_pid_responsible_for_pid
    responsible.argtypes, responsible.restype = [ctypes.c_int], ctypes.c_int
    rusage = api.proc_pid_rusage
    rusage.argtypes, rusage.restype = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p], ctypes.c_int
    tracked = set(roots)
    for _ in range(4):
        for pid, ppid, _, command in rows:
            if ppid in tracked or ('/WebKit.framework/' in command and responsible(pid) in roots):
                tracked.add(pid)
    details = []
    for pid, _, rss, command in rows:
        if pid not in tracked:
            continue
        # Darwin rusage_info_v0 starts with a 16-byte UUID, then phys_footprint is the 10th uint64 field.
        usage = (ctypes.c_uint64 * 12)()
        ok = rusage(pid, 0, ctypes.byref(usage)) == 0
        details.append({'pid': pid, 'rssMiB': round(rss / 1024, 2),
                        'footprintMiB': round(usage[9] / 1048576, 2) if ok else None,
                        'process': Path(command).name})
    values = [d['footprintMiB'] for d in details]
    return {'phase': phase, 'app': app, 'processes': details,
            'footprintMiB': round(sum(values), 1) if all(v is not None for v in values) else None}


def percentile(data, fraction):
    data = sorted(data)
    return round(data[max(0, math.ceil(len(data) * fraction) - 1)], 1)


# MARK: Runs

def run_speed(session, run):
    params = {'run': run, 'startAutomatically': 1}
    if session.args.suites:
        params['suites'] = session.args.suites
    session.open(url('speedometer31/', **params))
    if not wait_for(lambda: events(run, 'loaded'), 30):
        return {'error': 'Speedometer did not load'}
    result = wait_for(lambda: events(run, 'result'), 300)
    if not result:
        return {'error': 'no result'}
    r = result[0]
    return {'score': float(r['score']), 'confidence': r.get('confidence'), 'suites': r.get('suites', {}),
            'viewport': r['viewport'], 'hidden': r['hidden'], 'hiddenTransitions': r['hiddenTransitions'],
            'wallMs': r['wallMs']}


def run_stress(session, run):
    app = session.app
    baseline = sample(app, 'baseline')
    steps, previous = [], 0
    for count in (10, 30, 60):
        number = count - previous
        in_batch = lambda e: e['tab'].isdigit() and previous < int(e['tab']) <= count
        began = time.monotonic()
        record({'kind': 'stress', 'run': run, 'tab': f'{count}-batch', 'phase': 'sent'})
        session.open([stress_url(run, tab) for tab in range(previous + 1, count + 1)])
        wait_for(lambda: len({e['tab'] for e in events(run, 'loaded') if in_batch(e)}) >= number, 60)
        arrivals = {e['tab']: e for e in reversed(events(run, 'loaded')) if in_batch(e)}
        front = arrivals.get(str(count))
        probe = f'{count}-probe'
        probe_sent = time.monotonic()
        session.open(stress_url(run, probe, probe=True))
        first_frame = wait_for(lambda: next((e for e in events(run, 'first-frame') if e['tab'] == probe), None), 15)
        frames = wait_for(lambda: next((e for e in events(run, 'frames') if e['tab'] == probe), None), 20)
        time.sleep(2)
        memory = sample(app, count)
        steps.append({
            'tabs': count, 'newTabs': number, 'loaded': len(arrivals),
            'batchMs': round((max(e['received'] for e in arrivals.values()) - began) * 1000) if arrivals else None,
            'frontTabMs': round((front['received'] - began) * 1000) if front else None,
            'probeFirstFrameMs': round((first_frame['received'] - probe_sent) * 1000) if first_frame else None,
            'frameP95Ms': percentile(frames['frames'], .95) if frames else None,
            'frameMaxMs': round(max(frames['frames']), 1) if frames else None,
            'viewport': front['viewport'] if front else None,
            'addedMiB': round(memory['footprintMiB'] - baseline['footprintMiB'], 1)
                        if memory['footprintMiB'] is not None and baseline['footprintMiB'] is not None else None,
            'memory': memory,
        })
        print('STRESS', app, json.dumps({k: v for k, v in steps[-1].items() if k != 'memory'}), flush=True)
        previous = count
    return {'baseline': baseline, 'idleFrameP95Ms': percentile(session.idle_frames, .95), 'steps': steps,
            'errors': len(events(run, 'error'))}


def bench(args):
    missing = [app for app in args.apps if not APPS[app].exists()]
    if missing:
        sys.exit(f'Missing {", ".join(missing)}. Run bench/setup.sh first.')
    if args.expect_power:
        actual = power_label(power_state())
        if actual != args.expect_power:
            sys.exit(f'Power state is {actual}, expected {args.expect_power}.')
    os.chdir(WORK)
    Handler.extensions_map = {**Handler.extensions_map, '.mjs': 'text/javascript'}
    server = Server(('127.0.0.1', PORT), partial(Handler, directory=str(WORK)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    stamp = str(int(time.time()))
    global EVENT_LOG
    RESULTS.mkdir(parents=True, exist_ok=True)
    EVENT_LOG = RESULTS / f'events-{stamp}.jsonl'
    sessions = {app: Session(app, stamp, args) for app in args.apps}
    env = environment()
    runs = []
    if args.mode == 'viewport':
        try:
            for app in args.apps:
                sessions[app].ensure_ready(stamp)
                print('VIEWPORT', app, 'x'.join(map(str, sessions[app].viewport or ['?'])), flush=True)
        finally:
            for session in sessions.values():
                session.quit()
        return
    try:
        for round_index in range(args.rounds):
            shift = round_index % len(args.apps)
            for app in args.apps[shift:] + args.apps[:shift]:
                session = sessions[app]
                session.ensure_ready(stamp)
                run = f'{stamp}-{app}-{args.mode}-{round_index + 1}'
                viewport = session.viewport
                if args.mode == 'speed':
                    result = run_speed(session, run)
                    print('SPEED', app, result.get('score', result.get('error')), flush=True)
                else:
                    result = run_stress(session, run)
                    if not args.reuse_browsers:
                        session.quit()
                        session.__init__(app, f'{stamp}-{round_index + 1}', args)
                runs.append({'app': app, 'round': round_index + 1, 'power': power_state(),
                             'windowViewport': viewport, **result})
    finally:
        for session in sessions.values():
            if not args.keep_open:
                session.quit()
        RESULTS.mkdir(parents=True, exist_ok=True)
        out = RESULTS / f'{args.mode}-{power_label(env["power"])}-{stamp}.json'
        out.write_text(json.dumps({'mode': args.mode, 'environment': env, 'viewport': args.viewport,
                                   'suites': args.suites,
                                   'shippingDefaults': args.shipping_defaults, 'runs': runs}, indent=2) + '\n')
        print('Saved', out)
    report([out])


# MARK: Report

def spread(values):
    values = [v for v in values if v is not None]
    if not values:
        return None
    return {'n': len(values), 'median': round(statistics.median(values), 2), 'min': min(values), 'max': max(values)}


def describe(s, unit=''):
    if not s:
        return '—'
    return f"{s['median']}{unit} (n={s['n']}, {s['min']}–{s['max']})"


def verdict(peek, other, higher_is_better):
    """A win only counts when every Peek run beats every run of the other browser."""
    if not peek or not other or peek['n'] < 3 or other['n'] < 3:
        return 'too few runs'
    if higher_is_better:
        if peek['min'] > other['max']: return 'Peek ahead'
        if peek['max'] < other['min']: return 'Peek behind'
    else:
        if peek['max'] < other['min']: return 'Peek ahead'
        if peek['min'] > other['max']: return 'Peek behind'
    return 'within noise'


def report(paths):
    groups = {}
    for path in paths:
        data = json.loads(Path(path).read_text())
        key = (data['mode'], power_label(data['environment']['power']), data.get('shippingDefaults', False))
        groups.setdefault(key, []).append(data)
    for (mode, power, shipping), datasets in sorted(groups.items()):
        runs = [r for d in datasets for r in d['runs'] if 'error' not in r]
        apps = sorted({r['app'] for r in runs}, key=['peek', 'minimal', 'safari', 'chrome'].index)
        revisions = sorted({d['environment'].get('peekRevision') or '?' for d in datasets})
        print(f"\n== {mode} · {power}{' · shipping defaults' if shipping else ''} · Peek {', '.join(revisions)}")
        metrics = []
        if mode == 'speed':
            metrics.append(('Speedometer score', lambda r: r['score'], True, ''))
            suites = sorted({s for r in runs for s in r.get('suites', {}) if s not in ('Score', 'Geomean')})
            for suite in suites:
                metrics.append((f'  {suite}', lambda r, s=suite: r.get('suites', {}).get(s), False, ' ms'))
            viewports = {r['app']: tuple(r['viewport']) for r in runs}
        else:
            for count in (10, 30, 60):
                pick = lambda field, c=count: (lambda r: next((s[field] for s in r['steps'] if s['tabs'] == c), None))
                metrics += [(f'{count} tabs · batch loaded', pick('batchMs'), False, ' ms'),
                            (f'{count} tabs · front tab loaded', pick('frontTabMs'), False, ' ms'),
                            (f'{count} tabs · memory added', pick('addedMiB'), False, ' MiB'),
                            (f'{count} tabs · frame p95', pick('frameP95Ms'), False, ' ms')]
            metrics.append(('idle frame p95', lambda r: r['idleFrameP95Ms'], False, ' ms'))
            viewports = {r['app']: tuple(r['steps'][-1]['viewport'] or ()) for r in runs}
        if len(set(viewports.values())) > 1:
            print('  ! viewports differ:', ', '.join(f'{a} {"x".join(map(str, v))}' for a, v in viewports.items()))
        for name, get, higher, unit in metrics:
            stats = {app: spread([get(r) for r in runs if r['app'] == app]) for app in apps}
            cells = [f"{app}: {describe(stats[app], unit)}" for app in apps]
            verdicts = [f"vs {app}: {verdict(stats.get('peek'), stats[app], higher)}" for app in apps if app != 'peek']
            print(f"{name:<34} " + ' | '.join(cells) + ('  →  ' + '; '.join(verdicts) if verdicts else ''))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('mode', choices=['speed', 'stress', 'viewport', 'report'])
    parser.add_argument('targets', nargs='*', help='browsers (peek safari chrome), or result files for report')
    parser.add_argument('--rounds', type=int, default=3)
    parser.add_argument('--viewport', type=int, nargs=2, default=[1280, 800], metavar=('W', 'H'))
    parser.add_argument('--expect-power', choices=['ac', 'battery', 'ac-lowpower', 'battery-lowpower'],
                        help='refuse to run unless the Mac is in this power state')
    parser.add_argument('--shipping-defaults', action='store_true',
                        help="run Peek with its user-facing defaults (Little Peek, content blocker)")
    parser.add_argument('--reuse-browsers', action='store_true',
                        help='keep one browser session across stress rounds instead of a fresh profile each round')
    parser.add_argument('--keep-open', action='store_true')
    parser.add_argument('--suites', help='Speedometer suites to run, comma-separated (default: all)')
    args = parser.parse_args()
    if args.mode == 'report':
        report(args.targets or sorted(glob.glob(str(RESULTS / '*.json'))))
        return
    unknown = [t for t in args.targets if t not in APPS]
    if unknown or not args.targets:
        parser.error(f'choose browsers from {", ".join(APPS)}')
    args.apps = args.targets
    bench(args)


if __name__ == '__main__':
    main()
