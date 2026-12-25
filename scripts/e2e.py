#!/usr/bin/env python3
"""AXe's regression checks: one pool of checks, one harness, two tiers.

  --tier smoke   (make smoke)  one pass per command, plain and in agent mode, on every kind of target at
                               once. Minutes. The check to run after a change.
  --tier e2e     (make e2e)    everything in smoke, then the checks in depth and the Swift suites of the
                               simulator matrix: interruptions, races, long text, exact coordinates,
                               captures checked frame by frame. Run before a release.

The smoke tier is a subset of the e2e tier on simulators and on devices alike. `--list` prints the pool.

Targets, by default every simulator one:
  iphone        "AXe E2E iPhone iOS <newest>"
  ipad          "AXe E2E iPad iOS <newest>"          full screen and both halves of split view
  duo           "AXe E2E Duo iOS <newest>"           outer screen, inner screen, both halves of split view
  iphone-<v>    "AXe E2E iPhone iOS <v>" on the newest older iOS runtime (also `older`)
  mirror        scripts/e2e-mirror.py: pairing, streaming, taps through the AXe Mirror app, remote builds
  mac           the commands that need no simulator
Physical devices run only when asked for, because the devices to hand are personal ones:
  --device <UDID>   (repeatable) this device
  --devices         every connected device that `axe doctor` says is ready, or those of AXE_E2E_DEVICES
                    that are (make e2e-devices); one that is locked or out of reach is left out and named

Every target starts with its fundamentals: it is ready, the Playground starts, `describe-ui` reads it and
the app's own record can be read. A target that fails one stops there, since every other check would fail
the same way. After that a failure is recorded and the run goes on, to show the whole picture; --fail-fast
stops the whole run at the first failure instead.

Usage:
  scripts/e2e.py                                   smoke, every simulator target
  scripts/e2e.py --tier e2e                        the full run
  scripts/e2e.py --tier e2e --only device --devices
  scripts/e2e.py --only iphone,duo                 some targets
  scripts/e2e.py --check rotate --check 'split-view'      only the checks whose names hold one of these
  scripts/e2e.py --tier e2e --check PlaygroundDuoSplitViewTests     one Swift suite
  scripts/e2e.py --check 'sweep:slider'            only the input-sweep rows that hold the text
  scripts/e2e.py --skip rotate                     leave checks out
  scripts/e2e.py --fail-fast                       stop at the first failure
  scripts/e2e.py --axe <payload>/axe --no-mirror   test an AXe that is already built

Environment: DEVELOPER_DIR picks the Xcode; AXE_E2E_IPHONE_UDID, AXE_E2E_IPAD_UDID and AXE_E2E_DUO_UDID
pick other simulators. Results go to e2e-results/<tier>-<time>/ (summary.md, results.json, commands.log,
one log per sweep). Exits 1 on any failure not listed in KNOWN, 2 when the full run passed but no iPhone
Duo simulator could be made, 3 when --devices found no device that can be tested now (none is connected,
or each is locked or out of reach), 130 when interrupted.

Ctrl-C stops the run once: the commands in flight end, what the run left behind is removed as `make cleanup`
removes it, and the summary is written from the checks that had finished."""
import argparse, http.server, json, os, signal, sys, threading, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e2e_cleanup
import e2e_harness as harness
import e2e_pool as pool
from e2e_harness import E2E, SMOKE, POOL, ROOT, Selection, Results, Target, Mac, Stopped, STOP, run, must


