# Repeatable simulator checks

The Playground is a normal app. Swift Testing calls the real AXe CLI and checks app state, accessibility, contacts and callbacks after real input. XCUITest does not send the input. The app has no injected test state.

Duo checks cover device support. SimUse checks cover the optional agent interface. Raw accessibility and coordinate commands remain available.

## Build inputs

Use the tracked XcodeGen definition, `AxePlaygroundApp/project.yml`. Generated projects and test packages stay under the new result directory. Install XcodeGen first.

Supply the exact built AXe payload with its matching frameworks and resources. The runner does not rebuild AXe. It records all payload file hashes and links and requires them to stay unchanged. This binds a run to those bytes; it does not prove that an arbitrary executable matches the checkout.

The runner builds the normal Playground once, then copies and builds the exact current test sources once. `checks/source-pins.json` records Package.swift and copied source hashes. `checks/proposal-source-pins.json` records current source origins and the runner/config/count/parser hashes. These files are inputs, not build or test results.

Native state and held-input probes compile against the supplied payload's `Frameworks` directory. The default compiler is the selected Xcode; the default private headers are `Packages/IDBKit/PrivateHeaders`. Set `AXE_TEST_HOST_DEVELOPER_DIR` and `AXE_TEST_IDB_SOURCE` when the matching inputs are elsewhere. The runner records their paths and hashes. Missing inputs fail before the affected case. It does not choose another compiler or runtime.

## Software keyboard prerequisite

Keyboard-observation tests require a visible software keyboard on the selected simulator. Text focus alone does not prove this. Accessibility key frames outside the current app bounds do not prove that the keys are visible.

Before these checks, use the normal Device Hub controls for each test simulator:

1. Select the target simulator and turn hardware keyboard input off.
2. Open the normal Playground page and focus its text field.
3. Confirm that the software keyboard is visible inside the simulator screen. Use the normal Dismiss control and focus the field again if needed.
4. Run the unchanged keyboard checks. Keep their visibility and cache assertions.

FlowDeck is an optional way to set the same prerequisite. It is not a test dependency:

```sh
DEVELOPER_DIR=/absolute/path/to/Xcode.app/Contents/Developer \
flowdeck simulator keyboard hardware off --simulator SIMULATOR_UUID --json
```

Use normal simulator controls. Do not inject app state, guess stored preferences, force detector output or relax tests to prepare the device. A prerequisite change and a passing focused repeat do not change an earlier failed full-run result.


## Fast regression check

After a change, check that nothing is broken with one command in a few minutes:

```sh
make smoke
make smoke DEVICE=<HARDWARE UDID>     # also a physical device; repeat DEVICE values for more
```

`make smoke` runs `scripts/smoke.py`. It exercises every AXe command once, plain and in agent mode, on every kind of simulator at the same time. Each target runs in its own thread on a simulator that stays booted between runs:

- iPhone: the input sweep (see "One sweep for every context"), then the other commands: `describe-ui`, `displays`, `doctor`, `screenshot`, `record-video`, `stream-video`, `settings` (it changes the appearance and changes it back), `clipboard`, `serve`, `batch`, `agent` (against a local stand-in for TypeSafe, so no key is needed), `rotate`, `button home`, `device-port`. Last comes `shutdown`, after which it boots the simulator again.
- iPad: the same, then the sweep in split view beside Settings: plain in the left half (`split-view left`), then plain and agent mode in the right half (`swap`).
- iPhone Duo: the sweep on the outer screen and on the inner screen, then in split view in landscape: plain in the left half and both modes in the right half (`hinge`, `split-view left` and `swap`), and the other commands on the inner screen.
- An iPhone on the newest older iOS runtime, for example "AXe E2E iPhone iOS 26.5": the sweep and the readers. The script creates this simulator when it is missing.
- AXe Mirror: the whole `scripts/e2e-mirror.py`, about five minutes, which covers `remote` (pairing, streaming, taps through the app, and installing builds). It needs the internet; `--no-mirror` skips it. The build list and the fetch have a check of their own, `scripts/e2e-mirror-builds.py`, about ten minutes, run by hand after a change to either: groups, three builds to a group and the order menu, the question before a large download, the fetch's progress and Cancel, a failed fetch carried on by Try Again and one cut short by closing the app, the storage refusal and question, where a failure is said, and what the app says when iOS never fetches a build it was offered (a simulator never does) and when a caller connects for it and hangs up. It builds the app signed to run locally, because the relaunch step needs the app's Keychain.
- The Mac: `list-simulators`, `list-devices`, `init`, `remote devices` and `remote builds`.

