# Testing approach

How AXe is tested end to end, and the rules for adding a test. Read this before writing or changing any
check. How to run the checks, and what each covers in detail, is in [playground-testing.md](playground-testing.md).

## One pool, one harness, two tiers

There is one harness (`scripts/e2e_harness.py`), one pool of checks (`scripts/e2e_pool.py`) and one entry
point (`scripts/e2e.py`). `make smoke`, `make e2e` and `make e2e-devices` all run it; they differ only in
the tier and the targets they pass.

| Tier | Holds | Run it |
|---|---|---|
| `smoke` | One pass per command, plain and in agent mode, on every kind of target. Minutes. | After a change. |
| `e2e` | Everything in `smoke`, then the checks in depth and the Swift suites. | Before a release. |

The smoke tier is always a subset of the e2e tier, on simulators and on devices. A unit test holds this
(`scripts/tests/test_e2e_harness.py`). `scripts/e2e.py --list` prints the pool: every check, its tier, the
targets it runs on and its stage.

## Rules for adding a test

1. **Add a check to the pool. Never write a new script, runner or result format.** A check is a function in
   `scripts/e2e_pool.py` with the `@check` decorator, which names it, its command, the kinds of target it
   runs on, its stage and its tier. If the harness cannot do what the check needs, extend the harness.
2. **Pick the tier by what the check is for.** One pass that shows a command works at all is `smoke`.
   Anything that goes deeper (exact values, timing, many cases, interruptions) is `e2e`.
3. **Pick the targets by where the code under test differs** (see the next section). Most checks belong on
   simulators only.
4. **Judge by what the app or the device received, not by the command's exit code**: the Playground's own
   record (`Documents/state.json`), its accessibility tree, or a capture read by the marker checker.
5. **A check that goes in depth starts the Playground afresh** on the screen it needs, so one failure cannot
   leave a state that breaks the next check.
6. **Swift suites** (`Tests/Playground*Tests.swift`, listed in `scripts/playground-suite-counts.json`) are
   e2e-tier checks on simulators. The harness runs them through `scripts/test-playground-matrix.py` and
   records one row per suite. Add a Swift case when the check needs Swift (native probes, the package's own
   types); otherwise add a pool check.
7. **Use only AXe, Apple's command-line tools (`xcrun simctl`, `xcrun devicectl`, `xcodebuild`) and Apple's
   APIs.** No third-party tool may be called from a test, the harness or a prerequisite step. If a test
   needs something only another tool offers, that feature belongs in AXe: add it there, then use it. (The
   benchmarks under `benchmarks/` compare AXe with other tools and are the one place those tools are named.)
8. **Add a unit test** in `scripts/tests/` for any change to how the harness selects, records or stops.

## Simulator or device

Prove a thing on the simulator whenever the simulator can prove it. A device is slow, personal and not
always there. Test on a device only the code that runs only for a device, and test it once.

It is the rule for any layered test: when the end component is known to work and only the part in the
middle is in doubt, test the part in the middle.

| Area | Code | Test on |
|---|---|---|
| Command parsing, gesture paths (shapes, distances, pinch scale, hold and count timing), batch planning, the agent controller, output formats | shared | simulator only |
| Folding, windowing modes, interruptions, races, long text | simulator features or shared logic | simulator only |
| Connection: CoreDevice lookup, service directory, broker, Wi-Fi tunnel | device only | device: the fundamentals |
| Touch, keys and buttons: the input session is shared with the simulator; the transport under it (the device's HID service) and mapping points to the screen as it is turned are the device's own | transport device only | device: one pass per kind of input |
| The accessibility tree: another service, a flat tree, its own parser and point lookup. Choosing the element a selector names is shared (`AccessibilityTargetResolver.choice`) | reader device only | device: one pass |
| Agent mode: the device has its own executor and names refs its own way | device only | device: one pass per agent input |
| `slider`: the plan (`SliderFrameDrag`) is shared; the device drives it with its own held-finger loop, because each of its reads costs 45 to 70 ms | driver device only | device: one pass |
| Screenshot, recording, streams, native H.264 | device only | device: one pass each |
| `rotate` | device only | device: one pass |
| `split-view` on an iPhone Duo: the command's steps are shared with the simulator; only the reading of the two halves is the device's own (`PhysicalSplitView.swift`) | both | simulator: every action; device: one pass per half, which proves its reader |

So a device run is the fundamentals, one input sweep plain and one in agent mode, the read and capture
commands, `rotate`, `device-port` and Home. The full tier adds the native H.264 stream, split view on an
iPhone Duo and, with two devices, both at once. Nothing in depth runs on a device. Before adding a device
check, find the device-only code it covers; if there is none, the check belongs on a simulator.

## Fail early on fundamentals, carry on otherwise

- **Fundamentals come first on every target, each needing the one before:** the target is ready, the
  Playground installs and starts, `describe-ui` reads it, the app's own record can be read. A target that
  fails one stops there, in seconds, and nothing else is tried on it: every other check would wait out its
  own time limit and fail the same way. Other targets carry on.
- **After the fundamentals a failure is recorded and the run goes on.** The point of a regression run is
  the whole picture.
- **`--fail-fast` (`FAIL_FAST=1` with make)** stops the whole run at the first failure, for when one is
  enough.
- **`--check <text>` and `--skip <text>` (`CHECK=` with make)** pick checks by name, in every tier and on
  every target.

## Devices are not always there

- `make e2e-devices` asks `axe doctor` about each device first. It tests those that are ready and names
  those it left out (locked, asleep, out of reach). Leaving a device out is not a failure.
- The harness calls doctor with `--restart-device-service`, so a stuck CoreDeviceService on the Mac is restarted
  instead of costing the device run. Every `devicectl` request failing for a "connected" device is the sign.
- With no device that can be tested, it exits 3 and says so. That is "no device", not "a check failed".
- Only its owner can fold or open a physical iPhone Duo. The harness reads which screen is on and tests
  that one. When a stage needs the other screen it says what to do, waits (`--posture-wait`, 120 s), and
  otherwise reports the stage as not run.
- When a device's run ends, the harness closes the Playground. A device back on its Home screen is one the
  run has finished with.

## What a run leaves

`e2e-results/<tier>-<time>/`: `summary.md` (pass or fail, a table by target and stage, the failures, what
was left out), `results.json` (every row), `commands.log` (every command the harness ran, with its exit
code and the end of its output), one log per sweep, and a screenshot for each failed check.