def list_pool():
    print('| Tier | Targets | Stage | Check |\n|---|---|---|---|')
    for check in POOL.values():
        role = ' (arranges the stage)' if check.setup and check.stages != (harness.FUNDAMENTALS,) else ''
        print(f'| {check.tier} | {", ".join(check.on)} | {", ".join(check.stages)} | {check.name}{role} |')
    print('| smoke | mirror | mirror | every check of scripts/e2e-mirror.py |')
    for name in harness.suite_names():
        print(f'| e2e | simulators | suites | {name} |')
    print('\nThe input sweeps record one row per input; `--check sweep:<text>` picks rows.')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--tier', choices=[SMOKE, E2E], default=SMOKE)
    parser.add_argument('--axe', help='the axe to test (default: build it here)')
    parser.add_argument('--device', action='append', default=[], help='also check this physical device (repeatable)')
    parser.add_argument('--devices', action='store_true', help='also check every connected physical device')
    parser.add_argument('--only', default='', help='comma-separated targets: iphone, ipad, duo, iphone-<version> (or older), mirror, mac, device')
    parser.add_argument('--check', action='append', default=[], metavar='TEXT', help='only checks whose names hold this text (repeatable)')
    parser.add_argument('--skip', action='append', default=[], metavar='TEXT', help='leave out checks whose names hold this text (repeatable)')
    parser.add_argument('--fail-fast', action='store_true', help='stop the whole run at the first failure')
    parser.add_argument('--posture-wait', type=int, default=120, metavar='SECONDS',
                        help='how long to wait for a physical iPhone Duo to be folded or opened when asked (0: never ask)')
    parser.add_argument('--no-mirror', action='store_true', help='skip the AXe Mirror e2e (it needs the internet)')
    parser.add_argument('--no-suites', action='store_true', help='skip the Swift suites of the simulator matrix')
    parser.add_argument('--list', action='store_true', help='print the pool and exit')
    parser.add_argument('--out', help='results folder (default: e2e-results/<tier>-<time>)')
    args = parser.parse_args()
    if args.list:
        return list_pool()
    selection = Selection(args.tier, args.check, args.skip, args.fail_fast)
    known = [name.lower() for name in [*POOL, *harness.suite_names(), 'mirror']]
    unknown = [text for text in args.check if not text.lower().startswith('sweep:') and not any(text.lower() in name for name in known)]
    if unknown:
        sys.exit('No check is named like ' + ', '.join(unknown) + '. `scripts/e2e.py --list` prints the pool.')
    wanted = [w for w in args.only.split(',') if w]

    def picked(name):
        return not wanted or any(name == w or (w == 'device' and name.startswith('device-'))
                                 or (w == 'older' and name.startswith('iphone-')) for w in wanted)

    harness.CACHE.mkdir(parents=True, exist_ok=True)
    out = Path(args.out or ROOT / 'e2e-results' / time.strftime(f'{args.tier}-%Y%m%dT%H%M%S')).resolve()
    out.mkdir(parents=True, exist_ok=True)
    harness.LOG['file'] = open(out / 'commands.log', 'a')
    idle = harness.cpu_idle()
    if idle < 50:
        print(f'Warning: the Mac is busy ({100 - idle:.0f}% of its processors in use); timing-sensitive checks '
              'may fail.', flush=True)
    os.environ['DEVELOPER_DIR'] = os.environ.get('DEVELOPER_DIR') or run(['xcode-select', '-p']).stdout.strip()
    with_mirror = picked('mirror') and not args.no_mirror and selection.named('mirror')
    chosen = harness.simulators(picked)
    if chosen:
        held = [device['name'] for _, device in e2e_cleanup.quarantines(e2e_cleanup.simulators())
                if device and device['udid'] in chosen.values()]
        if held:
            sys.exit('Input is quarantined on ' + ', '.join(held) + ' from an earlier run, so every input check '
                     'would be refused. Run `make cleanup`, then run this again.')
        hub = Path(os.environ['DEVELOPER_DIR']).parent / 'Applications/DeviceHub.app'
        if hub.is_dir():
            run(['open', '-g', hub])

    axe = str(Path(args.axe).resolve()) if args.axe else harness.build_axe(args.tier, out)
    devices, unavailable = list(args.device), {}
    if args.devices:
        ready, unavailable = harness.connected_devices(axe)
        for name, why in unavailable.items():
            print(f'Leaving out {name}: {why}', flush=True)
        devices += [udid for udid in ready if udid not in devices]
        if not devices:
            print('No physical device can be tested now, so no device check ran. This is not a failed check: '
                  'connect and unlock an iPhone or iPad, then run this again.', file=sys.stderr)
            sys.exit(3)
    devices = [udid for udid in devices if picked('device-' + udid[:8])]
    playground = harness.build_playground('simulator', ['CODE_SIGNING_ALLOWED=NO']) if chosen or with_mirror else None
    device_app = None
    if devices:
        extra = ['-allowProvisioningUpdates'] if os.environ.get('AXE_E2E_ALLOW_PROVISIONING_UPDATES') == '1' else []
        device_app = harness.build_playground('device', extra)
    viewer = harness.build_mirror_viewer() if with_mirror else None
    checker = harness.build_checker() if args.tier == E2E else None
    results = Results(out, selection)
    results.posture_wait = args.posture_wait
    stub = http.server.ThreadingHTTPServer(('127.0.0.1', 0), harness.Stub)
    threading.Thread(target=stub.serve_forever, daemon=True).start()
    stub_url = f'http://127.0.0.1:{stub.server_address[1]}'

    targets = [Target(results, axe, name, udid, 'older' if name.startswith('iphone-') else name, app=playground,
                      checker=checker, stub_url=stub_url) for name, udid in chosen.items()]
    targets += [Target(results, axe, 'device-' + udid[:8], udid, 'device', device=True, app=device_app, checker=checker)
                for udid in devices]
    print(f'AXe {must([axe, "--version"]).strip()}  Xcode {os.environ["DEVELOPER_DIR"]}  tier {args.tier}', flush=True)
    for target in targets:
        print(f'  {target.name:14} {target.udid}', flush=True)
    harness.boot_together(axe, [t.udid for t in targets if not t.device] + (harness.mirror_simulators() if with_mirror else []))
    started = time.time()
    # Daemon threads: a second Ctrl-C, during the tidy-up, leaves at once.
    threads = [threading.Thread(target=t.go, args=(pool.PLANS[t.kind], pool.fundamentals(t.kind)), daemon=True) for t in targets]
    if with_mirror:
        threads.append(threading.Thread(target=harness.mirror, args=(results, axe, playground, viewer), daemon=True))
    terminated = []

    def terminate(*_):
        terminated.append(True)
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, terminate)
    interrupted = False
    try:
        for thread in threads:
            thread.start()
        mac = Mac(results, axe, [t.udid for t in targets if not t.device]) if picked('mac') else None
        if mac:
            mac.go()
        for thread in threads:
            thread.join()
        if mac and args.tier == E2E and not STOP.is_set():
            mac.go('viewer')
        together = pool.Devices(results, [t for t in targets if t.device and t.ready])
        if len(together.devices) >= 2 and not STOP.is_set():
            together.checks('depth')
        if args.tier == E2E and not args.no_suites and not STOP.is_set():
            # A check above that left input quarantined must not fail every suite on that simulator too.
            for path, device in e2e_cleanup.quarantines(e2e_cleanup.simulators()):
                if device and device['udid'] in chosen.values():
                    results.say(device['name'], 'input was left quarantined; shutting the simulator down and clearing it')
                    run(['xcrun', 'simctl', 'shutdown', device['udid']])
                    os.remove(path)
            harness.matrix(results, axe, {kind: udid for kind, udid in chosen.items() if kind in pool.NEWEST}, out)
        if STOP.is_set():
            raise Stopped()
    except (KeyboardInterrupt, Stopped):
        interrupted = not harness.FIRST_FAILURE.is_set()
        STOP.set()
        print('\nStopping: ending the commands in flight and tidying up. Ctrl-C again leaves at once.', flush=True)
        harness.stop_children(nudge=bool(terminated) or not interrupted)
        for thread in threads:
            if thread.is_alive():
                thread.join(20)
        e2e_cleanup.clean()
    stub.shutdown()
    code = harness.report(results, {t.name: t.udid for t in targets}, time.time() - started, interrupted,
                          stopped_early=harness.FIRST_FAILURE.is_set(), tier=args.tier, unavailable=unavailable)
    if not code and args.tier == E2E and picked('duo') and 'duo' not in chosen and (not wanted or 'duo' in wanted):
        print('No iPhone Duo simulator could be made on the installed runtimes, so the Duo was not tested.', file=sys.stderr)
        code = 2
    sys.exit(code)


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:       # stopped while building, before any check ran
        sys.exit(130)