It uses the same dedicated simulators as `make e2e`, turns each screen upright before its sweep (a short screen in landscape hides part of the Controls page, and AXe rightly refuses an element that is off screen), and ends each split view as `PlaygroundPadWindowTests` does: Settings in the left half when the Playground fills the screen from the right, then Settings closed. iPadOS keeps a closed app's window place, and Settings kept in the right half comes back beside the Playground at its next tiling, which that suite does not expect. A physical device runs only when named, because the devices to hand are personal ones. On a device it runs the sweep and the read-only commands and presses Home. On a physical iPhone Duo whose inner screen is in use it also puts the Playground and Settings side by side and sweeps the right half in both modes and the left half in plain mode, turning a phone held upright to landscape and back; split view is app layout, not a setting. It never changes a setting, locks or shuts a device down. The Playground must be installable on it, as for `make e2e-devices`. AXe is built first (the SwiftPM debug build), unless `--axe <path>` names one to test. The Playground and the AXe Mirror app are built once for each change to their sources and kept in `e2e-results/smoke-cache/`. `--only iphone,duo` runs some targets; `older` names whichever older-runtime iPhone it picks.

A run that finds any of its simulators shut down boots them all first, at the same time, and waits for the Mac to settle before any check starts: until the processors have been at least half idle on three readings in a row, or five minutes. Six simulators booting together keep an 18-core Mac busy for about two and a half minutes, and a simulator that is still starting up answers slowly however idle the Mac was before (a slider that takes 9 seconds took 13 to 27). The load average is no measure of this; it is still in the hundreds minutes after the work has ended. It then asks each of those simulators for its screens (`axe displays`) and boots again, by itself, any that cannot answer: about one simulator in six comes out of a boot that busy unable to report its screens, and stays so until it is rebooted.

Results go to `e2e-results/smoke-<time>/`: `summary.md` has a table of passes and failures for each target and stage, which of the 32 commands ran, and each failure with its error. `results.json` has every check, `logs/` each sweep's output, and `failures/` a screenshot taken at each failed check. With every simulator working at once, a slow moment can stop a slider that takes 10 seconds alone, so a sweep with up to four failures tries them once more in the same layout once the Mac is less busy; `summary.md` lists those under "Passed on a second try". More failures than that are not retried. The script exits 1 on any failure that is not listed in `KNOWN` at the top of the script.

Ctrl-C stops the run once. The commands in flight end, the summary is written from the checks that had finished, marked `INTERRUPTED`, and the exit code is 130. The run then removes what it left behind, as `make cleanup` does. `make cleanup` (`scripts/e2e_cleanup.py`; `DRY_RUN=1` only lists) removes what any stopped smoke or E2E run can leave:

- the simulators a test makes for one check, such as "AXe E2E Mirror Scratch", and an "AXe E2E" simulator whose runtime is no longer installed;
- an input quarantine on an "AXe E2E" simulator: it shuts the simulator down, which lifts every touch, and deletes the record. A smoke run that finds such a record at its start stops and says to run `make cleanup`;
- an input broker left for a simulator that is not booted, a Mirror host a stopped test left running, and the Mirror tests' temporary folders.

It deletes no other simulator, and the dedicated simulators ("AXe E2E iPhone", "iPad", "Duo", "Mirror Host", "Mirror Viewer" and "Mirror Viewer 2") stay as they are, booted or not: every run uses them again, and a new one costs a first boot. `make cleanup ALL=1` deletes those too, and the next smoke or E2E run creates the ones it needs. A simulator the test scripts did not name is never touched, whatever it is called.

It gives up depth for speed: interruptions, races, long and Unicode text, landscape, and every combination of position and action stay in the full suite, which still runs before a release.

## Run the full suite

Run every group on all three devices with one command:

```sh
DEVELOPER_DIR=/absolute/path/to/Xcode.app/Contents/Developer make e2e
```

`make e2e` runs `scripts/run-e2e.sh`. It uses dedicated iPhone 18 Pro, iPad Air 11-inch (M4) and iPhone Duo simulators on the newest installed runtime that the selected Xcode's iOS SDK supports, named for that runtime, for example "AXe E2E Duo iOS 27.2". It creates any that are missing. A newer runtime, such as an iOS 27.3 beta with Xcode 27.2, is not chosen, because simulator runtimes ship with their Xcode. It never erases an existing simulator. With FlowDeck installed it turns hardware keyboard input off on each one (the prerequisite above). It builds the runtime payload, copies it with the results to `e2e-results/<UTC time>/`, runs the matrix below with `--suite all`, and then smoke's targets for what the matrix does not cover: the iPhone on the older runtime, whose input takes a route of its own, and AXe Mirror (`smoke.py --only older,mirror`, results in `smoke/`), and last the commands the matrix never calls, `settings`, `serve`, `agent`, `device-port` and `shutdown`, on the newest iPhone (`smoke.py --only commands`, results in `smoke-commands/`), so one run proves every command. It fails if either part fails. The matrix starts the Duo fresh and reboots it before a suite once it has been up 12 minutes (`freshBootAfterMinutes` in `scripts/playground-acceptance.json`): the Duo simulator slows down under input until hinge reads time out and guest barriers go unanswered, which a reboot clears, and one guest barrier timed out 24 minutes after boot. It never reboots past an input quarantine. After every boot it waits until `axe displays` succeeds, because the Duo reports no active panel for about 12 seconds after `simctl bootstatus` returns. Set `AXE_E2E_IPHONE_UDID`, `AXE_E2E_IPAD_UDID` or `AXE_E2E_DUO_UDID` to use other simulators. Without an installed iPhone Duo runtime it runs the iPhone and iPad groups and exits 2, so the result never counts as a full run.

To run the matrix directly, use three dedicated existing simulators. Prefer warm devices. The runner uses one guest at a time; `--parallel` runs each simulator on its own thread, which shortens a run but puts every simulator's input on the Mac at once, and a slider under that load can run out of time. It can boot a supplied stopped guest once and wait for readiness. It does not create, erase or replace simulators. The last lifecycle case shuts down Duo; iPhone and iPad remain available. Cancellation stops owned work and does not shut down a guest that was already running before the check.

```sh
PATH="/opt/homebrew/bin:$PATH" python3 scripts/test-playground-matrix.py \
  --axe /absolute/path/to/final-runtime/axe \
  --iphone IPHONE_UUID \
  --ipad IPAD_UUID \
  --duo DUO_UUID \
  --developer-dir /Applications/Xcode.app/Contents/Developer \
  --suite all \
  --output e2e-results/NEW_RUN
```

The result directory must be new. Earlier failed output is never replaced. The default all run requires the iPad profile. Use the actual installed Xcode and the matching helper compile inputs.

| Group | iPhone | iPad | Duo | Main behaviour |
| --- | ---: | ---: | ---: | --- |
| Core controls | 41 | 29 | 43 | Find, tap, long press, double tap, two-finger tap, type, scroll, scroll until visible, swipe, screen-edge swipes, drag and drag hold, draw, PencilKit ink and tool picker, Control Centre, split view and the home gesture on the Duo, tiled windows on the iPad, pinch, switches, sliders, retained contacts and batches |
| Agent controls | 28 | 4 | 16 | RS/1, selectors, references, cache, keys, gestures, sliders, clipboard, web sign-in (WKWebView and Safari) and refusals |
| Keyboard and hardware | 11 | 4 | 16 | Text sources, editing, delays, held keys/modifiers, hardware buttons and release |
| Capture and recording | 1 | 1 | 8 | PNG, video and streams on ordinary and selected screens, follow-active recording and cleanup |
| Hinge and app layouts | 1 | 1 | 12 | Hinge/rotation, moved controls, inset windows and interrupted touch input |
| Lifecycle, last | 0 | 0 | 1 | Shutdown only the selected Duo and check the other guests |
| **Total** | **80** | **39** | **94** | **213 case executions** |

The focus-and-type suites belong to both the agent and keyboard groups and run once in a full run.

### How the suite is organised

Each behaviour is proved once, on the simulator where it can differ:

- **The reference iPhone** runs everything that does not depend on the screen: every command and flag, plain, selected and agent mode, selectors and references, keyboard sources and editing, batches, input handover and broker life, client exits, the Photos and web prompts, media formats.
- **The Duo** runs what a Duo adds. `PlaygroundDuoLayoutTests` opens the Controls page once at each of the seven positions (outer screen at 0, 90 and 270 degrees, inner screen at 0, 90, 180 and 270) and checks every input there, plain, selected and agent mode, against the page's record of each touch. `PlaygroundDuoSplitLayoutTests` does the same in each half of split view on the inner screen at 90 and 270 degrees, judged in screen coordinates, so a point in the right half must land where it was sent. Then come the fold, open and rotation interruptions, `split-view` itself, the hinge, inactive-screen refusals, and capture of the right screen.
- **The iPad** runs the plain suites on its larger screen, `PlaygroundPadWindowTests` for tiled windows, PencilKit and media.
- **The older runtime and AXe Mirror** come from smoke's targets (above).

A check runs on a second layout only when the layout changes what AXe does: the coordinate transform, which screen gets the input, a window or pane offset, an edge's native number, or how the target is found. Checks share one Playground launch unless a fresh process is the point (a PID change, a relaunch, the app's life cycle); a check that changes the page resets it first, and every check confirms its touch was released before the next starts. The visual pages (Tap Test, Swipe Test, Text Input, Drawing, Sketch and the others) stay for people to try things on, and the plain suites still prove the commands on them.

## One sweep for every context

`scripts/verification/input-sweep.py` runs every input command against the Playground's Controls page and judges each by the app's own record of what it received (`Documents/state.json`), never by AXe's output. It is the same script on a simulator and on a physical device, for plain commands and for agent mode, so a command that works in one context and not in another shows as a failed line.

```sh
python3 scripts/verification/input-sweep.py --udid <UDID> --mode plain --label sim-duo-right --axe .build/debug/axe --out <dir>
python3 scripts/verification/input-sweep.py --udid <UDID> --mode agent --pid --label sim-duo-right --axe .build/debug/axe --out <dir>
python3 scripts/verification/input-sweep.py --udid <HARDWARE UDID> --device --mode agent --label duo-device --axe .build/debug/axe --out <dir>
```

Open the Playground on its Controls page first (`--launch-arg screen=controls`) and arrange the layout to be checked: full screen, a half of split view, an iPad window. `--pid` names the Playground's process in every agent capture, which the right half of split view and an iPad's second window need. `--device` reads the record with `devicectl`; install the Playground on the device as `make e2e-devices` does. `--only a,b` runs the checks whose names contain one of those. On a device, whose tree has no scroll views, the scroll-inside checks use the gesture pad and the agent's swipe uses the app's one scroll area. Do not rebuild AXe while a device sweep runs: the device broker refuses a different build.

## Physical devices

The physical-device checks are opt-in and separate from `make e2e`:

```sh
DEVELOPER_DIR=/absolute/path/to/Xcode.app/Contents/Developer make e2e-devices
```

`make e2e-devices` runs `scripts/run-e2e-devices.sh`. It reads CoreDevice's device list first and
exits 1 before building anything when it lists no paired physical iPhone or iPad. It checks pairing only:
an offline device that CoreDevice still remembers passes this step and fails at install. It then builds
the AXe runtime payload and the Playground for iOS devices with automatic signing, installs the
Playground on each device, compiles `scripts/fixtures/MediaPatternCheck.swift` and runs
`scripts/test-physical-devices.py`. Build logs and payloads go to `e2e-results/devices-<UTC time>/`,
and the check results to its `checks/` folder: every command in `commands.log` (long-running stream
commands are logged when they start) and `results.json`, which also counts tree reads retried after a
failure. Each tree read is tried up to three times. The Playground needs the iOS 27.1 SDK or later.

Keep each device unlocked, awake and in Developer Mode. Set `AXE_E2E_DEVICES` to a space-separated
list of hardware UDIDs to test only those, `AXE_E2E_SKIP_ROTATION=1` to leave orientation unchanged,
`AXE_E2E_CHECKS` to a comma-separated list of check names (as the output prints them, for example
`"pinch in and out"`) to rerun only those after a fix,
and `AXE_E2E_ALLOW_PROVISIONING_UPDATES=1` to let Xcode register a new device while signing.

| Check | Read back from |
| --- | --- |
| `doctor` | All readiness checks ready |
| Coordinate taps | Tap Test records each tap at the exact point |
| Typing and keys | The text field holds `axe e2e`, then `axe e2` after backspace |
| Drawing | `draw` with `--close` through a triangle: Drawing records one stroke from and back to the first corner, within 2 points of the corners' bounds, one contact, not cancelled |
| PencilKit ink and tool picker | Sketch (a PencilKit canvas with the system tool picker) is painted with a shaded 3D car, `scripts/fixtures/sketch-car.json` played by `scripts/sketch_picture.py`: about 160 strokes with Watercolor, Crayon, Fountain Pen, Monoline and Pencil. Tools and line weights are chosen in the picker, whose strip is scrolled with `swipe --until-label` to the tools that start out of view; colours come from the screen's twenty swatches. The app must report every stroke and exactly the inks used; the picture is saved as `sketch-car.png` |
| Long press and other touch gestures | On Drawing: `tap --id --hold 1` records one contact of about a second, `--count 2` two short ones, `--touches 2` two fingers; `drag --hold 0.7` takes about 0.65 s longer than the same drag without it |
| Scroll distance and scroll until | `gesture scroll-down --distance 0.4` moves 0.4 of the screen height; `scroll-up --until-id` brings a row 12 below the last visible one on screen, sends nothing when run again, and fails with `elementNotFound` for a missing element |
| Pinch | `gesture pinch --scale 2`, then `0.5`, at the default centre and radius: Zoom records one zoom in above 1.3, then one zoom out at least 0.3 lower |
| Element tap and point lookup | `describe-ui --point` finds `media-pattern-next`; `tap --id` advances the marker phase |
| Screenshot | Upright: four squares, eight edge samples and the app's current phase |
| Raw stream and MP4 recording | Upright decoded frames across one marker change; SIGINT exits 0 |
| Native H.264 | Frames across two changes 24 seconds apart, past the 20-second RTCP timeout, turned by the rotation AXe announces, with few decode failures |
| Rotation | Four `rotate right` turns; each confirmed turn places the next tap exactly, and swaps the app frame when the turn before it was confirmed too |
| All devices at once (two or more devices) | Parallel screenshots and native streams with a marker change on each |

The rotation check accepts `rotationUnconfirmed` because an iPad can keep reporting its previous
display orientation after a software rotation, and an iPhone does not turn its interface upside down.
After an unconfirmed turn the next tap may refuse with `displayOrientationMismatch` (iPad) or land
(iPhone); it fails if a refused tap reaches the app or a landed tap misses, and the result counts the
two outcomes apart. It requires at least two confirmed turns.

The suite does not exercise swipes, drags, gestures other than pinch, other two-finger input, edge presets, standalone `touch`,
batches with held contacts, key sequences and combinations, hardware buttons, semantic press, the lock
refusal or `deviceStreamReplaced`. See [device-support.md](device-support.md) for what devices support.

## Quick performance check

`make bench-quick` times direct CLI commands with a baseline and a candidate payload on one simulator
or device, for quick iteration. The benchmark suite in `benchmarks/` stays the release gate; it measures
whole agent tasks and takes much longer.

```sh
AXE_BENCH_UDID=<udid> AXE_BENCH_BASELINE=/path/to/baseline/payload/axe make bench-quick
```

The target builds the current tree as a payload (`axe` with `Frameworks` beside it) and runs
`scripts/bench-quick.py`; set `AXE_BENCH_CANDIDATE` to time an existing payload instead, and
`AXE_BENCH_ARGS` for extra flags. Both builds must be payloads: a debug build in `.build/` loads the
current tree's frameworks. Use the latest release payload as the simulator baseline. Devices have no
release, so pin a payload under `e2e-results/bench-quick/baselines/` and replace it only with
`--accept NAME` after a run without regression.

It launches the Playground's Tap Test screen and alternates blocks of the two builds. Before each block
it stops every AXe broker for the target, whatever build started it, and waits for it to exit: a broker
from another build could otherwise serve the block, and device brokers refuse a different build. A
block times the first `describe-ui` (cold broker), then repeats each command three times (warm), then
checks that the last tap landed.

| Target | Commands |
| --- | --- |
| Simulator | `describe-ui`, `tap`, `key`; selected `describe-ui` and `tap`; `describe-ui --agent` and its output size |
| Device | `describe-ui`, `tap`, `key`; `--full` adds `tap --id`, a 3-tap batch and a screenshot |

A command is reported slower only when the candidate is slower in every pair (at least five) and the
median difference exceeds the resolution: twice the median absolute deviation of its warm samples, and
at least 3% of the baseline. When any command is flagged, as many pairs again run, and the result stands
only if all but one combined pair agree. Otherwise it prints "no difference" with the resolution. Run
`--self-check` (the baseline against itself) to see the noise floor on a machine. Exit status: 0 no
regression, 1 regression, 2 failed commands. Reports go to `e2e-results/bench-quick/`.

It does not cover task success, tokens across real tasks, competitor comparison, boot, Duo fold
transitions or video; those stay with the release benchmark and the e2e suites. AXe's agent-mode phase
timing (`AXE_TIMING`) is available with `--phases` to explain a difference, not to decide one.

## What the checks prove

Core input checks use current raw accessibility frames and real control state. They require exact text, switch/slider values, new visible rows, gesture callbacks and physical contact paths. Duo repeats coordinate and gesture paths in all seven supported display/orientation positions. The outer display does not support upside-down portrait. Selected requests also check the physical display and boot identity and reject inactive or stale targets before input.

Hinge checks include 18 ordered numeric angles, named closed/tabletop/open positions, measured discovery metadata, controls that move when the hinge changes and controls above and below the fold. Inset-window checks use the same normal app and include raw and agent input. After folding or rotation, the checks find the current element again. They do not reuse an old frame.

Held-input checks wait for actual contacts or text effects before changing the device. They require stopped old-layout input, release evidence, no later input at old coordinates and a fresh real action. They cover raw and selected touch, moving pairs, retained contacts, keys and hardware buttons in their stated cases. The held Shift+A probe checks the public library boundary. It does not prove interruption of the no-flag `key-combo` CLI command.

The matrix sets `FBSIMULATORCONTROL_LOG_HID_DETAILS=1` before its first owned command. Exact held-button release checks need the real button name and UP direction in the receipt. Set the same variable before the test process starts for direct or copied-suite runs. Reuse warm audit devices, but confirm that an earlier owned broker has exited on its normal idle path before this proof. An existing broker keeps its initial environment; the flag does not change it. This is a test diagnostic, not a product logging default.

Split-view checks (`PlaygroundDuoSplitViewTests`, in the Duo's `core-controls` group) run on the inner screen in landscape. One case, on the outer screen as well, requires `gesture swipe-from-bottom-edge` to send the app home. One drives `axe split-view` through enter, status, swap, pin, unpin, home and full and reads each printed state as JSON. One reads both apps and requires every frame of the right-hand app to be right of the bar, and a point lookup there to report the same place. One runs the plain input commands against the Playground in the left half and again in the right: tap by ID, label and point, a held touch, double tap, swipe, drag, draw, pinch, a switch, a scroll inside the page, type, key and key-sequence, each proved by the app's own record, and `slider`, which must work on the left and be refused before input on the right. One, also in each half, drives agent mode: with the home screen in the other half the capture holds the Playground and names both halves; with Settings beside it a capture that names no app holds the left half's, and each app is captured by its process; then `tap` by ref and by ID, a switch, `tap --semantic-press`, `swipe`, `touch`, `gesture pinch`, `type --focus` and `key` reach the Playground wherever it is, each proved by the app's own record, and a process in neither half is refused with nothing sent. `PlaygroundPadWindowTests`, in the iPad's `core-controls` group, tiles the Playground and Settings on an iPad, taps a button by ID in each half and checks a point lookup against the tree, swaps the windows, and gives the Playground the whole screen back, which every other iPad group expects: iPadOS keeps a window's place for the app's next launch. A second case turns the iPad to landscape with `rotate`, taps the counter by ID and looks it up by point wherever iPadOS has put the app's window, tiles the Playground and Settings, taps again in each half, swaps them, and leaves the iPad upright with the Playground on the whole screen.

Agent checks require valid RS/1 output, real app effects, reference/cache reuse when valid and refusal when the app, focus, layout or selected target changes. A successful command or screenshot alone is not an app-effect proof.

The normal app's Documents readback is checked against its real PID and generation. Contact, callback, layout and text data come from normal visible pages. External state tools fold or rotate the guest; AXe sends the input under test. No hidden state route is used.

## Results and failures

Both runners use `scripts/playground-suite-counts.json` and `scripts/playground-acceptance.json`. The matrix requires every named source declaration before it builds. Change the counts only when actual test cases change.

**Completed case instances come from the structured Swift Testing version-0 event stream.** This includes each parameter argument. The reader requires one complete serial run, matching start/end events, the exact expected count and zero issues, skips or cancellation. It also checks XML for failed/skipped declarations. XML alone is not an executed-case count on this toolchain.

Each result has JSON, XML, structured events, full command logs and a per-suite artifact directory. The result stores started and completed cases, errors and cases without completed results. Missing completed XML/event records do not prove that no native action started. The reader has 16 pure tests with a genuine 27-case/4-declaration trace and damaged/failing variants; those tests are separate from the simulator cases.

A suite that fails runs once more, on a fresh boot of its simulator, as smoke gives a failed check a second try. The second result stands; `result.json` marks it `retried`, keeps the first try's failed checks and artifact folder under `firstTry`, and lists every such suite under `retried`, and the runner prints them at the end. A suite that fails twice fails. Every fresh boot the runner makes ends with one Playground launch that worked, then stops the app: for about two seconds after a boot reports ready, `simctl launch` fails outright, and a suite started then fails in half a second.

An input quarantine fails the run, and the run goes on. The runner copies the record into the results (`<device>-<Suite>-quarantine.json`), shuts the simulator down, which lifts every touch and key, deletes the record and boots the simulator afresh; the suite gets its second try, and the device stays failed whatever that try gives, with the quarantine and its diagnostic under `quarantines`. A quarantine that is there before the device's first suite, or before any later suite without this run having seen it made, is a prior failure: it stays in place and stops that device, as does a record that is not an ordinary file. The runner adds no production set-up path.

## Focused checks

Use `--only iphone`, `--only ipad` or `--only duo` with a group: `core-controls`, `agent-controls`, `keyboard-hardware`, `media` or `hinge`. A focused run proves only that group and guest. `--suite core` keeps the ten generic core checks for a narrow compatibility check. The full Duo profile uses explicit display/orientation cases instead.

The existing direct runner accepts each exact Playground suite and the registered `PhotosButtonLeafE2ETests` suite. Its tests-only mode needs the current app and native test target already built, and matching helper paths from a matrix run. For example:

```sh
AXE_BIN_PATH=/absolute/path/to/final-runtime/axe \
SIMULATOR_UDID=DUO_UUID AXE_DUO_E2E=1 \
AXE_DUO_STATE_CHANGE_PATH=/absolute/path/to/matrix-run/duo-external-state-change \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
./test-runner.sh --tests-only PlaygroundDuoInterruptionTests
```

The one-case `PlaygroundAgentTransportTests` suite repeats selected typing, a coordinate drag in the same field, fresh discovery and a physical Button tap. It checks exact text callbacks and balanced contacts on an ordinary iPhone or Duo. It is part of both agent matrix profiles. To run it alone on an existing warm simulator with the matched full-package test host:

```sh
AXE_BIN_PATH=/absolute/path/to/final-runtime/axe \
DYLD_FRAMEWORK_PATH=/absolute/path/to/final-runtime/Frameworks \
SIMULATOR_UDID=IPHONE_UUID AXE_DUO_E2E=0 \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
./test-runner.sh --tests-only PlaygroundAgentTransportTests
```

For Duo, set its UUID and `AXE_DUO_E2E=1`. This focused case does not replace the full suite.

The one-case `PlaygroundDuoRawLongTextTests` suite is part of the full Duo profile and its `keyboard-hardware` group. It tests 300 bytes of raw mixed-case text on the inner screen in landscape, after normal agent focus taps. It requires exact text and callback counts, unchanged control and touch state, then a lowercase key and a fresh native field read. It uses the existing command deadline.

Run only that case on an existing warm Duo with the matched full-package test host:

```sh
AXE_BIN_PATH=/absolute/path/to/final-runtime/axe \
DYLD_FRAMEWORK_PATH=/absolute/path/to/final-runtime/Frameworks \
SIMULATOR_UDID=DUO_UUID AXE_DUO_E2E=1 \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
./test-runner.sh --tests-only PlaygroundDuoRawLongTextTests
```

The exact Swift Testing filter is `PlaygroundDuoRawLongTextTests/exactLongText`: one case. Registration and count checks do not prove that this case ran or passed.

The Photos button suite requires the matching process observer from a matrix run. Its one case opens the system prompt three times and denies it by a fresh agent reference, a selected accessibility ID and an agent label selector:

```sh
AXE_BIN_PATH=/absolute/path/to/final-runtime/axe \
SIMULATOR_UDID=IPHONE_UUID \
AXE_MEDIA_PROCESS_OBSERVER_PATH=/absolute/path/to/matrix-run/verification-drivers/observe-media-process.py \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
./test-runner.sh --tests-only PhotosButtonLeafE2ETests
```

If that helper is missing, the direct runner exits before simulator work.

The direct Duo-only path validates an explicit available Duo UUID before simulator work. Each suite's helper requirements are in the shared configuration. The direct filter uses the same structured result reader. It does not replace full acceptance.

### Physical tap timing and release

Use `scripts/verify-physical-taps.py` for the repeatable physical-tap check. First build the normal Playground from the tracked XcodeGen setup and install it on the existing warm target. The installed app must include the `controls` page and its version-6 Documents readback. Supply the complete matched AXe runtime, including its frameworks and resources. This script does not build, install or boot a simulator.

Run one device at a time, with no other UI job on that device:

```sh
DEVELOPER_DIR=/absolute/path/to/Xcode.app/Contents/Developer \
/usr/bin/python3 scripts/verify-physical-taps.py \
  --runtime /absolute/path/to/matched-runtime/axe \
  --udid IPHONE_UUID \
  --output /absolute/path/to/NEW_PHYSICAL_TAP_RESULT
```

Keep the normal Playground running on its Controls page before each run. The launch command reuses that warm app process; it does not terminate it. An app on another page fails the existing target checks without test input. Navigate to Controls through the normal UI before starting a new run.

Then run the same command with the warm Duo UUID and a different new result directory. The script can use the normal Show pad button once if the controls are clipped. It does not fold or rotate the device, change app data or replay failed input.

The check compares fresh native frames with the app's window coordinates and visible scroll area before each no-flag coordinate tap. It requires one pad tap and one button callback, one released contact per action, no long-press callback and no change to other controls. It records actual guest DOWN-to-UP time and requires it to stay below the fixture's 0.5-second long-press threshold. It does not promise an exact 100 ms guest interval.

Each result contains the actual CLI, native framework, app and script hashes; command arguments, output and process results; display context; broker executable observations; and before/after app state. Failed runs retain their output and final state when it can be read. These are current-pose checks only. A Duo outer-screen result does not prove inner-screen, other-rotation or fold-interruption coverage, and these two actions do not replace the matrix.

## Reference, adaptive output and raw-input checks

These suites once ran only by hand. They now build in the matrix's standalone package (none imports AXe) and run in the ordinary iPhone profile, each as one case in one launch of its page:

| Suite | Group | Checks in its one case |
| --- | --- | --- |
| `PlaygroundAgentLifecycleTests` | `agent-controls` | The shared reference table; replacement references; owners found with and without `--expected-pid`; wrong, zero and negative PIDs; a PID-free batch; invalidation by a selected read, a raw edit and a broker exit; busy refusals while an agent touch is held; absolute expiry; a new owner after Home |
| `PlaygroundAgentAdaptiveOutputTests` | `agent-controls` | Compact and navigation control coverage, unchanged reads, replacement taps and stale reads, long content, exact whitespace |
| `PlaygroundRawInputAdmissionTests` | `core-controls` | A held raw key or touch against a raw tap, touch or key, with no late replay; a retained raw touch against a key |

The lifecycle case waits about 61 seconds with no AXe call: references must survive 35 idle seconds and then expire at their original deadline. Its broker check stops only the idle broker it identifies by executable, simulator, user and start time. Run one suite with the matrix's `--group`, or directly with the same environment as the focus-and-type suites below:

```sh
./test-runner.sh --tests-only PlaygroundAgentLifecycleTests
```

## Focus a field and type

The focus-and-type suites use the normal UIKit Agent Examples field and the normal SwiftUI Text Input field. They run two cases on an ordinary iPhone and two on the Duo: both fields on the inner landscape screen (the outer portrait screen was the iPhone check again). They use the existing public CLI and normal Playground navigation. No extra fixture, injected state or external helper is required.

These six proof cases use `--view full`. The saved argument list includes that option and matches the actual command. They do not check the default compact focus-and-type response.

Each case first verifies an empty, unfocused field. Text Input focuses on entry, so setup sends one normal Return key before this check. UIKit uses a fresh normal page. The case then sends unsupported £ text and requires a structured rejection with no action/batch receipt and unchanged native field state. It obtains a new reference and sends one valid `type --agent --focus` command. Both phase receipts must complete: a two-event focus tap and typing events. Independent native readback must show exact text and actual focus. UIKit must report the exact editing-callback increase; SwiftUI must show the exact character count. Other field values must remain unchanged.

Use an existing warm ordinary iPhone first:

```sh
export AXE_BIN_PATH=/absolute/path/to/matched-runtime/axe
export SIMULATOR_UDID=IPHONE_UUID
export AXE_DUO_E2E=0
./test-runner.sh --tests-only PlaygroundAgentFocusAndTypeTests
```

Then use the existing warm Duo:

```sh
export SIMULATOR_UDID=DUO_UUID
export AXE_DUO_E2E=1
./test-runner.sh --tests-only PlaygroundDuoAgentFocusAndTypeTests
```

Run these jobs serially. The runner supplies a new artifact directory and checks the registered case counts: two and four, with no skipped or missing cases. The normal matrix and agent-controls/keyboard-hardware groups also register the suites. Preserve failed outputs and do not replay input. Public accessibility output still does not prove exact native UID continuity. Shared-ID and anonymous fields remain separate checks.

## Web sign-in

`PlaygroundAgentWebTests` signs in to two web pages with agent web refs (`describe-ui --agent --web`, `type --focus --ref wN`, `tap --ref wN`) on the ordinary iPhone and the iPad, where it is part of the agent-controls group. Like the other ordinary-only suites it does not run in Duo mode; on a Duo simulator run it alone with `AXE_DUO_E2E=0`.

- **WKWebView:** the Playground's Web Sign In page (`web-sign-in`) shows a sign-in form in a web view that keeps `isInspectable` off. The case checks the five listed controls, that `type` without `--focus` on a web field is refused before input, then types the email with two extra characters, removes them with a two-Backspace `key-sequence` on the field's `w` ref, types the password, ticks Remember me and taps Sign in. The page posts what it received to the native status line, which the case reads with plain `describe-ui`: the exact email, the password length and the checkbox. It then signs out.
- **Safari:** the case serves a sign-in site on `127.0.0.1` from the test process, opens it in Safari with `simctl openurl`, types the email and password and taps Sign in. The site records the form submission, and the case requires exactly the typed email and password. Safari's "Save Password?" sheet is dismissed with its Not Now app ref, then the case follows the Sign out link and requires the site to see it. Safari is terminated at the end.

Both cases need the software keyboard (see the prerequisite above). Run them alone on an existing warm ordinary iPhone:

```sh
export AXE_BIN_PATH=/absolute/path/to/matched-runtime/axe
export SIMULATOR_UDID=IPHONE_UUID
export AXE_DUO_E2E=0
./test-runner.sh --tests-only PlaygroundAgentWebTests
```

## Resources, delivery and boundaries

The matrix builds the public process probe and records CPU and memory every 15 seconds in `resources.jsonl`, starting before the Playground build. It records Codex, Device Hub, simulator services and the largest/highest-CPU processes. There is no 8 GB cap. Run heavy work one job at a time and inspect for sustained growth. Stop owned work if it runs away; preserve the evidence.

Build, signing, packaging and local installation use a separate exact-payload recipe. The current recipe uses the ordinary iPhone, which the full matrix leaves warm. It verifies archive contents, strict signatures, an unlinked installed wrapper, a real app action and complete removal/restoration. It must use the final runtime and completed build receipts. These checks are not part of the matrix count and do not authorise uploads, pushes, publication or deployment.

The hosted workflow runs non-E2E checks. Local results do not prove hosted simulator coverage. The suite does not cover repeated cold-start stress, conditional empty-tree recovery without a reproduced fault, Intel hardware or the Apple Pay payment UI; it does cover Apple Pay hardware button delivery. It does not claim every possible app, option or new OS state.
