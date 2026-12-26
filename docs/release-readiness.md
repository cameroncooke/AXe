# v2 release readiness

Working log for the production audit of the `v2` branch, started 2026-11-09 after the device-support
merge (`0aa6ed21b`). Each phase lists its tasks, how it was verified and the evidence. Nothing is pushed.

Status key: `[x]` done and verified, `[~]` in progress, `[ ]` not started, `[!]` blocked (see Blockers).

## Summary

- State: the full end-to-end suite passes on the three simulators at `d0885cfa2` (run 3 of Phase 13, 11 November): 116 suites, 872 tests, none failed. Two earlier full runs that night found three failures: two tests that raced the simulator, fixed in the tests, and one fault in AXe's new owned input connection, fixed in `d0885cfa2`. The device suite passes on the iPhone at the same commit; the iPad was locked and was not rerun. Open: the slider on percentage sliders (B1), which the owner set aside. The Reminders benchmark failure was a defect in Apple's Reminders on the iOS 27.2 beta simulator, with no AXe change; the benchmark now closes Reminders' review gate before each job and Reminders passes 3 of 3 (Phase 13). The AXe-only agent benchmark was rerun on 11 November: Weather and Contacts are in line with 10 November, and Reminders, with the benchmark fix, is back to the 8 November profile. The final agent benchmark, with every tool on its official skill, is in Phase 13. Last update 11 November, about 12:00.
- Simulators at `d0885cfa2`: unit tests 877 of 877; iPhone 36 of 36 end-to-end suites (245 tests); Duo 67 of 67 (534 tests); iPad 13 of 13 (93 tests), all in one run. No timing regression against the pre-audit build.
- Devices: iPhone 16 Pro Max 14 of 14 checks at `d0885cfa2`. iPad Pro: last passed the full device suite at `25dfab0ca` and the two changed checks at `c96e375c9`, and it was locked overnight so it was not rerun; the owner decided on 11 November to skip it. The commands changed since then take their device branch before the changed code, by inspection, and the iPhone run exercises that same device code at the final commit.
- Timing against the v1.8.0 release: every plain command is faster, by the figures recorded for the release binary on 6 November and today's build timed with the same script (Phase 13). Not verified: the v1.8.0 figures were not measured again today, because that binary is no longer on this Mac; timing on the Duo and on devices in this pass; the iPad Pro at the final commit.
- Correction: an earlier version of this log said the third end-to-end run of Phase 8 passed 96 of 101 suites. It ran 43. See Phase 8.
- Nothing is pushed.
- Commits made by this audit: see the commit log at the end.
- Blockers: none open. The devices were unreachable through CoreDevice from about 22:45 until 09:35, and the iPad again from about 12:30 until the owner restarted `CoreDeviceService` at about 13:38.

## Phase 0: baseline

- [x] Build the merged branch with Xcode 27.2 beta 3 (`AXE_BUILD_ARCHS=arm64 make build`)
- [x] Unit tests on the merged branch (`swift test --skip Playground`)
- [x] Confirm hardware: iPhone 16 Pro Max and iPad Pro 11-inch (M1), both connected

Verification:

- `make build` exited 0 ("Build complete"), binary at `.build/out/Products/Debug/axe`.
- `devicectl list devices` reports both physical devices as `connected`.
- `swift test --skip Playground` passed: 872 tests in 117 suites, exit 0.

## Phase 1: audits (read-only)

Five reviewers, one per area. Findings are triaged before any fix.

- [x] Physical device support
- [x] Simulator input and HID broker stack (selected, Duo, legacy routes)
- [x] Agent mode and `axe agent`
- [x] Output contracts against the published schemas
- [x] Dead code, stale tests, orphan scripts, stale docs

Verification: each reviewer read the code without building or running it, and wrote findings with
`file:line`, evidence and a proposed fix. Every finding is re-checked in the code by the agent that fixes it.

| Area | Findings | Most important |
| --- | --- | --- |
| Physical devices | 30 (5 bugs, 13 dead code, 7 complexity, 2 architecture, 3 output); none high | A device drag ignores `--duration` and `--steps`. No path leaves a touch or key held. |
| Simulator input and brokers | 23 plus 17 mechanical cleanups (7 bugs) | Duo batch gesture presets use a fixed 390×844 screen. The raw broker exits on idle while a touch is held. `--verbose` changes exit status and error codes. |
| Agent mode | 30 (10 bugs; 1 high) | A retry after a changed screen does not check that an ID or label target is still the same control. |
| Output contracts | 21 (4 high) | Broker errors print raw enum text. Some errors print Swift type dumps. Screenshot and recording receipts print host paths and PIDs by default. 211 error sites have no error code. |
| Dead and stale code | 47 | About 14,000 removable lines: unused IDBKit command families (about 5,000), stale goldens (about 4,100), orphan scripts (about 3,500), an unused 232-line helper file. |

The five route map for simulator input, from the audit: direct HID per command; the raw broker; the
selected broker with a client-captured context ("ordinary" Duo and DTUHID input); the selected broker
binding the active screen (`--input-mode selected`); and an in-process owner for ordinary Duo batches.
The third and fourth are one owner with two admission styles and can be merged.

## Phase 2: bug fixes

- [x] Device support bugs: fixed and merged into `v2` (7 commits); the device suite passes on the iPhone and iPad (Phase 8)
- [x] Simulator input and broker bugs
- [x] Agent mode bugs: fixed and merged into `v2` (13 commits)
- [x] Bugs found by the final verification (6 fixes, `5b2427fd1` to `2faeeedbc`)

Verification of the simulator input wave (8 commits, `3d938025a` to `01ac672d3`):

- `swift test --skip Playground` passed 889 tests. Two timing tests failed in full runs while the machine load average was about 145 and passed when rerun alone.
- New unit tests: a held contact gets its touch-up before the raw broker exits on idle, and a request is validated before its first touch-down (`HIDBrokerTests`); selected input, hinge and rotate return the same codes with and without `--verbose` (`VerboseOutputContractTests`).
- Shut-down iPhone 18 Pro simulator: `tap`, `swipe` and `type` print "iPhone 18 Pro is not booted" and exit 1; JSON code `notBooted`. Before, they said no simulator was found.
- Booted iPhone 18 Pro: three coordinate taps took 0.60, 0.21 and 0.20 s; swipe, `gesture scroll-down`, `key 40` and `button home` exited 0.
- Duo batch with a `swipe-from-bottom-edge` preset completed on the closed outer screen (466×678) and the inner screen (951×669). The old fixed 390×844 start point (y=824) is off both screens.
- `hinge read` on the iPhone gives `noHinge` and exit 1 with and without `--verbose`. A selected tap on a missing ID gives `targetRejected` both ways.
- Playground groups on the iPhone simulator: `PlaygroundOrdinaryRegressionTests` 5 of 5 and `PlaygroundInputHandoverTests` 3 of 3.
- Net change: 617 lines added, 1,010 removed.

Merged state: after both branches were cherry-picked onto `v2` (no conflicts), `AXE_BUILD_ARCHS=arm64 make build`
succeeded and `swift test --skip Playground` passed 922 tests in 127 suites.

Device wave evidence:

- Fixed: a device drag lost the wait before its first move and the whole `--duration` with `--steps 1` (fixture tests for 1, 4 and 60 steps); a gesture's post-delay ran inside the broker; the end-to-end harness left capture processes running after a failed check; a cold command spawned `devicectl list devices` twice; a redundant display read before an element tap; a leaked UDP receiver; duplicate helpers and dead cases.
- One audit finding was wrong, measured on the iPad: reusing one `deviceinfo` connection is slower than a fresh one (a second request after a 0.5 s pause usually got no reply in 3 s; a fresh read takes 13 to 38 ms).
- iPad timings, median of 5, before and after: cold `describe-ui` 2.62 to 2.20 s, cold `tap --id` 4.13 to 3.96 s, cold coordinate tap 1.64 to 1.19 s; warm `describe-ui` 1.97 to 1.82 s, warm coordinate tap 0.83 to 0.73 s.
- `make e2e-devices` on the pre-fix build: iPhone 9 of 9 checks. iPad 1 of 9 at first because a "VoiceOver Gestures" alert covered the Playground; after one tap on OK, element tap, screenshot, raw stream, MP4 and rotation (4 of 4 turns) passed.
- `make e2e-devices` could not build the Playground at first because its Xcode project is no longer checked in; the script now generates it with XcodeGen.
- Not verified: a final device run on the fixed build (see Blockers), the drag timing on a device, and the top-edge swipe in landscape.

Agent-mode wave evidence:

- Fixed: an in-call retry could act on a different control at the same place (it now requires the same native object); certain refusals were retried five times for nothing; focus-and-type retries dropped their plan; paging a changed snapshot returned another snapshot's first page as a success; ticking text refused every action; a caller's invalid request cleared another caller's snapshot; `--focus-id` reported a batch error. `axe agent` refuses plain-HTTP base URLs for remote hosts.
- New refusal codes agents can branch on: `targetCovered`, `busy`, `observationFailed`, `displayChanged`, `waitTimedOut`, `waitCancelled`, `inputIncomplete`, `cleanupUncertain`, `responseTooLarge`, `invalidExpectedPID`.
- Compact replies lost their constant and internal fields: `describe-ui --agent` 1,901 to 1,785 bytes, `tap --agent` 2,045 to 1,850 bytes on the Playground. The v2 schema matches what is emitted.
- Timing before and after, two alternating runs under load 11 to 21: describe 332 and 513 ms before, 360 and 423 ms after; tap 810 and 1,264 ms before, 939 and 1,009 ms after. The runs disagree in direction, so no difference is shown either way. A traced ref tap makes the same three reads in both builds.
- Playground agent groups on the new build: iPhone 19 of 21 suites first time (slider and type passed on rerun; both failed on timeouts under load), iPad all passed.
- `AgentModeController.swift` and `AgentModeSnapshot.swift` are split into smaller files (pure moves).

Bugs found by the final verification, each fixed and committed:

| Bug | Cause | Fix and evidence |
| --- | --- | --- |
| A command straight after `button home` failed with `DTUHID guest barrier timed out` and its input was lost | The guest serves a new connection late after another connection's Home press: 0.7 to 1 s on a healthy simulator, 3.1 to 3.3 s on one that had taken input for hours. AXe sent the input, waited 2 s, closed the connection and the guest never saw it. Not from the audit: the pre-audit build fails the same way. | `cc39c8d49`: a plain connection first sends one request with no input and waits up to 10 s for the answer. Presses 0.5 s apart on the long-running simulator: before 2 of 4 failed, after 12 of 12 succeeded (3.2 to 4.7 s each). Healthy simulator: 0.73 s before and after. A reconnect was tried first and made it worse (every press failed), because abandoned connections add to the guest's backlog. |
| `axe displays` and agent reads failed on a locked iPhone or iPad simulator ("inconsistent screen layout") | A device with one screen was accepted only while lit; a locked Duo already read fine | `a35e1270d`: the one built-in screen is read in any reported state. Locked iPhone 18 Pro now prints `portrait, locked`, JSON `"state":"locked"`, and `describe-ui --agent` returns the lock screen. 10 IDBKit display tests pass. |
| `batch --agent --file` with malformed JSON reported `readFailed` ("AXe could not read a response it expected") | The decoding error fell through to the generic mapping (a regression from the error-code unification) | `5b2427fd1`: `invalidArguments`, "Agent batch JSON is malformed or lacks a steps array." New unit test; the failing e2e case passes. |
| Ordinary `stream-video --format mjpeg` declared `boundary=--mjpegstream` while parts start with `--mjpegstream` | Present since v1.8.0; a strict multipart parser finds no parts | `46c18a694`: declares `boundary=mjpegstream` like the selected stream; part bytes unchanged. |
| A selected tap whose wait timed out printed "The operation couldn't be completed. (AXe.SelectedAXWaitFailure error 1.)" | The failure type had no description of its own, so Foundation's default text reached the output | `edbb353fe`: prints "The control did not become ready before the wait ended."; the readable-text filter also drops that default rendering for any other type. Unit tests, and `PlaygroundDuoTapWaitTests` passes on the Duo |
| `gesture pinch --scale 2` without `--radius` failed on both devices with `pointOutsideDisplay` | The default radius put the end of the motion exactly on the screen edge, which a device refuses | `2faeeedbc`: the default radius keeps the wider end 16 points inside the screen. Unit tests; the device pinch check passes on the iPhone and the iPad |

Not done, with reasons: the audit's claim that the second DTUHID readiness wait is a no-op was wrong
(the first wait is skipped when `dtuhidd` is not yet a child process), so it is kept.

## Phase 3: remove dead and stale code

- [x] Unused Swift symbols in the input stack (`CoordinateHelpers.swift`, dead wrappers; commit `8d1c5a0f8`)
- [x] Stale or duplicate tests (commit `49a587d4`: one shared AX-node fixture replaces 20 private copies; dead suites removed)
- [x] The 17 older end-to-end suites that `make e2e` never ran: run once (all passed), then replaced by five matrix suites (`b623e4f21` to `963cae85f`)
- [x] Orphan scripts, stale goldens and unused fixtures (commit `eecb92b82`: 532 files, 7,770 lines; `swift package dump-package` parses, 19 script tests pass)
- [x] Unused IDBKit code removed (7 commits ending `085823b4f`: 82 files, 6,456 lines; FBControlCore 4.86 MB to 3.63 MB, FBSimulatorControl 15.58 MB to 14.24 MB; the IDBKit test target passed 262 Swift Testing and 9 XCTest tests before and after; the universal build succeeds)
- [x] Stale documentation (see Phase 9)

## Phase 4: simplify the architecture

- [x] One shared simulator-or-device routing mechanism for commands (`bdd9ddcce`: one `PhysicalDeviceCommand` protocol used by 13 commands and the physical batch; every refusal now happens before a device lease)
- [x] Merge duplicate payloads: one path payload for swipe, drag and draw (`f3060e258`); Home as a button kind (`9cfd54a05`); one keyboard primitive list, with the temporary-file side channel replaced by a compact encoding (`bdbde8021`); the raw broker's keyboard branch removed (`d6fa0cf73`)
- [x] Test-oracle checks moved out of the product path: the owner decides success, the client checks error, outcome and bound screen (`5d18508a7`)
- [x] `LegacyDuo*` renamed to `OrdinaryBroker*`, since it serves every DTUHID simulator and is not legacy (`48ca3215e`)
- [x] Split oversized files (`AgentModeController.swift`, `AgentModeSnapshot.swift`, in the agent-mode wave)
- [x] `SelectedHIDRequest` as header fields plus an enum payload (SEL-16): done later, in Phase 11 (`986ecf927`). Folding the ordinary route into the selected route (SEL-17) is not done; it is tracked as the open item in Phase 11, not here

Verification of the architecture wave (7 commits, Sources net 269 lines fewer):

- Unit tests: 945 at the end of the wave. New tests pin the ordinary swipe, drag and draw events and limits; they passed on the old type before the change and unchanged after it. A unit test sends 60,000 characters through the broker's real read path and compares the events.
- Benchmarks, old and new builds alternated, median in ms, on the iPhone simulator at load 11 to 14: tap 279 and 282, swipe 637 and 631, `key 40` 385 and 384, key-combo 456 and 441, type 729 and 734. On the Duo, 30 extra tap pairs at load 12: median paired difference −0.5 ms, new build faster in 15 of 30.
- Playground groups on the final build: iPhone ordinary regression 8 of 8, input handover 3 of 3, raw keyboard broker 1 of 1; Duo raw long text 1 of 1, typing interruption 1 of 1, input handover 3 of 3, motion options 6 of 6, core 17 of 20 (the 3 failures were `simctl launch` exiting 3 under load).
- The Duo selected Home batch group failed on the text of a refusal message; fixed in the polish wave below.

Polish wave (commits `4f266cec1`, `1a0584df9`, `20527d12c`, `e45b0d3db`; 958 unit tests pass):

- Gesture presets on ordinary simulators used a fixed 390×844 screen (also in v1.8.0). They now use the size the ordinary broker route has already measured. On the iPad simulator `swipe-from-right-edge` starts at 800,590 and ends at 20,590; the previous build started at 370,422. `gesture scroll-down` on the iPhone, 7 alternating runs: 0.893 s before, 0.874 s after. Simulators without DTUHID and ordinary batch gesture steps outside the Duo keep 390×844, because no measured size is available there without an extra read.
- A selected batch step that failed to parse printed a Swift value dump; it now prints the parser's sentence with code `rejectedBeforeInput`. The Home batch test now asserts the code and the two step receipts, and passed on the Duo.
- README corrected: only selected-screen `bgra` streams print real dimensions, and `--follow-active-display` works on any simulator.
- A display read failure during early boot now gives "The simulator reported an inconsistent screen layout. Try again." with code `displayUnavailable`; a unit test pins seven such errors to a sentence and a code.
- Not verified: device routing on hardware; keys on a simulator without a shared owner.

Merged state at 03:12: frameworks rebuilt after the IDBKit prune, `swift test --skip Playground` ran 952 tests with one failure, the load-sensitive stream backpressure test, which passed when rerun alone (load average 58 at the time).

## Phase 5: output contracts

- [x] Default output holds only what a person or agent needs; internals only with `--verbose`
- [x] JSON results match the published schemas
- [x] Schemas for per-command results (`schemas/axe.output.command-payloads.v1.schema.json`, 35 entries)
- [x] Same error codes and result shapes on physical-device paths (commits `a7c65702d`, `4b859379d`; not verified on hardware)

Verification (commits `8f8f4a061` to `342581d55`):

- `swift test --skip Playground` passed 897 tests at the end of this wave. The payload tests build each command's result from its real type and fail on any field the schema does not declare.
- No error reaches the user as a Swift, NSError or framework description: one mapping in `Sources/AXe/Types/Errors.swift` serves both plain and JSON output. SIGINT and SIGTERM exit with 128 plus the signal number and print nothing.
- Error sites that reported the catch-all `commandFailed`: 195 before; 32 remain without a specific code, 21 of them in files this wave could not edit and 11 internal pipe failures where the catch-all is accurate.
- The envelope's `command` is now the full path (`hinge set`, not `hinge`), and `error` is required exactly when `didError` is true.
- `shutdown`, `clipboard`, selected screenshots and recordings now print text by default and a compact result with `--output json`; their full receipts moved behind `--verbose`.
- Convention for plain-text success: a command that reads or changes state prints that state in a few lines; input commands print nothing, except `tap`, `slider` and `batch`, which keep the "✓" line they printed in v1.8.0; media commands print the file path.
- Run live on the iPhone simulator in plain and JSON form, success and one failure, with each JSON result validated against both schemas: `describe-ui`, `list-simulators`, `displays`, `settings show` and `set`, `status-bar`, `location scenarios`, `doctor`, `clipboard copy`, `init`, `tap`, `key`, `swipe`, `screenshot`, `record-video`, `batch`, `shutdown`. On the Duo: `displays`, `hinge read` and `set`, `rotate`, selected screenshot and recording.
- Playground groups: clipboard passed on the iPhone; Duo media 18 of 18; Duo keyboard interruption groups 5 of 5. Two Duo groups could not run because of the Duo display problem described under Phase 8.
- Not run live: `settings location set` and `clear`, and a successful selected slider move.

## Phase 6: `axe settings` command

One command for device-wide settings on simulators and physical devices: appearance (light and dark),
Liquid Glass, colour filters, text size, Reduce Motion, Increase Contrast, Show Borders, Reduce
Transparency, VoiceOver, location and status bar overrides.

- [x] Design (uses `devicectl device settings`, `info` and `simulate`, which work for both simulators and devices on Xcode 27.2)
- [x] Implementation: `settings show`, `settings set`, `settings location`, `settings status-bar`
- [x] Unit tests
- [x] Verified on a simulator
- [x] Verified on the iPhone and iPad, with the original settings restored
- [x] README, skill and CHANGELOG
- [x] Follow-up: a standard text size turns Larger Accessibility Sizes off again (commit `01ac672d3`; `devicectl info appearance` showed the flag true after an accessibility size and false after `large`)

Verification (commit `198a1e702`):

- `swift test --skip Playground` passed 883 tests (872 before, 11 new in `SettingsTests`).
- Timings on the simulator, median of 5: `show` 0.26 s, one-option `set` 0.47 s. `show` on a device takes about 1 s.
- The orchestrator re-ran `settings show`, `settings set --appearance dark` and back, the JSON form, the no-option error (exit 64) and an unknown UDID (`targetNotFound`, exit 1) on the simulator, and `settings show` on the iPhone.
- After the device checks, `show` on the simulator, iPhone and iPad matched the output recorded before them.

| Setting | Simulator | iPhone | iPad |
| --- | --- | --- | --- |
| Appearance dark and back | pass; screenshot brightness 0.65 to 0.26 | pass | pass |
| Text size (all 12 on the simulator; one step on devices) | pass | pass | pass |
| Increase Contrast | pass | pass | pass |
| Reduce Motion, Reduce Transparency, Show Borders, Liquid Glass opacity | pass | not tested | not tested |
| Colour filter (4 types, intensity, off) | pass | not tested | not tested |
| VoiceOver on, then off at once | pass | pass | pass |
| Location set and clear | pass | pass | pass |
| Status bar preset, set and clear | pass | `settingUnsupported` | `settingUnsupported` |
| Liquid Glass style (clear or tinted) | `settingUnsupported` | not tested | not tested |

iOS 27.2 offers only one Liquid Glass style, so `--liquid-glass` fails with `settingUnsupported` before
changing anything. Devices do not support status bar overrides.

## Phase 7: gestures

- [x] Swipe works on simulators and the Duo without extra flags
- [x] Pinch in and out works without `--input-mode selected`; `gesture pinch --scale 2` alone pinches at the screen centre
- [x] Drawing: `axe draw <x,y> <x,y> … [--close] [--duration s]` for arbitrary shapes, also as a batch step
- [x] Draw and pinch on the physical devices: draw passed on both; pinch failed on both with `pointOutsideDisplay`, was fixed (`2faeeedbc`) and now passes on both (Phase 8)
- [x] Playground screens that record pinch scale and drawn paths (Drawing and Zoom)
- [x] End-to-end checks for each on the iPhone, iPad and Duo simulators

Verification (commits `abedff34f`, `f53c105bf`, `f75a93767`, `3d3edfeeb`):

- Unit tests: 938 at the end of this wave, including new `DrawTests` and `GestureDefaultRouteTests`. A unit test pins the events `drag` sends, which are unchanged: `drag` is now the two-point case of the same stroke builder.
- New Playground suites, all passing: Drawing 5 of 5 and Zoom 2 of 2 on each of the iPhone, iPad and Duo.
- Existing groups rerun: iPhone core 9 of 9, agent drag 7 of 7, agent pinch 8 of 8; iPad core 9 of 9, ordinary regression 8 of 8; Duo gesture coverage 28 of 28, pair coverage 28 of 28, motion options 6 of 6, agent drag 7 of 7, agent pinch 8 of 8. iPhone ordinary regression 7 of 8: the one failure is the typing race fixed separately in `be2335b1e`.

| Simulator | Triangle sent with `--close`, 1.5 s | What the app recorded | Pinch with defaults: scale 2, then 0.5 |
| --- | --- | --- | --- |
| iPhone | 201,335 314,714 88,714 | start and end 201,335; bounds 88,335,314,714; one contact; 1.99 s | 1.75, then 0.92 |
| iPad | 410,376 649,964 171,964 | start and end 410,376; bounds 171,376,649,964; 1.97 s | 1.86, then 1.00 |
| Duo | 191,269 298,550 84,550 | start and end 191,269; bounds 84,269,298,550; 1.93 s | 1.60, then 0.91 |

- The recorded 16-point paths were within 4 pt of the expected path in every case.
- Timing on the iPhone, median of 7, old and new builds alternated: swipe 0.685 s old and 0.687 s new; drag 0.849 s old and 0.840 s new.
- A drawn stroke takes about a third longer than `--duration` (1 s requested records about 1.35 s), the same per-move cost `drag` already has.
- Not verified: physical devices; a simulator without the DTUHID touch service (it should refuse with `inputUnavailable`); strokes longer than 1.5 s.

Verification of the Playground screens (commit `2c7044ad1`), on the iPad simulator with the pre-audit CLI:

- `axe drag` from (100, 300) to (600, 500): the app recorded start `100.0,300.0`, end `600.0,500.0`, 61 samples, one contact, and a 16-point path within 1 pt of the line.
- A five-point square drawn with `touch --down` moves and one `touch --up`: the recorded 16-point path matched exactly, length 750.0.
- `gesture pinch --scale 2` zoomed to 1.82 and `--scale 0.5` back to 1.01; the app counted two zoom gestures, `in` then `out`. The scale lands about 10% short of the request, so checks assert direction and a range.
- The orchestrator viewed the screenshot: the line and the square are both drawn.

## Phase 8: verification

- [x] Baseline: full simulator end-to-end run of the merged branch before any fix (`make e2e` in a separate checkout at `6ab92d88d`): invalid, see below
- [x] Second run on `v2` after the input-stack wave: iPhone 24 of 27 suites, iPad 5 of 5, Duo did not run
- [x] Third run on `v2` at `e45b0d3db` (03:28, 70 minutes, one agent still testing on other simulators): 43 of the 101 planned suites ran and 38 passed; the Duo stopped after 7 suites
- [x] Targeted rerun of the 5 failed suites and the new ordinary suites on a quiet machine at `a35e1270d`
- [x] Fourth run on `v2` at `cc39c8d49`, simulators rebooted first, stopped by the owner after 2 h 20 min: iPhone 34 of 34 passed, Duo 47 of the 51 that ran; 13 Duo and 11 iPad suites did not run
- [x] Isolated reruns of the four failed Duo suites: all four pass (three after fixes `edbb353fe` and `6463de619`)
- [x] Isolated run of the 13 Duo suites the fourth run did not reach: 9 passed; the other 4 passed when rerun alone (one after a script fix, `c06e149e8`)
- [x] Triage of the three failing iPhone cases: none is a regression (see below)
- [x] Unit tests at `c06e149e8`: `swift test --skip Playground` 845 of 845 in 117 suites; script tests 19 of 19
- [x] Zoom suite on all three simulators after the pinch fix: passes (the iPad on a rerun)
- [x] Simulator end-to-end suites affected by the changes: iPhone 34 of 34 at `cc39c8d49`; Duo 64 of 64 passed at least once at `cc39c8d49` or later, 8 of them only on an isolated rerun; iPad 11 of 11 at `e45b0d3db` and `a35e1270d`, not rerun after the last input fix
- [x] Device end-to-end suite (`make e2e-devices`) on the iPhone 16 Pro Max and iPad Pro at `25dfab0ca`: 21 of 23 checks; the 2 pinch failures fixed (`2faeeedbc`) and that check rerun alone, passing on both
- [x] Taps and typing: verified on the iPhone, iPad and Duo simulators by the suites above, and on both devices ("coordinate taps", "typing and keys" and "element tap and point lookup" pass)
- [x] Performance against the pre-audit build (`scripts/bench-quick.py`, 7 pairs, iPhone 18 Pro simulator): no regression in two runs

Baseline run (`e2e-results/20261109T222215Z` in the verification checkout, 58 minutes): FAIL, for two
environmental reasons, so it says nothing about the code.

- iPhone: all 27 suites failed. A "VoiceOver Gestures" system alert covered the Playground. It appeared when the settings checks turned VoiceOver on, and it stays up after VoiceOver is turned off. One tap on OK dismissed it.
- Duo: only 4 suites ran. `axe displays` did not succeed within the 180-second boot budget for one group while three agents were building and testing (load average up to 145 on 18 cores).
- iPad: all 5 suites passed.

Second run (`e2e-results/20261109T232340Z`, 47 minutes, on `v2` after the input-stack wave): 194 cases
ran, 3 failed. No Duo suite ran: `axe displays` refused for the whole 180-second budget with "The
screens were still changing after 8 s". `devicectl device info displays` showed why: the outer screen
active and the inner screen inactive but with its backlight still `activeOn`, which AXe reads as a fold
in progress. Opening and closing the hinge once cleared it. Three later reboots of the same simulator
(closed, shut down while open, and the test matrix's own sequence) all settled within 20 seconds, so the
trigger is not yet known. The same state appeared on a second Duo simulator used by an agent.

Triage of the three iPhone failures from the second run:

- Typing and Return (selected): a race in the test. It typed 0.01 s after the tap, before UIKit scrolled the field 17 pt above the keyboard, and AXe correctly refused a target that moved. The test now waits for the settled keyboard (`be2335b1e`); 3 of 3 passes afterwards.
- Agent slider interior value: load-dependent. The pre-audit binary fails the same cases under the same load. Each pickup read launches a child `axe` process, and under load about 11 s of the fixed 15 s budget goes there. No change tonight; listed under Open items.
- Agent focus-and-type: the one accessibility read after typing hit its 8 s limit under load. 3 of 3 passes on rerun; no change.

The machine load during these runs was 8 to 261 on 18 cores, so a clean end-to-end verdict needs a run with no agents working.

Duo "screens still changing" refusal, investigated and fixed (merged into `v2`):

| Scenario | Trials | Inner screen reported lit while inactive | Cleared by itself |
| --- | --- | --- | --- |
| Close from 180°, idle machine | 19 | 1.9 to 3.2 s | yes |
| Close from 120° and from 90° | 10 each | 2.2 to 3.2 s | yes |
| Close from 180°, load average 80 to 240 | 31 | 2.5 to 3.6 s | yes, except one stale case |
| Open to 180° | 10 | none seen | yes |
| Reboot while closed | 4 | about 8 s | yes |

- Trigger: under heavy CPU load, CoreDevice's display report misses an update and stays stale (2 of about 65 closes; once for over 5 minutes). SpringBoard's log shows the inner screen did turn off. A hinge move or an app launch refreshes the report; it never clears by itself. A running AXe broker or a recording is not the cause.
- New rule: a lit inactive screen is still treated as a fold in progress, unless the hinge is at rest at an end stop with the matching screen active, the active screen is lit, and the whole report and the hinge reading have been identical for 5 seconds. The proof is cached per simulator, so only the first command waits.
- Why it cannot bind the wrong screen: during a real close the outgoing screen stays flagged active for up to 1 s at hinge 0, which the posture check refuses; the only lit-inactive shape that fits the hinge is a close's dwell, which ended within 3.5 s in 66 closes with the correct flag throughout; a stale report that flags the dark screen active is still refused (taps bound there never reached the app).
- Red and green: in the natural stale state the old build's `axe displays` refused after 8 s and the new build answered in 5.3 s. With the stale report injected, the first tap took 5.9 s, later taps 0.4 s, and all landed. Over 20 open and close cycles, every accepted tap bound the correct screen.
- Tap timing on the Duo in the normal state, median of 7: 0.423 s before, 0.390 s after.
- Not conclusive: Duo matrix groups run under load averages of 100 to 240 failed on both the old and the new build (app launch failures and the known early-boot accessibility wedge), so they need the quiet final run.

Third run (`e2e-results/20261110T032721Z`, 70 minutes, `v2` at `e45b0d3db`): 43 of the 101 planned suites ran: iPhone 26 of 29 passed, iPad 7 of 7, Duo 5 of 7. The Duo part stopped at its seventh suite when its input was quarantined, so 57 Duo suites did not run. An earlier version of this log said "96 of 101 suites passed"; that wrongly counted the suites that never ran as passes. The ordinary-suite agent was still running its own simulators until about 04:00 (load average up to 370), so the run was not quiet. The five failures:

| Suite | Failure | Verdict |
| --- | --- | --- |
| iPhone `PlaygroundAgentBatchTests` | Malformed batch file reported `readFailed` | Real regression, fixed (`5b2427fd1`); passes on rerun |
| iPhone `PlaygroundAgentSliderTests` | Two interior-value cases ran out of time (13 to 14 s) | Load; passes on the quiet rerun |
| iPhone `PlaygroundAgentKeyComboTests` | Two taps refused after an observation timed out | Load; passes on the quiet rerun |
| Duo `PlaygroundDuoCoreTests` | `simctl launch` returned no process for the first test | Simulator launch failure under load; passed in the fourth run |
| Duo `PlaygroundDuoScrollCoverageTests` | A swipe stopped because the display feed was 0.57 s old (limit 0.5 s); cleanup uncertain, input quarantined | Load; passed in the fourth run. The quarantine then correctly blocked every later Duo input until I rebooted that simulator and removed the record. |

Targeted rerun on a quiet machine (`e2e-results/final-targeted-1`, 23 minutes, `v2` at `a35e1270d`, 19 suites): the three iPhone agent suites passed, all five iPad ordinary suites passed, and four of the six new ordinary iPhone suites passed. `PlaygroundOrdinaryBatchTests` and `PlaygroundOrdinaryButtonTests` failed with `DTUHID guest barrier timed out`, which led to the fix in `cc39c8d49` (Phase 2). The Duo suites did not run because of the quarantine record above.

Fourth run (`e2e-results/20261110T053045Z`, `v2` at `cc39c8d49`, quiet machine): started as a last full run because `cc39c8d49` changes every plain input command. The owner stopped it after 2 hours 20 minutes: a full run is too expensive for one fix, and a few plain-input suites would have covered that change. The rule is now in `AGENTS.md` (Build and test). What it showed before it was stopped:

- iPhone: 34 of 34 suites passed, including the two ordinary suites that had failed with `DTUHID guest barrier timed out`.
- Duo: 51 of 64 suites ran, 47 passed. This was the first time since the audit began that more than 7 Duo suites ran.
- Not run: 13 Duo suites and all 11 iPad suites. The iPad suites last passed at `e45b0d3db` (7 suites) and `a35e1270d` (5 ordinary suites).

The four Duo failures, each rerun alone (`e2e-results/duo-isolated-1` on the old build, `duo-isolated-2` at `6463de619`):

| Suite | Cause | Result |
| --- | --- | --- |
| `PlaygroundDuoAgentInterruptionTests` (11 issues) | The test launched its interrupted input without `--view full`, so the compact reply lacked the `kind` and `replayed` fields it decodes. Stale since `7c95e5f9e`. | Test fixed (`6463de619`); passes |
| `PlaygroundDuoLegacyBatchInterruptionTests` (2) | The audit added `--verbose` and a ban on the string "FBSimulatorControl" in the same change (`8f8f4a061`); the verbose loader log always prints that string. | Test now bans the error type name (`6463de619`); passes |
| `PlaygroundDuoTapWaitTests` (2) | The test passed `--poll-interval` with a zero wait, which `4b859379d` made an argument error. | Test fixed (`6463de619`); passes |
| `PlaygroundClipboardTests` (9) | Every accessibility read on that boot timed out after 8 s: the known early-boot accessibility wedge of iOS 27.2, which lasts until reboot. | 9 of 9 pass alone on the unchanged build; no change |

The tap-wait logs also showed a product bug: a selected tap whose wait timed out printed "The operation couldn't be completed. (AXe.SelectedAXWaitFailure error 1.)". It now prints "The control did not become ready before the wait ended. No input was sent." (`edbb353fe`, with unit tests; the tap-wait suite now refuses that text in every failing case).

The 13 Duo suites the fourth run did not reach (`e2e-results/duo-remaining-13`, `v2` at `6463de619`, 25 minutes, load average 25 to 40 from system daemons and six idle simulators): 9 passed, 4 failed. Each failed suite was then rerun alone with the other simulators shut down (`duo-isolated-3`, `duo-isolated-4`):

| Suite | Failure in the 13-suite run | Result alone |
| --- | --- | --- |
| `PlaygroundDuoTests` | Accessibility read failed with "No translation object" (early-boot wedge) | Passes |
| `PlaygroundDuoInterruptionTests` | Same | Passes |
| `PlaygroundDuoHardwareInterruptionTests` | Five reads refused with "The screens were still changing after 8 s" | One case then failed with `KeyError('home')`: the proof script read the held Home receipt under a key that `9cfd54a05` merged into `button`. Script fixed (`c06e149e8`); passes |
| `PlaygroundDuoHeldModifierTests` | One hold stopped because the motion feed was 0.51 s old (limit 0.5 s) | First rerun: `simctl launch` returned no process for a different case. Second rerun: passes |

So of the Duo failures seen since the fourth run began, 4 were stale test or script expectations left by the audit (fixed) and 6 were refusals or launch failures on a slow or freshly booted simulator that passed on rerun. The logs also exposed one product bug (the wait wording, fixed). No Duo suite fails at `c06e149e8`, but the last group shows the Duo suites are sensitive to machine load; see Open items.

Background load found on the morning of 10 November: `PerfPowerServices` at about 150% of a core and Spotlight at about 100% (indexing is enabled on `/Volumes/Developer`), plus six idle booted simulators. Seven leftover wait loops from the night were also found and stopped; they only slept. The idle simulators are now shut down.

Physical devices (`e2e-results/devices-20261110T093536Z`, `v2` at `25dfab0ca`, about 6 minutes): the owner made the devices reachable again at 09:35. 21 of 23 checks passed.

| Check | iPad Pro (11-inch, M1) | iPhone 16 Pro Max |
| --- | --- | --- |
| Doctor | ready | ready |
| Coordinate taps | 2 exact, 970×1389 points | 2 exact, 440×956 points |
| Typing and keys | pass | pass |
| Draw a closed triangle | pass, 1.29 s | pass, 1.27 s |
| Pinch in and out | FAIL `pointOutsideDisplay` | FAIL `pointOutsideDisplay` |
| Element tap and point lookup | pass | pass |
| Screenshot | 1940×2778 upright | 1320×2868 upright |
| Raw stream, MP4 recording | pass | pass |
| Native H.264 over 20 s | 288 frames | 1008 frames |
| Rotation with taps | 4 turns confirmed | 3 confirmed, 1 unconfirmed (the tap after it landed exactly) |
| Both at once: capture and input | pass | pass |

Pinch: without `--radius` a pinch started a quarter of the shorter side from the centre, so `--scale 2` ended exactly on the screen edge (x = 0 and x = 440 on the iPhone). A device refuses a point on the edge; a simulator accepts it. The default radius is now reduced when needed so the wider end stays 16 points inside the screen (`2faeeedbc`, unit tests). Rerun of that one check with the new `AXE_E2E_CHECKS="pinch in and out"` option (`ba8619661`; `e2e-results/devices-20261110T094519Z`): iPad 1.00 → 1.81 → 0.98, iPhone 1.00 → 1.68 → 0.97, both pass.

The pinch fix also changes the default radius on simulators, so `PlaygroundZoomTests` alone was run on all three (`e2e-results/zoom-isolated-1` and `-2`, `v2` at `ba8619661`): iPhone and Duo passed; the iPad failed once with a default-pinch zoom of 1.27 (the check needs more than 1.3) and passed on rerun with 1.82, the same value as before the change. Fourteen isolated pinches on that simulator, eight with the new default and six with the old 205-point radius, gave 1.82 to 1.91, so the 1.27 was not caused by the radius. The measured zoom depends on when the app's recogniser sees the first movement, which varies when the machine is busy.

Performance (`scripts/bench-quick.py --pairs 7`, baseline the pre-audit build `0aa6ed21b`, candidate the payload built at `6463de619`, iPhone 18 Pro simulator). There is no v1.8.0 release binary on this Mac, so this is not the release comparison that `AGENTS.md` asks for.

| Command | Run 1 (load 39): baseline, candidate | Run 2 (load 31, all other simulators off): baseline, candidate |
| --- | --- | --- |
| cold `describe-ui` | 0.160 s, 0.161 s | 0.126 s, 0.121 s (faster in 7 of 7 pairs) |
| selected `describe-ui` | 0.174 s, 0.183 s | 0.105 s, 0.101 s |
| selected tap | 0.237 s, 0.253 s | 0.191 s, 0.183 s |
| agent `describe-ui` | 0.129 s, 0.158 s | 0.121 s, 0.108 s (faster in 7 of 7) |
| `describe-ui` | 0.130 s, 0.139 s | 0.126 s, 0.117 s (faster in 7 of 7) |
| `key` | 0.303 s, 0.315 s | 0.288 s, 0.275 s (faster in 7 of 7) |
| `tap` | 0.174 s, 0.195 s (slower in 6 of 7 pairs) | 0.162 s, 0.153 s (faster in 7 of 7) |

Both runs ended "No regression". Run 1's plain `tap` was 15 ms slower in 6 of 7 pairs, which is why the run was repeated; in run 2 the candidate was faster in every pair, so run 1's difference was noise from the busy machine. The Duo was not timed in this pass.

Ordinary-simulator coverage (merged as `b623e4f21` to `963cae85f`): 17 legacy end-to-end files that `make e2e` never ran were run once through their old path (all passed), then replaced by five matrix suites, 54 cases on the iPhone and 50 on the iPad, plus unit tests for option refusals and `list-simulators`. `make e2e` now plans iPhone 34 suites and 232 cases, iPad 11 and 80, Duo 64 and 521. The unit count fell from 958 to 845 because those files are gone; nothing that ran before was dropped. Not covered: ordinary BGRA streaming (output has padded rows and no frame boundaries) and ordinary landscape (`rotate` is Duo-only by design).

Follow-ups: document that turning VoiceOver on shows this alert; keep agents off the E2E simulators
(already the rule; the settings agent ran before the rule existed).

## Phase 9: documentation

- [x] README: rewritten as a user guide, 647 lines to 302
- [x] Skill (`Skills/CLI/axe`) and its bundled copy
- [x] CHANGELOG: the unreleased section now describes v2 as its net change against v1.8.0 (about 210 bullets to 25)
- [x] `docs/device-support.md`: the 590-line working log replaced by a 57-line design and limitations document (the log stays in git history)
- [x] Command help text (4 commits: 44 help pages from 8,346 words to 6,829; `batch` 831 words to 402; only help strings changed)

Verification (commits `762e228b3` to `cb6cc95f2`):

- Every command line and JSON shape in the README was run or read from `--help` and the schemas; example output came from a booted iPhone simulator.
- The doc-checking unit tests (21), the script tests (19, including the Playground count check) and `scripts/check-changelog-released.py v2` pass.
- `skill-check` 1.2.0 on `Skills/CLI/axe`: 100 of 100, no errors or warnings; `diff -r` against the bundled copy is clean.
- CHANGELOG "Fixed" keeps only bugs confirmed to exist in v1.8.0 (110 bullets to 7); attributions #64, #68, #77 and #80 are kept.
- Left out because they could not be verified: Duo `displays` and `hinge` example output (described in words), and `button siri` on physical devices.

## Phase 10: drawing evidence, PencilKit and the competitor comparison (10 November)

- [x] Drawing shown on a simulator and both devices: nine strokes (star, house, "AXe", wave, 120-point spiral) with `axe draw` on the iPhone 18 Pro simulator, the iPhone 16 Pro Max and the iPad Pro. The app counted 9 strokes on each. Screenshots in `e2e-results/drawing-demo/`.
- [x] A PencilKit screen in the Playground (`Sketch`, `c1995e53f`): a `PKCanvasView` with the system tool picker. A finger draws, so `axe draw` leaves real ink. The screen reports the stroke count, the selected tool and the last stroke's ink.
- [x] A painting made with axe alone (`scripts/demos/paint-sunset.py`): a sunset with a sun, mountains, a tree, a boat, stars and birds. 78 strokes from 235 axe commands in 4.5 minutes on the iPhone 18 Pro simulator. Tools and line weights are chosen in the tool picker by accessibility label, opacity by dragging the picker's slider, colours by tapping the system colour picker's grid. Picture and recording: `e2e-results/sketch-demo/sunset-iphone-sim.png` and `.mp4` (keep).
- [x] End-to-end checks for it (`ea1115840`): `PlaygroundSketchTests` (4 cases, on the iPhone, iPad and Duo profiles) and a device check, "PencilKit ink and tool picker". Run since in isolation: the suite, now 5 cases, passes on the three simulators and the device check on both devices, at `c96e375c9` (Phase 12).
- [x] Gesture conveniences that FlowDeck or RocketSim have and AXe lacks: closed, item by item, in Phase 11

What the painting found:

- The pen's line gets thinner as the finger moves faster, so fills made with it leave gaps. Monoline keeps one width (about 7 points at "Very Heavy") and is opaque, so every solid shape uses it. The marker blends like a highlighter and suits the sky and water washes only.
- `axe slider --id Opacity --value 100` fails on the tool picker's opacity slider with `unsupportedValueDomain`: the slider reports its value as "80%" and no numeric range. The script drags the knob instead. Not fixed.
- The system colour picker draws in another process and exposes no elements, so its grid is tapped by position (measured for a 402-point-wide iPhone).
- A tap sent 0.6 s after the picker expanded was ignored once; the script checks that the colour picker opened and taps again.

Gesture and drawing commands compared (FlowDeck 1.34.0 `flowdeck ui simulator`, RocketSim 16.8.0 `rocketsim interact`, both read from the installed command lines):

| Capability | AXe | FlowDeck | RocketSim |
| --- | --- | --- | --- |
| Tap by point or element | yes | yes | yes |
| Long press | point: `touch --down --up --delay`; element: agent `--ref` only | `tap --duration`, point or label | `long-press`, point or selector |
| Double tap | point; element: agent `--ref` only | point or label | no |
| Two-finger tap and hold | yes, two points | no | `--touches 2`, point or selector |
| Swipe between points | yes | yes | yes |
| Swipe by direction | presets `scroll-*`, fixed length; inside an element with agent `--ref` | direction and `--distance` | direction; from an element |
| Hold, then drag (reorder) | `drag` rests briefly, not adjustable | `swipe --hold` | no |
| Scroll until an element shows | no | `scroll --until` | no (pages only) |
| Edge and system swipes | left, right, top and bottom edge presets | `back` | back, Notification Centre, Control Centre |
| Pinch | yes, centre, radius, scale | yes | no |
| Rotate | yes | yes | no |
| Two-finger swipe | yes | no | no |
| Draw a path of points | `draw`, up to 1,000 points | no (`touch` has down and up only) | no |
| Touch down, move, up | yes | down and up | no |
| Physical iPhone and iPad | yes | no | no |

AXe has every gesture type the other two have and is the only one that can draw. Its gaps are conveniences: a long press or double tap on an element without agent mode, an adjustable hold before a drag, scrolling until an element is visible, a distance for direction swipes, and a Control Centre swipe.

## Phase 11: gesture gaps, bugs from the painting and the remaining refactors

Gaps against FlowDeck and RocketSim (from the table in Phase 10), all closed in `a551b96ff`:

- [x] G1. Long press on an element: `tap --hold <seconds>` with `--id`, `--label`, `--value` or a point
- [x] G2. Double tap on an element: `tap --count 2`
- [x] G3. Two-finger tap on an element: `tap --touches 2` (two contacts 40 points apart; with `--hold`, a two-finger long press)
- [x] G4. Hold before a drag: `drag --hold <seconds>`
- [x] G5. Scroll until an element is visible: `gesture scroll-* --until-id` or `--until-label`, with `--max-swipes` (default 10)
- [x] G6. Distance for direction swipes: `gesture scroll-* --distance <fraction of the screen>`
- [x] G7. Control Centre: the `swipe-from-top-right-corner` preset

Evidence for G1 to G7:

- Unit tests: 13 new (`GestureConvenienceTests`); the whole suite passes, 858 tests.
- Live on the iPhone 18 Pro simulator and the physical iPad Pro, read back from the Drawing screen, which records every contact: `tap --hold 1.2` one contact of 1.20 s (1.21 s on the iPad); `tap --id --hold 0.8` 0.80 s at the element's centre; `--count 2` two contacts; `--touches 2` two fingers; `drag --hold 0.7` 1.36 s against 0.72 s without it, both 200 points long; `scroll-down --distance 0.5` moved 437 of 874 points (694.5 of 1389 on the iPad); `scroll-up --until-id` found a row 14 below the last visible one after 2 scrolls, sent nothing on a second run ("after 0 scrolls") and failed with `elementNotFound` for a missing element.
- Control Centre opened on the simulator from the home screen and on the physical iPad from the Playground; on the iPad it was closed again with a tap and the device stayed unlocked. It does not open from a screen that defers system gestures (the Drawing screen shows the system's grabber instead), as a finger would not.
- End-to-end: a new suite, `PlaygroundGestureConvenienceTests` (8 cases), passes alone on the iPhone, iPad and Duo simulators (`e2e-results/sketch-gestures-2`). Two new device checks: "long press and other touch gestures" passes on both devices; "scroll distance and scroll until" passed on the iPhone and failed once on the iPad when a screen read taken while the list was still moving came back invalid. Scroll-until now retries that read up to three times (`47f7cec06`).

Bugs and limits found while painting:

- [ ] B1. `axe slider` fails with `unsupportedValueDomain` on the tool picker's opacity slider. Not fixed. The slider is not a native slider underneath: it reports its value as text ("80%"), a minimum and maximum of 0, and none of the scrubber geometry AXe's slider code reads. A first attempt (treat a percentage as 0 to 100) got past the range check and failed at the next one, so it was reverted. A real fix is a second strategy for sliders without native geometry: drag along the frame and read the value back. Workaround: `drag` the knob
- [x] B2. A tap sent just after the tool picker expanded or scrolled did nothing. Cause found: iOS does not deliver a tap that lands while a scroll view is still gliding or bouncing back; the touch only stops the motion. Scroll-until now waits until two reads of the screen match before it reports success (`4b6b93964`), so the next command can tap
- [x] B3. The system colour picker exposes no accessibility elements (it draws in another process). A system limit. The Sketch screen now has ten named colour swatches (`sketch.colour.<name>`), so checks pick colours without it
- [x] B4. The painting script's colour grid positions are measured for one screen size. Unchanged in the demo script, which says so; the end-to-end checks use the swatches instead and run on every screen size

PencilKit checks:

- [x] `PlaygroundSketchTests` alone on the iPhone, iPad and Duo simulators: 4 of 4 cases on each (`e2e-results/sketch-isolated-1`), and "PencilKit ink and tool picker" on both devices after the check was changed to use only elements a device lists (`cea002db1`)
- [x] A picture in the checks, first version (`4c6501a46`): sky, grass, a sun, a house, a tree and two birds. It passed on both devices and all three simulators, and the owner found it crude
- [x] A shaded 3D car instead (`ad67ba737`). `scripts/demos/car_picture.py` holds a small 3D model of a coupe, lights it, projects it and emits flat faces far to near, each in one of five tones of red, over watercolour washes, a crayon road and a soft cast shadow, with fountain-pen lines, pencil hatching and highlights. `scripts/sketch_picture.py` plays that list through the axe CLI on a simulator or a device, and both the simulator case and the device check run it. Painted once on the iPhone 18 Pro simulator: 161 strokes, 23 inks, 296 axe commands, 183 s (`e2e-results/sketch-demo/car-iphone-sim.png`). It now passes in the checks on the iPhone, iPad and Duo simulators (`e2e-results/sketch-car-5`) and on the iPhone 16 Pro Max and iPad Pro (`devices-20261110T141600Z`: 163 and 164 strokes, 23 inks), at `c96e375c9`; what it took is in Phase 12
- [x] Scrolling inside one strip and stopping at its end (`95335a390`, `6a5eaab54`, `4b6b93964`), after the owner watched a probe script bounce the tool picker against its end: `swipe` takes `--until-id`/`--until-label`, scroll presets take `--inside-id`/`--inside-label`, an element counts as on screen only when a lookup at its centre finds it, and the loop stops with `elementNotFound` as soon as a scroll moves nothing. On the simulator, `gesture scroll-left --inside-id Drawing-Palette --until-label Watercolor` took 2 scrolls and 3.2 s, and a tool that does not exist failed after 2 scrolls in 3.8 s instead of 10. Unit tests: 17 in `GestureConvenienceTests`; whole suite 861

Input-stack refactors carried over from Phase 4:

- [x] SEL-16. `SelectedHIDRequest` now has header fields and one `Payload` enum instead of thirteen optional fields (`986ecf927`). A mixed request cannot be built or decoded, and the validation that policed mixes is gone; 42 files, 21 fewer lines. Unit suite passes. End to end, run alone at `76f538fd9` (`e2e-results/sketch-sel16-1`): 17 of 17 suite runs passed across the three simulators (core, agent, agent pinch, ordinary regression and Sketch on the iPhone and iPad; Duo core, hardware, selected batch keyboard, selected Home batch, hinge window, agent, agent pinch and Sketch on the Duo), and 6 of 6 device checks
- [x] SEL-17, in the narrower form the measurement supported (`d4b9952fd`): plain tap, swipe, drag, draw, scroll presets and complete touch let a running broker bind the screen, as selected input does. Keyboard commands and split touches keep their route, because selected input has different rules for them. Detail and evidence under "SEL-17 change" in Phase 12

## Phase 12: device speed, the Device MCP comparison and scroll-until (10 November, afternoon)

The owner found device commands far too slow while watching the car being painted on the iPad, and asked for the cause and a comparison with Device MCP.

Where the time went, measured on the iPhone 16 Pro Max (iOS 27.2, USB):

- [x] Every command made the device broker run `devicectl` twice before doing anything: device details, then lock state, 0.25 s each. A coordinate tap took 0.60 s, of which the touch was 0.07 s. `devicectl --version` alone takes 0.19 s, so the cost is starting the tool, not the query.
- [x] A read of the accessibility tree is a new request to the device each time, and the wait is on the device: the first part of the tree arrives after about 0.9 s and the identifiers in a second part, about 40 ms per element in all. The broker sits idle in `poll` meanwhile, and turning the tree into JSON takes 0.01 s. Keeping accessibility switched on between reads did not shorten it, and a held subscription sent nothing in 4 s after a tap changed a label, so each read has to ask.
- [x] `tap --id`, `--label` and `--value` read the tree twice and compared the target before tapping.
- [x] The device does not offer its lock state over the tunnel: the request was sent to every `com.apple.coredevice.*` service and each answered "not implemented". So the lock check cannot be made cheaper than a `devicectl` run.

Changes (`7ca36099c`):

- The broker skips the two readiness reads when it sent input to the device in the last 25 seconds, the quiet gap a batch already used. A failed operation or `button lock` ends that. After a quiet gap the first command pays the 0.5 s again (measured: 0.64 s, then 0.10 s).
- A tap by selector taps from one read. A target that appeared while `--wait-timeout` was polling is still read a second time and refused with `targetChanged` if it moved.
- Tried and withdrawn: running the two `devicectl` reads at once. Right after it, three commands in a row failed with "devicectl device info … The operation failed" after 10 s each, then recovered. I could not show that the parallel reads caused it, so they run in sequence as before.

| iPhone 16 Pro Max | AXe before | AXe now | Device MCP 0.9.0 |
| --- | --- | --- | --- |
| Tap at a point | 0.60 s | 0.10 s | 0.055 s |
| Tree after a tap | 1.86 s | 1.4 s | 1.6 to 1.8 s |
| Tree with no input before it | 1.86 s | 1.86 s | 1.0 s without identifiers; 0.01 s from its cache |
| Tap by label | 2.8 s | 1.45 s | 1.75 s |

Device MCP (Proxyman, `/Applications/Device MCP.app`), driven through its `device-mcp` bridge and sampled while it read (`e2e-results/device-perf/device-mcp-sample.txt`, `device-mcp-log.txt`):

- It waits on the device for the tree exactly as AXe does: its session thread is parked in `kevent` for the whole read and parsing the dump takes 6 ms of 5.9 s sampled. It uses the same accessibility service and the same HID service.
- It is one long-running app that keeps its connections, so a tap costs 0.055 s with no process start and no readiness check. It opens its own tunnel through usbmux and never calls `devicectl`, which is why it listed the iPad as ready while CoreDevice could not answer for it.
- Its first answer is a "quick pass" tree that may lack identifiers (it does not wait for the second part), and it serves a tree from a cache for a few seconds. After a tap made outside it, it returned the old tree in 0.00 s ("Selected: Row 14" when the screen showed Row 17).
- The owner's decision: the tree wait is the device's and is the same in both, so it stays.

Scroll-until skipped its target (found by the isolated rerun at `a1b74d1c3`, `e2e-results/sketch-car-2`):

- [x] Cause: each step was a flick. A `scroll-up --distance 0.4` moved the list 10.5 rows on a screen that shows 10, so a row could cross the screen between two reads. Each step now slows to a stop before the finger lifts, on simulators and devices, and moves exactly its own length (5 rows, at rest at once). By hand: the failing case finds row 22 in 3 scrolls on the iPhone simulator and row 40 in 4 scrolls on the physical iPhone, and the row is tappable straight away. Device MCP's `scroll_to` documents the same rule.
- [x] The picture player swiped the tool picker from a point on its colour button, where a drag moves or minimises the palette instead of scrolling the tools. It now swipes between the first and third tools.
- [x] The Sketch screen selects the pen on every visit. The system tool picker restores the last launch's tool, so the first check drew with whatever the car painting left selected.

Isolated reruns of the two suites the changes touch, never the full suite:

| Run | Commit | iPhone | iPad | Duo |
| --- | --- | --- | --- | --- |
| `e2e-results/sketch-car-2` | `a1b74d1c3` | Sketch 4 of 5, gestures 7 of 8 | Sketch 1 of 5, gestures 8 of 8 | Sketch 1 of 5, gestures 8 of 8 |
| `e2e-results/sketch-car-3` | `948517299` | Sketch 4 of 5 (the car stopped on "Monoline options"), gestures 8 of 8 | Sketch 5 of 5, gestures 8 of 8 | Sketch 5 of 5, gestures 8 of 8 |
| `e2e-results/sketch-car-4` | `04762105a` | Sketch 5 of 5 (car: 161 strokes, 23 inks, 172 s) | not rerun | not rerun |
| `e2e-results/sketch-car-5` | `c96e375c9` | Sketch 5 of 5, gestures 8 of 8 | Sketch 5 of 5, gestures 8 of 8 | Sketch 5 of 5, gestures 8 of 8 |

- [x] The last iPhone failure: a tool selected at the edge of the picker's strip slides into view, so the tap that opens its options landed where it had been. The player now waits until two reads agree on the tool's frame (`04762105a`).
- [x] By hand with the same player: the car on the iPad Air simulator (164 strokes, 170 s, `e2e-results/sketch-demo/car-ipad-sim.png`) and on the iPhone 18 Pro simulator (161 strokes, 183 s).
- [x] Rerun on the devices after the owner restarted `CoreDeviceService` (about 13:38): see below.
- Unit tests: 867 of 867 at `c96e375c9`. Script tests: 19 of 19.

Device rerun of the two changed checks, both devices each time (`make e2e-devices` with `AXE_E2E_CHECKS`):

| Run | Commit | iPhone 16 Pro Max | iPad Pro |
| --- | --- | --- | --- |
| `devices-20261110T133900Z` | `588a1e9d0` | scroll passes; picker would not scroll to Watercolor | scroll passes; whole car painted, then every read failed |
| `devices-20261110T140550Z` | `5fdeccb7a` (replaced) | scroll passes; `ambiguousPoint` on the picker | the same |
| `devices-20261110T141600Z` | `c96e375c9` | both pass: 163 strokes, 23 inks, 314 s | both pass: 164 strokes, 23 inks, 403 s |

What the first two runs found:

- [x] A read of a large screen failed on a device. The device takes about 0.9 s plus 44 ms per element to send its tree (iPad Pro: 48 elements in 2.9 s, 148 in 7.3 s, 188 in 9.1 s), and a read was given 6 s, so any screen above about 115 elements failed with `treeUnavailable`. PencilKit lists each stroke as an element, which is how the car found it: after 141 strokes the iPad could not be read, and clearing the canvas brought reads back to 2.9 s. A read now has 20 s, about 330 elements (`eaf1d3a51`). This is a limit real apps would have met.
- [x] The second request for a tree made large reads slower. A device that had sent nothing after 2.5 s was asked again, and asking restarts a tree it is still building: 9.6 s for 148 elements with it, 7.3 s without. It now waits 6 s (`eaf1d3a51`). Recent runs show no cluster of reads 2.5 s slower than their neighbours, so the case it rescues is rare.
- [x] A short scroll-until step did not scroll on a physical iPhone. A 92-point swipe at the default 50 points a move has two moves, and with two the tool picker's strip stayed put; with ten it scrolled. A device step now has at least eight moves (`eaf1d3a51`). The iPad's lane was 102 points, three moves, which is why it worked there.
- [x] The Sketch canvas no longer lists its strokes as elements (`c96e375c9`), so the check's reads stay near 2 s on the iPhone however much is drawn. A first attempt made the canvas one element; it then covered the tool picker floating over it and a device refused every point of the picker with `ambiguousPoint`, because a device tree has no z-order.
- One read on the iPad took 11.2 s in the passing run, against 2 to 4 s for the rest; not investigated.

Release check and CHANGELOG (10 November, late afternoon):

- [x] `make release-check` (`bad29dfa8`) runs the quick checks in one go and reports each: released CHANGELOG sections unchanged, script tests, the two skill copies identical, skill lint, no open items in this log, packaging dry run, unit tests. First run: 6 pass, and "readiness log" fails on the two open items in Phase 11, as it should.
- [x] CHANGELOG reviewed against v1.8.0 by comparing every command and option in the source: 10 new commands, all described; 77 new options, none removed. Three corrections: the `screensDidNotSettle` entry left Fixed (the Duo is new in this release), the scroll-until entry says each scroll stops with the finger, and the device entry names `draw`, taps by selector and the time a screen read takes.

SEL-17 measurement (10 November, about 15:10; load average 4 to 9; scripts in `e2e-results/sel17/`):

Plain commands and `--input-mode selected` commands were run alternately, 20 to 30 times each, on the iPhone 18 Pro and iPhone Duo simulators, with the same points and durations. Medians in ms:

| Command | iPhone plain | iPhone selected | Duo plain | Duo selected |
| --- | --- | --- | --- | --- |
| Tap, simulator style (no hold) | 158 | 87 | 173 | 99 |
| Tap, physical style (0.1 s hold) | 263 | 196 | 287 | 203 |
| Tap, each route's default | 159 | 186 | 186 | 213 |
| Swipe, 0.3 s | 502 | 436 | 526 | 441 |
| Drag, 0.3 s | 670 | 597 | 718 | 653 |
| `gesture scroll-down` | 720 | 630 | 758 | 653 |
| Draw, 3 points, 0.3 s | 635 | 560 | 671 | 592 |
| `touch --down --up`, repeated | 904 | 195 | about 1,050 | 216 |

- [x] For the same input, selected is faster on every command, by 65 to 105 ms. In 30 alternating pairs on the iPhone the selected swipe, drag and scroll were faster 30 times out of 30.
- [x] The earlier figure (selected tap 0.183 s, plain tap 0.153 s) compared different taps. A plain tap defaults to the simulator style, with no hold; a selected tap at a point holds the touch for 0.1 s by default.
- [x] Where the 70 ms goes: a plain command loads the simulator set and measures the active screen in the client before it sends anything; a selected command sends its request at once and the broker, which already holds that state, binds the active screen. Naming the screen with `--screen-id` and `--screen-uuid` saves the broker a further 17 ms.
- [x] A cost found on the plain route: after a plain `touch --down --up`, the next plain command of any kind takes 0.6 to 0.9 s longer (iPhone: a tap 911 ms instead of 156, a swipe 1,075 instead of 505; still 0.4 s longer after a 2 s pause). The plain touch path closes its input session and display feed when the finger lifts, which the other commands do not. A selected touch takes 195 ms and leaves nothing behind. The CHANGELOG's "a touch 0.25 s" is right for the touch itself and does not mention this.
- What a fold cannot include without changing behaviour: `key`, `type` and the other keyboard commands (selected keyboard input requires `--focus-id` of the focused field; plain does not), a `touch --down` followed later by a separate `touch --up` (selected uses a contact token), the plain default tap style, and the plain swipe's own event list, which ends with a repeated last point to stop the content gliding.
- Proposed, not done: a narrower fold. Plain tap, swipe, drag, draw, scroll presets and complete `touch --down --up` on current simulators let the broker bind the active screen instead of measuring it in the client, keeping their events, defaults and output. Expected: about 70 ms off each of those commands and the 0.6 to 0.9 s after a touch gone. Keyboard and split touches stay as they are.

SEL-17 change (10 November, evening; the owner approved the narrower fold):

- [x] Where the time went, with temporary timing in a plain tap of 150 ms: loading the simulator set in the client 64 ms, reading the active screen 10 ms, reading its geometry 8 ms, the exchange with the broker 40 ms.
- [x] The change (`d4b9952fd`): when a broker is already running, a plain tap at a point, swipe, drag, draw, scroll or edge preset and complete `touch --down --up` send their input for the broker to bind to the active screen. The events, defaults and output are unchanged. With no broker running, or when the broker refuses before input, the command takes the measured route as before, so the first command after a boot and every refusal message are the same as in the previous build (checked for an off-screen tap, swipe, drag and draw). Commands that read or override the screen first keep the measured route: a tap by selector, a pre-delay, an explicit screen size, scroll-until and scroll inside an element.
- [x] A complete touch is now one contact, like a tap, on both routes. That removes the 0.6 to 0.9 s the next command paid.
- [x] Unit tests: 876 of 876, 9 new (the request's rules, the wire round trip, which refusals allow a fallback, the tap and touch contacts against the old events, the preset layout against the client's, and a connect that never starts a broker). The wire version is 90.

Medians in ms, previous build (`c96e375c9`) then this one, in alternating blocks (`e2e-results/sel17/`):

| Command | iPhone before | iPhone after | Duo before | Duo after |
| --- | --- | --- | --- | --- |
| Tap | 139 | 78 | 161 | 92 |
| Tap, 0.1 s hold | 259 | 200 | 268 | 214 |
| Swipe, 0.3 s | 495 | 440 | 504 | 458 |
| Drag, 0.3 s | 666 | 604 | 662 | 597 |
| Draw, 3 points | 633 | 571 | 633 | 563 |
| `gesture scroll-down` | 713 | 654 | 723 | 670 |
| `touch --down --up`, repeated | 922 | 200 | 874 | 209 |
| Tap after a touch | 820 | 88 | 802 | 101 |

Isolated end-to-end runs of the suites that use plain touch input, never the full matrix:

| Run | Commit | iPhone | iPad | Duo |
| --- | --- | --- | --- | --- |
| `e2e-results/plain-bound-1` | `d4b9952fd` | 9 of 10 suites | 7 of 8 suites | 15 of 16 suites |
| `e2e-results/plain-bound-2` | `4ac61b349` | Sketch 5 of 5 | Sketch 5 of 5 | Sketch 5 of 5 |

- The suites: core, drawing, zoom, Sketch, gesture conveniences, ordinary regression, ordinary input, ordinary batch and the two input handover suites on the iPhone; the first eight on the iPad; on the Duo its core, gesture, coordinate and scroll coverage, tap style, retained input, motion options, navigation, batch coverage, legacy batch interruption and horizontal preset suites, with drawing, zoom, Sketch, gesture conveniences and input handover.
- [x] The one failure in the first run, on all three simulators, was the car: with taps 60 ms quicker, the first colour tap after a tool's options closed landed while they were still closing and the app ignored it. The picture player now confirms the first colour after each tool change (`4ac61b349`). This is the app's timing, and a faster tool reaches it sooner; scripts that tap straight after dismissing something may meet the same.
- Not rerun: the agent, keyboard, media and hinge groups, which do not use the changed commands, and the device checks, which use a different broker.

Agent benchmark, AXe only, simulators (10 November, evening; `benchmarks/artifacts/20261110T174245Z-74bbfd15c2d9`):

The owner asked for the benchmark against the last run and the baseline, without the third-party tools. Three repeats per app at `829069eeb` (v1.8.0-405), model `claude-opus-4-7`, on the benchmark simulator once it was warm. Ranges over the repeats:

| Task | Accepted baseline (v1.8.0-185) | Last run, 8 November (v1.8.0-257) | This run (v1.8.0-405) |
| --- | --- | --- | --- |
| Weather | 16 to 19 calls, 206 to 227 s, 7.0k to 7.7k tokens, passed | 19 to 20 calls, 123 to 134 s, 9.1k to 10.6k tokens, passed 3 of 3 | 20 calls, 116 to 124 s, 8.9k to 9.7k tokens, passed 3 of 3 |
| Contacts | 11 to 12 calls, 144 to 168 s, 8.4k to 9.0k tokens, passed | 12 calls, 96 to 101 s, 10.5k to 10.9k tokens, passed 3 of 3 | 12 calls, 95 to 112 s, 9.7k to 10.0k tokens; recorded unverified 3 of 3, passes when regraded |
| Reminders | 20 to 25 calls, 195 to 312 s, 8.6k to 10.3k tokens, passed | 17 to 18 calls, 94 to 100 s, 11.4k to 11.7k tokens, passed 3 of 3 | 26 to 28 calls, 230 to 293 s, 12.2k to 13.0k tokens; failed 2, unverified 1 |

- The harness reports no ranked comparison with the baseline: the skill, the harness and the Weather app source have changed since it was accepted, so the baseline belongs to another contract. The figures are side by side, not ranked.
- [x] Per-command time is unchanged from 8 November in the Reminders transcripts: a tap 0.72 s today and 0.76 s then; typing 2.68 and 2.66 s; a read 0.22 and 0.20 s. Agent commands were not part of today's plain-input change.
- [x] Contacts was graded unverified because of the benchmark's grader, not AXe. A compact refusal reply omits `data.cache`, as documented, and the transcript reader then ignored its capture, which is where the saved card was last seen. Fixed in the grader (`96f6ebe53`; 195 benchmark tests pass); the same evidence passes. The recorded reports in history still say unverified.
- [x] Reminders is worse today and it is not this build: the AXe binary kept from the 8 November run, run today, failed the same way (30 calls, 338 s). Resolved on 11 November: it is a defect in Apple's Reminders on this simulator runtime, not AXe (Phase 13, "Reminders: the cause"). The points below are the first investigation of 10 November, kept as written; two of their conclusions were wrong and Phase 13 corrects them (evidence in `e2e-results/benchmark-reminders/`):
  - What happens, from screenshots taken four times a second during a failing run: the first reminder is completed and its row stays on screen. On a healthy simulator Reminders removes that row by itself about 2.2 s after it is completed. Here it stays until the next touch, 4 s or more later. That touch is the agent's tap on the second reminder's circle, so the list reshuffles under the tap, the circle is left looking filled, the title stays black and the reminder is not completed. AXe's reply is accurate: two events sent, and the returned capture says "Incomplete".
  - It is a state of the simulator, not of the build or of the Reminders session. On the benchmark simulator the same scripted sequence completed the reminder 30 times out of 30 until 19:25 and failed 12 times out of 12 after a benchmark run at 19:29; relaunching Reminders did not clear it and the earlier reboot had. On the development simulator it never failed (about 20 tries). When the row has already gone, AXe sees the changed screen, retries inside the call and the tap lands (`retried: true`), which is what every passing run shows.
  - Ruled out as the switch, each tried on a healthy simulator: the delay between the two taps (1.3 to 6.6 s), reading the screen or taking screenshots in between, Show Completed, deleting a list, taps in the form the benchmark's preparation uses, relaunching Reminders straight into a read, and the device settings (identical on both simulators).
  - Not done: finding which step of a benchmark run switches it on. The next step would be to reboot the benchmark simulator, confirm it is healthy, then run the preparation and the task one part at a time with the two-tap test after each.
  - A mistake of mine during this: after I relaunched Reminders a test script kept adding reminders on the overview screen and created 115 in the default list of the benchmark simulator. I deleted them and the three scratch lists; the simulator's Reminders is back to its recorded inventory.
- [x] Weather: `type --focus` on the search field failed with `nativeActionFailed` in 3 runs of 3 and in none on 8 November. It was a regression in this branch, fixed in `1c5c3eeba`. After the focus tap the keyboard takes about two seconds to report that field as focused, so the typing phase is refused before any key. The 8 November build retried that refusal and typed on the second attempt; the audit's narrower retry policy (`c7050c0e5`) stopped retrying it, and the command failed after 2.6 s. The focus-and-type flow now sends the typing phase again, up to three more times, for that one refusal; the general policy is unchanged. On the Weather app by hand: the 8 November build types in 5.6 s, the build before the fix fails 5 times of 5, the fixed build types 6 times of 6. Unit tests 877 of 877. Isolated runs at `1c5c3eeba` (`e2e-results/focus-type-1`): agent batch, agent type and focus-and-type suites pass on the iPhone and Duo simulators. Two more Weather benchmark runs: the typing step succeeded in both; one passed with 17 calls and no errors.
  - I tried to add a Playground screen that reproduces the delay (a search field in a sheet with two sizes, as in Weather). It did not: every build typed there in 2 s, so I removed it. The regression test is a unit test of which refusals are sent again; nothing end to end covers a slow-focus field.
  - Seen twice and not investigated: the first Weather launch after the benchmark simulator boots cannot be read for about 25 seconds (`observationFailed` three times), even 2.5 minutes after boot. The agent retries and continues.
- A first run, straight after I booted the benchmark simulator, is in history but not in the table: Weather's first three reads failed with `observationFailed` for 25 seconds after launch, which is the freshly booted simulator.
- `./benchmarks/run doctor` fails with `'setupAxe'` when `build_products/axe` does not exist. A run builds it; doctor should say so. Not fixed.

## Phase 13: full end-to-end runs and the fixes they led to (10 to 11 November, overnight)

The owner approved the full suite on the evening of 10 November, then asked for any failures to be fixed and checked in isolation, with one more full run once nothing was left to fix. Three full runs, each `scripts/run-e2e.sh` from a clean checkout on the dedicated iPhone, iPad and Duo simulators, Xcode 27.2 beta 3, about 175 minutes each:

| Run | Commit | iPhone | Duo | iPad |
| --- | --- | --- | --- | --- |
| `e2e-results/20261110T210529Z` | `95415b39e` | 35 of 36 suites (245 tests, 1 failed) | 67 of 67 (534 tests) | 13 of 13 (93 tests) |
| `e2e-results/20261111T001748Z` | `d0a22a5f3` | 35 of 36 (1 failed) | 66 of 67 (1 failed) | 13 of 13 |
| `e2e-results/20261111T043856Z` | `d0885cfa2` | 36 of 36 (245 tests) | 67 of 67 (534 tests) | 13 of 13 (93 tests) |

- [x] The third run is the release evidence for simulators: 116 suites and 872 tests, none failed, at the commit that holds every fix below. The payload was unchanged by the run and every process the run started had stopped at its end.
- The three failures were three different things. Two were tests that raced the simulator; one was a fault in AXe.

Run 1, iPhone, `PlaygroundOrdinaryButtonTests`: the Siri check timed out waiting for the Siri window.

- [x] Not AXe. The press arrived: SpringBoard logged it. On this simulator Siri's device arbitration finds no other device on every press and asks for Siri to be dismissed. That request normally lands before Siri starts to appear and does nothing. In the failing run it landed about 30 ms after, and Siri closed as it opened. The unchanged test then passed 3 times of 3 alone (`e2e-results/siri-rerun-1` to `-3`).
- [x] The test now presses again, up to three times, and only when SpringBoard's log shows that the press before it arrived, so a press AXe failed to deliver still fails the test (`d0a22a5f3`). 3 of 3 alone (`siri-fix-1` to `-3`), and it passed in runs 2 and 3. The Duo's Siri check has the same exposure and has not failed; it is unchanged.

Run 2, Duo, `PlaygroundDuoSelectedTargetTests`: a comparison of the screen before and after a command saw the text field lose focus.

- [x] Not AXe. The test dismisses the keyboard with a tap and then records the screen. The tap ends before the field gives up focus, so the next command appeared to cause the focus change. Plain taps are about 60 ms quicker since `d4b9952fd`, which is what brought the test to that moment. The test now waits for the field to lose focus before recording (`0fb3bb7ca`).

Run 2, iPhone, `PlaygroundColdInputHandoverTests`: `The input was refused. No input was sent.`

- [x] A fault in AXe, in code new in v2. The first command sent through a new owned input connection waits for the simulator to answer before any input goes out. It waited 2 s, twice. The iPhone simulator, three hours into the run, answered after 3.5 to 4.3 s (under 1 s on a fresh one), so both tries ran out and the command was refused. The plain connection has waited 10 s for the same answer since `cc39c8d49`; the owned one now waits as long, with its one fresh try kept (`d0885cfa2`).
- The refusal was honest: no input was sent and the reply said so. What it hid was the reason (`DTUHID initial guest barrier timed out`), which the error text filter drops because it looks like a dump.
- Before the fix, on the simulator as the run left it: the two handover suites failed in 5 of 6 isolated runs of the run's build (`cold-rerun-1` to `-6`) and in 4 of 9 with a build that logged the wait (`cold-diag-1` to `-9`). With the change: 6 of 6 (`cand-1` to `-6`). With the committed build: 3 of 3 on the iPhone for the two handover suites and the agent touch suite, and 3 of 3 on the Duo for the selected target, retained input and retained pair suites (`e2e-results/barrier-fix/`).
- Unit tests at `d0885cfa2`: 877 of 877. `make release-check`: 6 checks pass; the seventh is this log's own two open items.
- No changelog entry: the owned connection does not exist in v1.8.0.

Physical devices at `d0885cfa2`:

- [x] iPhone 16 Pro Max: `make e2e-devices` passes 14 of 14 checks (`e2e-results/devices-20261111T073614Z` in the main checkout; the car: 163 strokes, 23 inks). The rotation check confirmed 3 of 4 turns with exact taps and reported the fourth as unconfirmed, which it allows.
- iPad Pro: not rerun, and the owner decided on 11 November to skip it. It has been locked since the evening of 10 November (`passcodeRequired: true`) and only the owner can unlock it. Both devices were locked overnight; the iPhone was unlocked by 07:35. The iPad's last evidence is the full device suite at `25dfab0ca` and the two changed checks at `c96e375c9`. None of the three overnight commits touches device code: two change tests that run only on simulators, and the third changes the simulator's input session.

Agent benchmark, AXe only (11 November, morning; `benchmarks/artifacts/20261111T083456Z-b658d8abc130`):

The owner asked for the benchmark again, compared with the baseline and with the v1.8.0 release. Three repeats per app at `3e2ce1661` (v1.8.0-415; the code of `d0885cfa2`), model `claude-opus-4-7`, on the benchmark simulator about ten minutes after a fresh boot. Ranges over the repeats:

| Task | Accepted baseline (v1.8.0-185) | 8 November (v1.8.0-257) | 10 November (v1.8.0-405) | This run (v1.8.0-415) |
| --- | --- | --- | --- | --- |
| Weather | 16 to 19 calls, 206 to 227 s, 7.0k to 7.7k tokens | 19 to 20 calls, 123 to 134 s, 9.1k to 10.6k tokens | 20 calls, 116 to 124 s, 8.9k to 9.7k tokens | 17 to 19 calls, 109 to 123 s, 7.6k to 9.3k tokens |
| Contacts | 11 to 12 calls, 144 to 168 s, 8.4k to 9.0k tokens | 12 calls, 96 to 101 s, 10.5k to 10.9k tokens | 12 calls, 95 to 112 s, 9.7k to 10.0k tokens | 12 to 13 calls, 96 to 113 s, 9.8k to 10.5k tokens |
| Reminders | 20 to 25 calls, 195 to 312 s, 8.6k to 10.3k tokens | 17 to 18 calls, 94 to 100 s, 11.4k to 11.7k tokens | 26 to 28 calls, 230 to 293 s, 12.2k to 13.0k tokens | 23 to 39 calls, 232 to 397 s, 11.6k to 16.2k tokens |

- The agent benchmark has no v1.8.0 row: v1.8.0 has no agent commands, and the oldest run in history is the accepted baseline, v1.8.0-185. The v1.8.0 release is compared by single-command timing below. An earlier version of this entry said no v1.8.0 figure existed; that was wrong, and the owner pointed it out.
- The harness still gives no ranked comparison with the baseline (`comparable: false`): the skill, the harness and the Weather app source have changed since it was accepted. The figures are side by side.
- Against the baseline: Weather and Contacts take about half to two thirds of the time for about the same number of calls, with about 10 to 20 percent more returned text. Against 10 November: Weather and Contacts are the same or slightly leaner. Reminders is no better than on 10 November and far from 8 November.
- Grades as recorded: Weather passed 1 and unverified 2; Contacts passed 2 and failed 1; Reminders unverified 2 and failed 1. Read against the transcripts:
  - Weather: the task checks pass in all three. The two unverified runs are the model checking its own build with `ls` and with `grep … | tail` before installing, which the grader flags for review. Nothing to do with AXe.
  - Contacts: the contact was saved correctly in all three. In the failed run the model checked the saved card with `tap --label 'MCP Contact Benchmark'`, which taps the name on the card, and the task forbids input after saving. In the other two it tapped by reference from the list it had just been shown; AXe refused because the card was already on screen, and the refusal's capture is what the grader reads. The reply to the Done tap shows the list behind the closing form, not the card that follows it.
  - [x] Reminders, the two unverified runs: the grader did not know AXe's plain screenshot receipt (`Screenshot saved to PATH`), so reading a screenshot counted as an unknown command. Fixed in the grader (`199606564`; 196 benchmark tests pass). Regraded, both runs pass every task check. The reports in history still say unverified.
  - Reminders, the failed run, and the calls and time of all three: the state recorded in Phase 12. The first completion lands, the batch stops because the screen changed, the second completion is sent alone and the model then cannot tell whether it took, so it reads, takes screenshots and taps again. On 10 November a reboot had cleared it until a benchmark run brought it back. This time the simulator was shut down and booted before the run and the first Reminders job, the second job of the run, already showed it. So either a reboot no longer clears it or something early in a benchmark run switches it on; I had not separated the two when I wrote this. It is resolved in "Reminders: the cause" below.
- The benchmark simulator is shut down again, as it was before the run.

Single-command timing against the v1.8.0 release (11 November, about 09:20):

The v1.8.0 figures were measured on 6 November against the release binary (`AXe-macOS-v1.8.0-universal.tar.gz`, fetched with `gh release download`, signature verified) and reported in that day's session; they are in its transcript, not in this repository. I ran the same script again today with the build of `3e2ce1661` on the same simulator (the benchmark iPhone 18 Pro, Xcode 27.2 beta 3), the same Playground screen and the Playground build installed then. Warm, seconds, three repeats each; every timing today came with its effect read back from the Playground (touch count, text, scroll position or pan count). Script and output: `e2e-results/v180-timing/`.

| Command | v1.8.0 release (6 Nov) | v2 on 6 Nov | v2 today (v1.8.0-415) |
| --- | --- | --- | --- |
| `tap` | 0.85 to 1.28; in the 0.85 s runs it did not land | 0.15 | 0.08 to 0.09 |
| `touch --down --up` | 1.05 to 1.18 | 0.25 | 0.19 |
| `drag` (200 points) | 2.49 to 2.50 | 1.69 | 0.91 to 0.93 |
| `swipe` (120 points) | 1.85 to 1.91 | 1.17 | 1.10 to 1.11 |
| `gesture scroll-up` / `scroll-down` | 1.25 to 1.27 | 0.70 | 0.61 to 0.65 |
| `type ab` | 0.32 to 0.33; no text appeared | 0.29 | 0.29 |
| `key 42` | 0.29 to 0.31; no text appeared | 0.28 | 0.26 to 0.27 |
| `describe-ui` | 1.08 to 1.85 | 0.54 | 0.30 to 0.36 |

- [x] Every plain command is faster than the v1.8.0 release on this simulator: taps about ten times, touch about five times, drag, swipe and gesture presets about 1.7 to 2.7 times, `describe-ui` three times or more. `type` and `key` take about the same time, and in v1.8.0 they did not put text in the field on this Xcode.
- Against 6 November: tap, touch, drag and `describe-ui` are faster again; swipe, presets, `type` and `key` are about the same.
- Limits: one run of three repeats today, on a simulator booted about four minutes earlier; `describe-ui` was timed by the same script today and by separate calls on 6 November; the v1.8.0 column was not measured again today.

Reminders: the cause (11 November, 09:30 to 10:15):

The owner asked for the underlying cause of the Reminders result, and not for a change that makes the task pass. It is found. It is a defect in Apple's Reminders on this simulator runtime (iOS 27.2 beta, 24B5110a). AXe's input is not involved, and no AXe or benchmark code was changed. Evidence: `e2e-results/benchmark-reminders/root-cause/`.

- [x] What happens, from the simulator's own log of a failing job that the owner watched live (09:45):
  - Both completion taps reach the simulator as whole touches, down and then up 104 ms later, and for each one Reminders logs `Reminder List set completed` and a successful save.
  - Two seconds after a completion Reminders runs its own cleanup: it refreshes the list, which is what removes the completed row, and at the same instant its App Store review helper asks the Reminders daemon (`remindd`) for a count of created or completed reminders.
  - `remindd` cannot decode that request (`value for key 'fromDate' was of unexpected class 'NSDate'`), drops it and closes the app's connection. This happens every time the request is sent.
  - When the list refresh is on that connection it fails with it (`NSCocoaErrorDomain 4099`, `TTRShowRemindersInListDataModelSource did hit error`). Nothing retries it, so the list on screen stays as it was and the completed row remains. The next touch causes a new save and a new refresh, which is why the row left "at the next touch".
  - The second completion is saved too. Its refresh fails the same way, so the screen keeps a filled circle beside the old title and the old "Incomplete" label. The agent was reading a stale list, not an uncompleted reminder.
- [x] Why it began on 10 November. Reminders sends the count request only once its review-prompt gate opens. The benchmark simulator's Reminders was first opened on 3 November at 01:43 (`firstTimeAppForegroundingDate` in its group preferences), and the first decoding fault in the simulator's log store, scanned from 2 November, is on 10 November at 17:35, in the first Reminders job run after seven days had passed. Seven days is my inference from those two dates. The development simulator first opened Reminders on 10 November; its log has completions and no count request.
- [x] Why some launches were healthy. It is fixed per Reminders process. In a process that reopened straight into a list, the count request travels on a second connection and the list refresh survives; in a process that started on the lists screen and then opened a list, both use one connection. The benchmark's preparation deletes the list and terminates Reminders, so the agent's launch always starts on the lists screen. The connection names and the split over 21 processes come from the background investigators' reading of the log store; my own runs agree: the two-tap test passed 11 times of 11 in a process that reopened into a list and failed 4 times of 4 in processes that started on the lists screen.
- [x] Proof by changing one stored value. A real Reminders benchmark job each time, the same build (v1.8.0-415), the simulator shut down and booted before each:

| Run | Reminders first-opened date | Result | Calls | Time | Count requests in the log |
| --- | --- | --- | --- | --- | --- |
| 09:45, `axe-bench-reminders-axe-92f7c1479c99` | 3 November, as found | failed | 26 | 222 s | present |
| 09:59, `axe-bench-reminders-axe-4518b02fafd2` | set to 11 November | passed | 18 | 103 s | 0 |
| 10:03, `axe-bench-reminders-axe-55501062cc04` | 3 November, restored | failed | 32 | 273 s | 4 |

- The run at 09:59 has the profile of 8 November (17 to 18 calls, 94 to 100 s). It is in benchmark history as an ordinary AXe Reminders run. It was made with the date changed and must not be used in a comparison.
- [x] The fix, chosen by the owner: before each Reminders job, after preparation and with Reminders stopped, the benchmark sets that first-opened date to the current time through the simulator's preferences daemon and reads it back (`b1fb805ca`). A job whose date cannot be set is blocked. Reminders reports carry the new setup policy `reminders-review-gate-closed-v1`, so the harness does not rank them against reports made without it. 200 benchmark tests pass. Weather and Contacts are untouched; tests check that neither runs the reset or changes its setup policy.
- [x] Proof, three real Reminders jobs at 10:20 (`benchmarks/artifacts/20261111T102000Z-db2804744ed7`), same AXe build as the failing runs, the date as found (3 November) when the first job started, no reboot: passed 3 of 3, 17 to 18 calls, 94 to 105 s, 10.3k to 10.6k tokens, the profile of 8 November. The simulator's log over the three jobs has six completions and no count request; its three list errors are at each job's preparation, before any completion, as in passing runs.

- A reproduction outside the benchmark takes about 40 seconds: with the date as found, start Reminders on its lists screen, open a list with three reminders, complete the first and, 4.5 s later, the third. The third stays "Incomplete" on screen.
- Corrections to Phase 12. "A state of the simulator, not of the Reminders session" was wrong: it is the date gate plus how that Reminders process started. "A reboot cleared it" was a launch that reopened into a list. "The 8 November binary fails the same way" is true and says nothing about builds: none of this depends on the AXe build.
- Not verified: FlowDeck and RocketSim under this condition (their figures are from 8 November, before the gate opened, so today's AXe Reminders figures are not comparable with them); whether the iOS 27.3 beta runtime has the defect; the exact length of the gate.
- A mistake of mine during this, the same kind as on 10 November: after a relaunch my test script took the lists screen for the scratch list and added four reminders to the default list before its cap stopped it. I deleted them, and the script now requires the list's own title. The benchmark simulator is back as I found it, default list empty and the benchmark's own list in place, except that its Reminders first-opened date is now set by every Reminders job.

Final agent benchmark: official skills, UI interaction only (11 November, 10:51 to 11:48):

The owner asked for a comparison fair enough to publish. Two audits of the 8 November runs found it was not: AXe ran with its own shipped skill, while FlowDeck and RocketSim ran with short guides written for this suite that left out options their own skills document, and the grader misread parts of both tools' output. Changes, all applied to every tool alike (`15fa2cf68`, `ec2ed3e22`):

- Every tool runs with its official agent skill, unedited: AXe the one `axe init` installs, FlowDeck the pack `flowdeck ai install-skill --agent claude` installs (1.34.0), RocketSim the one in its app bundle (16.8.0).
- The harness builds, installs and launches the app before the clock, and every agent gets the same instructions: the benchmark measures UI interaction only and the app is already running. Weather no longer includes build time, so these results are not comparable with any earlier ones.
- The model is `claude-sonnet-5-5` for every tool (it was `claude-opus-4-7`).
- FlowDeck 1.34.0 and RocketSim 16.8.0 are both the latest releases (FlowDeck's updater, RocketSim's release feed and the App Store). AXe is `v1.8.0-422-g15fa2cf68`, built from a clean tree.
- Grader fixes, each found in a transcript and covered by a test: FlowDeck's own tap receipts, batch targets and step results, session files (a bare JSON list, dated to the read), `screen --output` receipts and extra verbs; RocketSim's `focus`, `snapshot`, nav rows (labels only, so no value rather than an empty one), text snapshots inside `do`, and `/tmp` snapshot files its reference uses; help subcommands; a typed email row on the saved card, as the phone row already allowed; tapping the contact editor's title is not a second Add; a setting tapped after its last read is unverified, not failed; the action whose own reply first shows the details screen starts read-only verification. 216 benchmark tests pass. The run was graded by the scorer at `15fa2cf68` and regraded from its saved evidence by the scorer at `ec2ed3e22`; no AXe grade changed.

Averages over three runs per tool and app, with the difference from AXe (`benchmarks/artifacts/20261111T105112Z-0eccd7187e9b`, kept in `e2e-results/benchmark-final/`):

| Task | Measure | AXe | RocketSim 16.8.0 | FlowDeck 1.34.0 |
| --- | --- | --- | --- | --- |
| Weather | Time | 65 s | 100 s (+54%) | 129 s (+99%) |
| Weather | Calls | 14.3 | 21.3 (+49%) | 34.7 (+142%) |
| Weather | Returned text | 7.4k tokens | 14.0k (+88%) | 31.7k (+326%) |
| Contacts | Time | 65 s | 158 s (+144%) | 181 s (+179%) |
| Contacts | Calls | 10.0 | 30.0 (+200%) | 48.7 (+387%) |
| Contacts | Returned text | 8.8k tokens | 14.4k (+64%) | 22.3k (+155%) |
| Reminders | Time | 65 s | 97 s (+49%) | 87 s (+34%) |
| Reminders | Calls | 17.0 | 17.3 (+2%) | 24.0 (+41%) |
| Reminders | Returned text | 10.6k tokens | 10.5k (−1%) | 21.4k (+101%) |

Grades, by the grader and by my review of every transcript:

| Tool | Grader: passed | Unverified | Failed | Review |
| --- | --- | --- | --- | --- |
| AXe | 9 of 9 | 0 | 0 | All correct; no screenshots used |
| RocketSim | 8 of 9 | 1 | 0 | All 9 correct. Contacts `d429ea450b23`: the saved name and company were read only from a screenshot |
| FlowDeck | 6 of 9 | 3 | 0 | All 9 correct. All three Weather runs: FlowDeck's tree never exposes the visibility card (and in two runs not the precipitation card), so those facts were read from screenshots or `assert` steps; one run also read the details screen by screenshot |

- Review method: every transcript through an audit script (commands run, files read and written, permission refusals, tool commands that change state), then each non-passing run by hand, including the screenshots the agent saw, extracted from the transcript. Script, output and screenshots: `e2e-results/benchmark-final/manual-review/`.
- No run read app source, storage or preferences, used another tool, or ran a command outside its tool. FlowDeck's reads of its session files and temporary snapshots are files the tool wrote and named.
- One FlowDeck Weather run (`25de0e165b46`) tapped `+` on the London result and saved London as a location. The task forbids changes only after the details screen, so it is not a rule break; later Weather runs still show London as not saved, so nothing carried over.
- RocketSim's agent never passed `--udid`, though told to; RocketSim acts on the booted simulator and only the benchmark simulator was booted.
- Disclosure: FlowDeck's official skill (`resources/ui.md`, and `batch --examples`) contains a worked example that is essentially the Weather task, with its control names and expected answers ("11°", "78%", "10.7 mm", "Lightning"). It was used unedited, as for every tool, but FlowDeck's Weather result is not a blind test.
- Limits: three runs per tool and app; one model; one host and simulator (iPhone 18 Pro, iOS 27.2 beta, Xcode 27.2 beta 3); returned-text tokens exclude images, which FlowDeck and RocketSim used (6.7 and 4.0 images per run on Weather and Contacts) and AXe did not.

## Phase 14: typing on the simulator's keyboard layout (13 November)

Issue [#81](https://github.com/cameroncooke/AXe/issues/81). `type` sent US key positions, so text arrived as other characters on any simulator whose hardware keyboard layout is not US: `yz@` as `zy“` on German, `azerty@1` as `qwerty2&` on French and `#` as `£` on British, which is the default of an en-GB simulator. Uncommitted on `proto/runtime-keyboard-layouts`.

- [x] Read each layout's keys from the runtime's own `USBKeyboardLayouts.bundle` (`RuntimeKeyboardLayout`), including Option-layer characters and one dead key
- [x] Read the active layout from the simulator's keyboard settings on disk (`SimulatorKeyboardSettings`), with the rules measured on iOS 27.2
- [x] `--layout auto` (the default), `us` and any runtime layout name, on plain, selected, agent, batch, agent batch and `serve` typing; physical devices stay on US positions
- [x] Broker protocol version 92: requests carry the layout, so an older running broker cannot ignore it
- [x] README, skill, `docs/agent.md` and changelog
- [x] Focused end-to-end suites on the E2E simulators (see below)

Rules measured by typing fixed key positions under each setting (iOS 27.2, repeated on 26.5 and 27.3):

- With `AppleKeyboardsExpanded`, the active keyboard is `KeyboardLastUsed` when it is listed exactly, otherwise the first of `AppleKeyboards`. Without it the list is ignored for the default keyboard of `AppleLanguages`.
- A keyboard in a multilingual group (`ml=`) types with the first keyboard of the group.
- `hw=Automatic` is the first hardware layout the runtime lists for the keyboard. When that is a group (`Group-Latin`) the simulator types US positions; when the runtime has no such layout it types on the language's default.
- An app takes the layout the first time its keyboard is used and keeps it. Changing the settings, or switching keyboard with Control-Space, does not change a running app.
- In a field that takes only ASCII, iOS types US positions while a keyboard without Latin letters is active.

Verification, all on the final code unless noted:

- Unit tests: 1206 of 1206 (19 new in `RuntimeKeyboardLayoutTests`).
- Every layout, offline: an independent reading of the layout data lists 53,434 typeable characters across the 253 layouts of iOS 27.2. AXe plans keys for all but 92 of them (0.17%) and refuses those; no plan would combine into other characters. iOS 26.5: 240 layouts, 50,155 characters, 83 refused.
- Every layout, live: 52,899 characters typed with the default `auto` into the Settings search field of an iOS 27.2 simulator and read back, each layout set as the simulator's keyboard. 208 of 253 layouts arrive exactly. 33 more differ only by characters AXe refuses before typing (68 characters, mostly an accent on its own and the Vietnamese vowels, which that layout holds back until the next key). 12 show 44 other differences: iOS input methods that compose text (Korean, Zhuyin, Cangjie, Kana: 29, where the diagnosis stopped at 12 per layout), right-to-left marks iOS adds on the Arabic and Urdu transliteration keyboards (9), smart quotes on two Thai layouts (2), a Latin letter sent as a US position on Cherokee (1) and three single characters (Comanche, Kiowa, German DIN 2137) that arrive correctly when typed in one call and differed only in the one-character-per-call diagnosis.
- Detection: 18 keyboard settings (one or several keyboards, last used listed or not, not expanded, nothing set, multilingual groups, Dvorak chosen for English, options in another order) typed exactly on iOS 27.2, 26.5 and 27.3.
- Automatic layouts: for 284 keyboards of iOS 27.2 the simulator's real layout was identified from what fixed positions type. 218 agree with AXe's reading. 40 are input methods. 14 are keyboards the simulator did not accept as written and replaced with its language default. 12 could not be measured (the harness could not focus the field).
- Routes: plain, standard input, batch, chunked batch, `serve`, selected, agent, agent focus, agent batch by reference and by ID, with and without focus: 13 routes on German, French, British and US keyboards, 52 of 52 on iOS 27.2, 26.5 and 27.3.
- Other runtimes: 15 layouts typed in full on iOS 26.5 and 6 on iOS 27.3 (including Tuvan, the one layout whose data differs from 27.2), no wrong character. The layout data of iOS 27.0, 27.1 and 27.2 is byte-identical.
- Timing against `main`, release builds, alternating blocks on one simulator: plain `type` 80 runs each, US 402.1 ms before and 399.7 ms after, German 400.2 ms and 403.3 ms, interquartile range about 10 ms. Selected, agent and agent batch typing within 6 ms of `main` over 20 runs each. The plain route reads the layout while the input session is set up.
- End-to-end, payload built with Xcode 27.2 beta 3, results in `e2e-results/keyboard-layouts-20261113T140919Z/`: `--suite core` on the iPhone and the iPad (10 cases each, with the new case that sets a German keyboard, types `Grüße @ [yz] é€` and restores the settings); `agent-controls` on the iPhone (148 cases); `keyboard-hardware` on the iPhone (16), the iPad (10) and the Duo (57). Two keyboard cases expected `£` to be refused, which an en-GB simulator can now type; they use `日` instead and pass. On the Duo, 11 of 12 suites passed in the group run; the held Home button during rotation case of `PlaygroundDuoHardwareInterruptionTests` failed once and the suite passed when rerun alone. The full `make e2e` was not run.
- Found and fixed on the way: reference batches dropped the layout for their steps; text passed in decomposed form (`e` and a combining accent) was refused.

Physical devices, follow-up the same day, live on the iPhone 16 Pro Max (iOS 27.2, en-GB): the device decodes key positions with its own layout as the simulator does, so `#` sent as US positions arrives as `£`. Its lockdown service reports `com.apple.international` `Keyboard`, but that is the first keyboard in Settings, not the one in use: with German moved first and English then chosen with the globe key, lockdown still reported German while the phone typed British, at once and in the running app. No other lockdown key or `devicectl` command reports the keyboard in use, and setting `Keyboard` over lockdown is refused (`SetProhibited`). So on a device `--layout auto` is refused, the default stays US positions, and `--layout <name>` types on that layout with the data of the installed simulator runtime closest to the device's version (the phone's build 24B5110a matches an installed iOS 27.2 runtime). Live: default `qwyz;@` exact; `--layout British` typed `a#b£c €` and `café ñ é` exactly; with German first and in use, German planning typed `yz@ Grüße €` and `café [ok] ß` exactly. The phone's keyboards were put back afterwards (English (UK), Emoji, Wispr Flow, Thai), with English (UK) in use.

Known limits: input-method keyboards compose what is typed, as before; a field that takes only ASCII on a non-Latin keyboard needs `--layout us` for text the US table cannot tell apart; selected and agent typing keep their 1,024-event bound, which 171 or more Option-Shift characters exceed; iOS smart punctuation still rewrites quotes and dashes.

## Phase 15: agent mode on web pages (17 November)

Issue [#65](https://github.com/cameroncooke/AXe/issues/65). Agent mode could not see inside web pages: a WKWebView, Safari or a Safari sheet was one opaque area. Uncommitted on `claude/axe-issue-65-webview-2f2541`.

- [x] `describe-ui --agent --web` lists the controls of the web pages on screen as `w` rows (links, buttons, fields, checkboxes, pop-ups, ARIA options), and the Safari sheet toolbar and keyboard accessory bar; only controls a tap would reach now
- [x] `tap`, `type --focus`, `key`, `key-combo` and `key-sequence` act on `w` refs, with the element at the control's point read again before the tap and before each key
- [x] `swipe --agent` on a web view's scroll area may start on the page (the start must be in a WebKit page process)
- [x] Broker protocol version 93: requests carry the web options, so an older running broker cannot ignore them
- [x] README, skill (both copies), agent reference, changelog and `docs/playground-testing.md`
- [x] Playground `web-sign-in` screen and `PlaygroundAgentWebTests` (WKWebView and Safari), now in the iPhone, iPad and Duo agent-controls groups

Found while testing and fixed:

- A page that starts while AXe's accessibility bootstrap is not holding app Accessibility on builds no accessibility tree for over a minute (point reads say "No translation object"). A web read that finds no page while some probe points go unanswered now holds Accessibility on and reads again for up to 2.5 s. Reads straight after launch: 6 of 6, against 1 of 4 before. The held read is bounded by the bootstrap's own deadline, and controls read before the session ends late are kept.
- WebKit's point hit test can name a link as a button (same label and frame, another object ID); the guard accepts that pair only.
- On an iPad the on-screen keyboard adds about 50 key rows, which pushed `w` rows past the first 64-row page. Keyboard keys now follow the web rows.
- An independent review found twelve issues; the confirmed ones are fixed: web keys had a flat 8 s allowance (now 8 s plus the requested waits plus 0.15 s per key: 60 Backspaces took 12 s, 200 typed characters 14 s); typing without a per-key point check is now allowed only when the web read worked and the field reaches under the keyboard; a rebuilt control is matched by label only when that label named one control in the snapshot; a refused key phase after the focus tap reports the tap's events; a field whose label changes as text goes in is followed by its native identity; the keyboard probe no longer swallows cancellation; an unanswered process kind is asked again up to three times; letter buttons in the page's own process are not a keyboard. Docs no longer promise the caret is at the end of a text area.
- On BBC News, typing into the search field stopped after five characters: the field shows a Clear button at its right end, where the focus tap and the per-key check were. Keys are now checked at the centre of the field's visible part, and the focus tap steps left of any control drawn over the field's right end.
- Agent swipes on Safari's scroll area were refused (`swipePointReadFailed`), because the point under the finger belongs to the WebKit process. Fixed as above.
- Recording the BBC run turned up a third: the front page's story headlines were not listed. WebKit reports a link inside a heading as an `AXHeading` with the `Link` trait, and a point read at its centre answers with the heading around it. Elements with the link trait (not text) are now links, reported with the `AXLink` role and no heading-level value; a hit on one of a control's two nearest containers that is not a control counts as the control, and that container is recorded on the row (`webTapAnswer`) so the tap guard accepts exactly it. The front page went from 0 headlines to 7 listed, a headline tap opened its story, capture time unchanged (0.46 s).

Verification:

- Unit tests: 1239 (two timing tests failed while E2E ran in parallel and passed twice each alone). IDBKit: 293 Swift Testing cases and 9 XCTest cases.
- `PlaygroundAgentWebTests` on the iPhone 18 Pro (iOS 27.2), the iPad Air 11-inch (iOS 27.2) and a new Duo (iOS 27.2) simulator, final code: 2 of 2 on each (the Duo run alone with `AXE_DUO_E2E=0`: the suite is ordinary-only, so the matrix runs it on the iPhone and the iPad).
- Full `make e2e` (`scripts/run-e2e.sh`, pinned to the iOS 27.2 iPhone and iPad and a new iOS 27.2 Duo, Xcode 27.3 beta), results `e2e-results/20261117T141207Z/`: iPhone 37 of 37 suites, iPad 14 of 14, both including the web suite. Duo: 38 of 64 passed, 4 not reached; the failures began with "Timed out creating the simulator remote automation session" and "DTUHID guest barrier timed out" after reboots and ended in an input quarantine, the Duo degradation after matrix stress recorded before. Rerun alone in four batches from a fresh boot (`e2e-results/duo-rerun-1` to `-4`): every group passed except `PlaygroundDuoScrollCoverageTests` (rotation "Display enumeration timed out"), `PlaygroundDuoAgentInterruptionTests` (1 case) and `PlaygroundDuoHeldModifierTests` (2 cases). A/B on the same Duo, v2.0.4 payload then this branch (`e2e-results/duo-ab3-v204`, `duo-ab3-cand`): identical, scroll coverage 12 of 12 on both, agent interruption 1 failure on both, held modifier 2 failures on both (its probe was built for the other installed iOS 27.2 Duo runtime). `PlaygroundAgentTests` and `PlaygroundAgentDragTests` also passed on both builds (`duo-ab-v204`, `duo-ab-cand`).
- Physical device, iPhone 16 Pro Max: `--web` and `w` refs are refused with `unsupportedOnDevice`; nothing is sent.
- Timing against the v2.0.4 release, both release payloads (v2.0.4 built from its tag), `scripts/bench-quick.py --pairs 7` on the iPhone 18 Pro simulator: no regression on any command (plain, selected and agent `describe-ui`, `tap`, selected `tap`, `key`; candidate within -9 to +3 ms). Report `e2e-results/bench-quick/20261117T140856Z.json`. Agent capture on the web sign-in screen, 11 alternating runs: 0.127 s without `--web`, 0.293 s with it.
- BBC News in Safari on the iPhone simulator: rejected additional cookies, opened a live story, switched its page tabs, Safari Back, scrolled the front page with agent swipes, searched for "Premier League" (with suggestions shown), opened a result and went back. 21 captures, median 0.43 s, slowest 1.81 s. Recorded again with the final release build, captioned with each step and command: about 68 s, 23 steps, no retries (front page, top story, Back, two scrolls, a story from further down, Back, search with the Clear button showing, a result, Back).

Known limits: Safari sheet Close and page menu are reached by coordinates; text that only has a click handler has no row; a selection does not survive to the next key command; a web page in an iPad app's floating window that is not at the screen's corner lists no controls; two web views sharing one WebContent process list only the first; physical devices are not supported.

## Phase 16: iPhone Duo on a device, split view and `axe split-view` (1 December)

Started from a report that AXe failed on a physical iPhone Duo with its inner screen open. The owner then asked for full Duo support on device and simulator: split view read on both, a command that arranges split view, iPad as well, every input command checked on the inner and outer screens and in split view, end-to-end suites for it, an evidence document, and a look at device recording speed. Facts measured on the device are in `docs/device-support.md` and `docs/device-protocols.md`.

How split view works, from the owner (1 December): landscape only on the Duo, always split down the middle. Enter it with the home gesture from the bottom edge: up to the centre, hold, then across to the left or right edge and release; the other pane shows the home screen and takes the next app launched. Swipe up from the bottom centre of a pane to send that pane home. Drag a pane across to swap the two. Drag the centre bar all the way to one side to make the other app full screen again. Hold the centre bar to join the two apps: they then go home together and come back together. The iPad does the same with more split positions.

- [x] S1. A physical Duo's inner screen: screenshots, video, reads and input follow the active display (`0eaec07c3`). Checked on the device open and closed
- [x] S2. Split view read on a physical Duo: both apps in the tree, each at its on-screen position. Checked on the device with Settings and Claude, either way round, and with Claude beside X showing a web page: `describe-ui` lists both, `tap --label` worked in each pane, `describe-ui --point` found the right-pane element. v2.2.0 on the same screens listed the left app only. Two wrong assumptions were found by changing the layout and fixed: the pane card is not always the left app's, and an app's web content is another process
- [x] S3. Split view read on the Duo simulator. The same gaps existed there: only the left app in the tree, and a point lookup over the right pane returned frames 482 points out of place. Now `describe-ui` lists both, point lookups are placed, and `tap --label` worked in each half. A read of two apps took 0.28 s against 0.19 s for one
- [x] S4. `axe split-view`: `left`, `right`, `swap`, `full left|right`, `home left|right`, `pin`, `unpin` and `status`, on the Duo simulator and on the physical Duo. The owner's gesture (home gesture, rest in the middle, across to a side, rest, release) enters split view; everything after uses the split-view divider's own accessibility actions, which were found by reading the divider, and the gestures a person uses when one half shows the home screen, where iOS ignores those actions. Each command was run on both and its result checked by `status` and by the tree
- [x] S5. Joined panes, which iOS calls pinned. On the simulator: holding the bar pins, the tree and a point lookup stay right, the pair goes home together and comes back when one of the two is opened. `pin` and `unpin` do it on simulator and device. Input into pinned panes is part of S8
- [x] S6. `gesture swipe-from-bottom-edge`. Device, Duo in landscape: the edge had no value in that orientation and the preset was refused; it is 4, proven by `split-view` strokes on the Duo, and now mapped. Simulator: the preset did not go home on either Duo screen, in portrait or landscape, because a simulator touch carries an edge only on a connection opened for it, and the preset started 20 points in from the edge on the shared connection. It now starts on the edge and uses its own connection: checked on the outer screen in portrait and the inner screen in landscape, where the frontmost application changed from the Playground to SpringBoard. Open: the device mapping was not run as a preset on the phone, only through `split-view`; other edge presets were left as they were
- [x] S7. iPad simulator (iPadOS 27.3). iPadOS has no Duo-style split: apps are windows, tiled from each window's menu. Found first: an app in a window reported every frame from its window's corner, so `describe-ui` and `tap --id` were wrong for any window not at the screen's corner. Fixed with SpringBoard's scene card, and every window on screen is now listed. `axe split-view` does `left`, `right`, `swap`, `full` and `status` through the window menus; `home`, `pin` and `unpin` are refused. Also found and fixed: a second app launched beside another came back empty until accessibility was prepared again (Duo simulator too). Open: landscape was not checked; with several overlapping windows `left` and `right` are refused because the tree does not say which is in front; an app that was already open returns to its old place instead of taking the free half
- [x] S8. Every input command checked on the Duo simulator against the Playground's own record of what it received (`Documents/state.json`): 22 checks covering tap by ID, label and point, touch hold, double tap, swipe, drag, draw, pinch, rotate, two-finger tap, slider, switch, scroll presets inside the page and a list, type, key, key-sequence and key-combo. Outer screen 22/22, inner screen full 22/22, split left 22/22, split right 21/22, pinned right 21/22. The one miss is `slider` in the right half, which is now refused with the way round it. Found and fixed on the way: `slider` was refused anywhere in split view because the tree held two apps; an app whose pane had an empty place at its centre dropped out of the merged tree. Found and documented: scroll presets with no `--inside` start on the divider; see S14
- [x] S9. End-to-end suites. `PlaygroundDuoSplitViewTests` in the Duo's `core-controls` group, 6 cases: the home gesture preset on the outer and inner screens; `axe split-view` through enter, status, swap, pin, unpin, home and full; both apps in the tree with the right half's named elements right of the bar and a point lookup placed; and the plain input commands in the left half and again in the right, each proved by the Playground's own record, with `slider` working on the left and refused on the right. `PlaygroundPadWindowTests` in the iPad's `core-controls` group, 1 case: tile, read and tap each window where it is, swap, and fill the screen again. Run on their own on 1 December with the iPad's `PlaygroundCoreTests` and `PlaygroundOrdinaryInputTests` beside them as a check that the window read broke nothing; results are in the evidence page. The full matrix was not run
- [x] S10. Evidence page for S1 to S14, published as an artifact, with the videos and logs of each run
- [x] S11. Device recording speed: `record-video` on a device is built from screenshots (2.3 fps measured on the Duo's inner screen in split view, 2852 x 2006). `record-video --native` saves the device's own H.264 stream without encoding it again: 393 pictures in 6.95 s, 56 fps, 2016 x 1408 upright, 177 KB, on the physical Duo on 1 December. Opt-in for now: the size is the device's choice and the command returns up to 20 s after the stop, when the device has ended its stream. Open: make it the default once it has been run on an ordinary iPhone and an iPad
- [ ] S12. Physical iPad, when one is connected and unlocked: check the frontmost window's frames in a floating and a tiled window (the correction is plumbed and unmeasured), read the other windows on screen, and drive `axe split-view` through the window menus, which is refused on a device for now. S2 and S4 were checked on the physical Duo on 1 December
- [x] S14. After `split-view swap`, an app that supports several windows (Reminders, the Playground) kept its old window in its accessibility tree: iOS makes a new scene for the app that moves right and the old window stays, with or without split view afterwards. Every element was listed twice and `tap --id` reported several matches. Measured on the Duo simulator (iOS 27.3): Reminders went from 142 to 218 to 294 elements over two swaps; Settings, which has one window, stayed at 100. Fixed in the simulator read: a window is kept only when a hit test at one of its first controls returns that very control, checked by the element's identity, and only for an app with two or more windows of ten elements or more. After the fix four swaps left the Playground at one window each time and `tap --id` worked in both halves and full screen. A read in the half second after a swap can still hold both. Open: not checked or built for a physical device, where the pushed tree would need the same test
- [x] S15. Recording a Duo simulator while sending input (2 December, `c6ede83df`). A plain `record-video` now records the lit screen, upright, from that screen's own surface, with no input lease: 25 fps at `--fps 30` on the closed Duo with 6 of 6 taps sent meanwhile accepted, where the old plain recording showed the dark inner screen and `--follow-active-display` reached 1.5 fps with 5 of 6 taps refused. It follows a fold and two rotations in one movie. `--follow-active-display` and `--screen-id` keep their measured, leased frames. `PlaygroundDuoMediaTests` has a case for it on each screen
- [x] S16. Agent mode in split view (2 December, `af0cf94de`). A capture of the right half's app was refused (`observationFailed`), and an app frontmost in the right half, with the home screen on the left, had every ref tap refused (`targetCovered`). An operation is now bound to its application in either half, with its frames placed on the display and its stale windows left out; the capture names both halves with their PIDs, and `--expected-pid` selects the other. 20 agent actions, each judged by the Playground's own record: left 20, right 20, pinned right 20, frontmost app in the right half 20, full inner screen 20, outer screen 20. Cost on the Duo: a capture 2 to 9 ms more, a ref tap 7 to 28 ms more. Two cases in `PlaygroundDuoSplitViewTests`. Not done: the autonomous `axe agent` loop, which reads the frontmost app through its own route, and a physical Duo, where agent mode does not run
- [x] S17. `rotate` on ordinary simulators (2 December, `92d025ea8`), which the landscape checks needed: it sends the device orientation, as Simulator's Rotate menu does, and waits for the screen to follow
- [x] S18. Simulators in landscape (2 December, `1e19b046b`). Found with S17: on a quarter-turned iPhone or iPad simulator `describe-ui --point` took its point in portrait coordinates, in v2.2.0 too, and on an iPad the window placement of S7 and `split-view` did not work, because SpringBoard's scene cards and menus come back in portrait there. A quarter-turned rigid simulator is now read through its measured display. iPad landscape: floating window placed, taps by label land, `split-view left`, `swap` and `full` pass; a second case in `PlaygroundPadWindowTests`. Not covered: a simulator held upside down
- [x] S19. `record-video` on a physical device records the device's own stream by default (2 December, `10d8cdf9f`); `--fps`, `--quality` or `--scale` choose the screenshot recording. Not measured again on a device: none was connected
- [x] S20. A device with one built-in display is asked for its active display once, not before every screenshot (2 December, `c7bce2d11`). Not measured on a device
- [x] S21. Closed in Phase 17, except S12 (the physical iPad's windows). As it stood after 2 December: the full input sweep and the bottom-edge preset on the physical Duo, and `tap --semantic-press` in the right half on a device (the Duo was not reachable); S12; `slider` in the right half, left out at the owner's word; the half second after a swap in which a read held both of an app's windows did not reproduce in 15 reads straight after three swaps, and nothing was changed for it
- [x] S22. The full run of 2 December (`e2e-results/20261202T114545Z`) and the reruns of what it failed. iPhone: 250 of 250 cases. Duo: 530 of 547, with seven suites failing (S23, S25 and S26). iPad: stopped after 7 of 15 suites, with one real failure (S23); builds were running beside it at a load average of 60 to 100, a slider's cleanup timed out there, input was quarantined, and the 15 `PlaygroundOrdinaryInputTests` failures that followed are that refusal. Each failed suite was then run alone from main at `d1292f69f`, with nothing else running (`e2e-results/failed-reruns-20261202`): 7 Duo suites, 79 of 79 cases; 4 iPad suites, 32 of 32. The seven iPad suites the run never reached were run once on a scratch iPad Air simulator: six passed and `PlaygroundWindowTests` failed (S24). No full run was made after the fixes, at the owner's word.
- [x] S23. Live windows left out of reads (`90878b22b`), a regression of S16 that the full run caught: `PlaygroundSketchTests` (3 cases), `PlaygroundClipboardTests` and `PlaygroundAgentTouchTests` (1 each) on the Duo and `PlaygroundSketchTests` (1) on the iPad. The check that leaves out an old scene's window asked only a window's first six controls and counted any other answer against it, so the text menu's window, the pencil tool palette on the outer screen, and the app's main window under PencilKit's tool options were all dropped; v2.2.0 lists them. A window is now kept as soon as a lookup at one of its controls answers any element of that window, and left out only when it was read whole and at least three lookups were answered by windows the app lists before it. The old windows after one, two and three swaps and after split view ended are still left out. Red with main's build and green with the fix on scratch simulators, then green in the reruns of S22.
- [x] S24. An iPad app that opens a smaller window of its own was missing from the read (`198314786`), a regression of S7 that no run had reached. The app reports a frame of 738 by 1062 points while its card is the screen's 820 by 1180, and a frame that matches no card was taken for a window set aside. An app whose card has the whole screen is now kept.
- [x] S25. Four test corrections the full run led to. (a) `e6368bdf5`: the movie check compared stored sample times with display times; at 10 fps the encoder reorders frames and the writer offsets every sample by an edit, so the new plain-recording case of S15 failed on valid movies. (b) `8fc50e33b`: the screenshot-cancellation check looked for `simctl io` at fixed argument positions and had matched nothing since device sets put `--set <path>` first on 28 November, so cancellation was not being exercised. (c) `d1292f69f`: iOS 27.3 leaves the date view out of the tree while the lock screen is dimmed, so the Lock and Wake cases failed, with v2.2.0 too; they are now proved by the cover window and its unlock prompt, and the Apple Pay case waits for the lock that follows it. (d) `a2fb35af4`: iPadOS brings a terminated app back where its window last was, which can be on top of the tiled app, so the iPad window cases failed whenever one followed another; they now snap the second window into place, and the README and the skill say so.
- [ ] S26. Seen in this work and not changed; (a) is fixed in Phase 17 (V13). (a) `PlaygroundDuoManualBoundaryTests` failed 6 of 7 in the full run and passed 7 of 7 three times since without a change: in that one boot the long-lived input helper took 3 seconds to list the displays and every request timed out. A plain command reports that as "The input was refused", which hides the reason, and the helper neither retries nor retires itself. (b) On a scratch Duo `selectedLock` failed once in 8 runs with the backlight reading `inactiveOn` until a reboot, and `selectedSiri(timed:)` failed once straight after a fresh boot.
- [x] S13. A physical device's screen with a web link in it could not be read ("invalid accessibility tree archive", in v2.2.0 too): the link's address arrives as an `NSURL`, which the Mac's decoder refuses. Found with X showing a web page in one half; fixed and checked on the Duo

## Phase 17: one behaviour on simulator and device, plain and agent (2 December, evening)

The owner's ask: test what was outstanding on the physical Duo and the physical iPad; make every input command work the same in plain and agent mode, on a simulator and on a device, in either half of split view; fix every slider issue, the right-hand app included; test split view on the physical iPad; have Astra review; and write a second sign-off page for this work alone. The iPhone 16 Pro Max is sold; the devices are the iPhone Duo (iOS 27.3) and the iPad Pro M1 (iPadOS 27.2.1), both paired over Wi-Fi. Tracker with the log of the evening: `e2e-results/v2-signoff-20261202/TRACKER.md`. Sign-off page: https://claude.ai/artifact/2cLuUKhUPxzEFawjqv8mHK (private).

How it was judged: `scripts/verification/input-sweep.py` runs every input command against the Playground's Duo Controls page and judges each by the app's own record of what it received (`Documents/state.json`): 23 plain commands on a simulator, 22 on a device, and 21 agent actions. "Before" is main at `b671d6bbb`.

| Where | Plain, before | Plain, now | Agent, before | Agent, now |
| --- | --- | --- | --- | --- |
| Duo device, inner screen, one app | 19 of 23 | 22 of 22 | refused | 21 of 21 |
| Duo device, left half | 18 of 23 | 22 of 22 | refused | 21 of 21 |
| Duo device, right half | 18 of 23 | 22 of 22 | refused | 21 of 21 |
| Duo device, joined halves, right half | not run | 22 of 22 | refused | 21 of 21 |
| iPad Pro device, one app | 19 of 23 | 22 of 22 | refused | 21 of 21 |
| iPhone simulator | not run | 23 of 23 | not run | 21 of 21 |
| Duo simulator, outer screen | 22 of 23 | 23 of 23 | 21 of 21 | 21 of 21 |
| Duo simulator, inner screen, one app | 22 of 23 | 23 of 23 | 21 of 21 | 21 of 21 |
| Duo simulator, left half | 22 of 23 | 23 of 23 | 21 of 21 | 21 of 21 |
| Duo simulator, right half | 21 of 23 | 23 of 23 | 20 of 21 | 21 of 21 |
| Duo simulator, joined halves, right half | 21 of 23 | 23 of 23 | 20 of 21 | 21 of 21 |
| iPad simulator, one app | 22 of 23 | 23 of 23 | 21 of 21 | 21 of 21 |
| iPad simulator, left window | 20 of 23 | 23 of 23 | 20 of 21 | 21 of 21 |
| iPad simulator, right window | 20 of 23 | 23 of 23 | 0 of 21 | 21 of 21 |

Every row is from `10a4efc28` except the full sweep of the Duo's joined halves, which ran on `75fc3cdf1`; the commands that changed after it (slider, semantic press, typing) were run there again on `10a4efc28`, 6 of 6 in agent mode and 4 of 4 plain. A device sweep has 22 plain checks: a device's tree lists no scroll views, so two scrolls inside the gesture pad stand in for the three page and list scrolls. The simulator "before" figures are the slider agent's run of main's release build that evening. Result files: `e2e-results/v2-signoff-20261202/results`, with each earlier build's in a folder named for it.

- [x] V1. The plain sweep on the physical Duo's inner screen: one app, the left half, the right half, and the right half of joined halves. Before: 19, 18 and 18 of 23, with `slider`, `gesture --inside-id` and (in split view) `tap --semantic-press` failing. Now every check passes in all four layouts. This closes the device part of S21.
- [x] V2. The bottom-edge preset on the physical Duo in landscape goes home (S21).
- [x] V3. `tap --semantic-press` in either half on a device (`a72b65612`). It timed out after 20 s in the left half and was refused in the right. The press now asks the device what is at the control's middle and reads the control's value back there. On a simulator a plain semantic press no longer needs selected input mode (`d4ec8ccf5`) and binds the app that owns the control, so it works in the right half and in an iPad's second window (`9eef3589b`); an ID that both halves use fails as ambiguous (`75fc3cdf1`). It is refused as a plain batch step, where it had been turned into an ordinary tap.
- [x] V4. Agent mode on a physical iPhone or iPad (`aabf6e55c`, `5347b94f4`). Every `--agent` command with a hardware UDID was refused. The agent controller is now behind a protocol with two executors: the simulator's input helper and a device executor that lives in the device broker, which keeps the capture's table between commands. What differs on a device, and why, is in `docs/device-support.md` under "Agent mode": a flat tree (20 elements where the simulator lists 316), refs named by what an element is and the text in its row, one scroll area per app, one live lookup in place of the simulator's hit test, keys sent in parts with a read between, and 5 to 7 seconds an action.
- [x] V5. `slider` everywhere. Simulator (`daefcdbf9` to `faa67ccc6`, `3419bdb67`): the right half of the Duo's split view, both iPad windows, short sliders, and sliders that give no value range, which is B1, PencilKit's opacity slider. A shared planner (`SliderFrameDrag`) drags the knob with one held finger and reads the value after each move; interior values on the Duo simulator went from about 11.5 s to 9.4 s. Device (`5347b94f4`): plain and agent, through the same planner; a device slider's value follows the finger several touch events late (after a drag of 100 to 230 points the value read with the finger down was 3 to 9 % short of where the lift left it), so every value took a second touch, and in agent mode on the right half three touches ran past the 40 second limit. The finger now closes on each stopping point in seven smaller moves either side of it (`10a4efc28`): on the Duo's right half 60 gave 59.55, 30 gave 29.87, 80 gave 79.82 and 40 gave 40.06, each in one touch and 8 to 10 s; the iPad's plain drag went from 24.5 s to 14.9 s.
- [x] V6. `gesture --inside-id` and `--inside-label` on a device (`a72b65612`). A device's tree has no scroll views, so the element named is one of the app's own elements, or the app by its label.
- [x] V7. `displays` on a device, and the right-edge preset (`5347b94f4`, `a72b65612`). The panel's right edge is edge 4, measured on the Duo; the other three places it can be are filled in from that and are not measured.
- [ ] V8. Physical iPad, S12: windows and `axe split-view`. Not done: the iPad is set to Full-Screen Apps, so it has no windows. The owner was asked twice on 2 December and had not answered; the setting is theirs to change. One app on the whole screen passes the plain and the agent sweep.
- [ ] V9. Old-scene windows on a device (the open part of S14): not reached, for the same reason as V8.
- [x] V10. S19 and S20 measured on the iPad: `record-video`'s default stream gives 21 to 35 fps at 2784 x 1952 and returns 19.3 s after stop; the single-display shortcut saves about 0.04 s a screenshot.
- [x] V11. `tap --id` on an element that another overlaps failed on the Duo with "Accessibility elements from different branches cover this point". The device is now asked what is at the point (`a72b65612`).
- [x] V12. Device commands failing with "The CoreDevice service did not respond in time" or "No route to host", often after the action had happened. Cause: macOS closes a Wi-Fi device's tunnel 8 to 14 seconds after the last `devicectl` client leaves; Xcode's Device Hub had been holding it open. The broker now holds it (`aabf6e55c`). Failed steps in a four-minute sweep went from 14 to 1. Two more causes of a read that never answers, a mismatched pair of tree messages and a silent subscription, are retried by subscribing again (`32a1a2f7d`). `AXE_DEVICE_TRACE=<file>` logs each broker step.
- [x] V13. S26(a): "The input was refused" with no reason. The message now carries the helper's own sentence, and a helper that cannot list the displays is stopped so the next command starts a new one (`abdf761df`).
- [ ] V14. The autonomous `axe agent` loop in split view: not run. It needs `TYPESAFE_API_KEY`, which is not set on this Mac.
- [x] V15. Astra's review, six read-only passes. Pass 1 (15 findings) and pass 2 (11) are answered in `fe7edb918`, `3419bdb67` and `9eef3589b`; pass 3 (5 must-fix, 3 should-fix) in `75fc3cdf1`. Pass 4 (3 must-fix, 1 should-fix) is answered in `8a64f4f51`; passes 5 and 6 found nothing they call must-fix. The reviews and the briefs are in `e2e-results/v2-signoff-20261202/astra-*.txt`.
- [x] V16. The sign-off page, this phase, and the README, device guide, changelog and both skill copies.

Measured on the iPad and worth knowing: on iPadOS 27.2.1 a live lookup goes on answering with the value a control had when its tree was read, after a slider drag and after a switch press; the Duo on iOS 27.3 answers fresh. An unchanged value is therefore checked against a whole new read, and focus after keys always is.

Known limits, each documented: a ref on a device names its element by what the screen shows, so two identical controls with no telling text cannot be told apart once one takes the other's place; a control beside text that its own action changes has a new ref afterwards; a piece of text inside a control whose words are part of the control's label counts as the control's; agent typing into the right half takes about 50 s, because every focus check is a whole read of an app iOS sends one element at a time.

Checked on `10a4efc28` beside the sweeps: unit tests, 1543 of 1543; and four end-to-end suites alone on the Duo and iPad simulators (iOS 27.3), for the simulator code this phase changed: `PlaygroundDuoSplitViewTests` (5 tests, 8 cases), `PlaygroundAgentSliderTests` (12 cases), `PlaygroundPadWindowTests` (2) and `PlaygroundSketchTests/sliderSetsOpacity`, all passing (`e2e-results/v2-signoff-20261202/e2e-final`). Not run: the full end-to-end suite, by the owner's standing rule, and `make release-check`.

One thing seen and not explained: at about 22:55 the Playground's switch on the Duo stopped answering ordinary taps as well as accessibility presses, after a run had been stopped part way; the taps reached it (`_UILiquidLensView` in the app's touch record) and its value did not change. Relaunching the Playground cured it. The final runs are from after that.

Nothing from this phase is pushed (`git push` fails on this Mac with an access-rights error) and its commits are unsigned (1Password signing failed each time).

## Phase 18: device speed, Xcode 26 and the full run (3 December)

The owner's ask, after Phase 17: agent mode on a device looked slow, with taps taking seconds. What did the old agent mode cost, why is a device slow, and why is split view slower? Improve it, get the isolated checks green, run the full end-to-end suite once it is releasable, and check Xcode 26 in the VM.

How it was measured: `scripts/verification/input-sweep.py` judges correctness. Timing comes from a separate harness (`e2e-results/v2-signoff-20261202/perf/bench.py` in the scratch copy) that times each command alone, chaining agent actions on the snapshot the previous reply returned, so no action pays for a capture of its own. Phase 17's page timed each agent action together with a fresh capture before it, which overstated an action by one read; this phase's figures replace those.

- [x] P1. The simulator did not get slower. Release builds of the previous main (`b671d6bbb`) and of `036ad4872`, interleaved on the iPhone simulator (iOS 27.3), five runs each: agent capture 0.25 s on both, agent ref tap 0.62 s on both, plain coordinate tap 0.07 s on both, every command within 2 %. An apparent 10 ms regression the evening before was a debug build measured against a release one.
- [x] P2. Where a device's time goes, from the broker trace (iPad Pro, iPadOS 27.2.1; iPhone Duo, iOS 27.3). A read is the device's own work: 1.3 to 1.5 s on the Duo, 2.3 to 2.5 s on the iPad, in two pushes of which the second holds the tree; the connection itself takes 0.02 s. An agent action read twice. On top of that: 0.75 to 0.9 s of readiness (two `devicectl` runs) at the start of any command that followed no input in the last 25 s, so every capture and every action after an agent's thinking paid it; 0.45 s of every iPad read asking SpringBoard where the app's window was; and in split view 16 round trips (1.1 s) a read for the left half's app and 36 (2.6 s) for the right half's, because iOS sends only the left app's tree and the other is read one element at a time, about 70 ms each.
- [x] P3. Readiness runs beside the command's own read when the broker's connection already works; input waits for it, and so does every answer (`b63a7d018`). A failed readiness read now fails the rest of the lease and clears the input evidence that would skip the next lock check (`61b329be2`).
- [x] P4. An iPad app the size of the screen is not looked up as a window (`b63a7d018`).
- [x] P5. Tried and taken out: letting an action's check use the broker's last read while the device had pushed nothing since, confirmed live at the touch point (`b63a7d018`, removed by the commit `revert(device): Read the screen afresh for every action's check again`). An iPad pushed nothing when the Playground showed a hidden button, so a kept read needed a live confirmation of the control, its label and the text in its row; Astra found a gap in each version of that confirmation (a shorter label, a changed row title, an added row title, controls that hold their titles), and the device pushed after nearly every command, so a kept read stood once in a 21-action sweep and the figures were the same without it. Every action's check reads afresh, as before.
- [x] P6. A ref tap on a control that something hides (a pinned toolbar, the keyboard) was refused with `displayChanged`, which sends an agent to capture again and be refused the same way; it predates this work. It is now `targetCovered` when the point lookup itself found nothing, and stays `displayChanged` when the application lookups around it did (`7915657a9`, narrowed in `61b329be2`).
- [x] P7. Results on the iPad Pro, before and after:

| Command, iPad Pro, alone | Last night (`10a4efc28`) | Now (`61b329be2`, release) |
| --- | --- | --- |
| agent capture | 3.81 s | 2.57 s |
| agent ref tap | 6.19 s | 5.38 s |
| agent ref tap on a switch | 5.87 s | 4.97 s |
| agent `type --focus` (5 keys, one run each) | 15.5 s | 10.7 to 13.4 s |
| agent `type --ref`, field focused | 6.49 s | 5.59 s |
| agent `key --ref` | 6.16 s | 5.25 s |
| plain `describe-ui` | 3.01 s | 2.61 s |
| plain `tap --id` | 3.14 s | 2.73 s |
| plain coordinate tap | 0.17 s | 0.16 s |

Medians of three. Most of what is left is the device's own read: two of them for an agent action. Split view on the Duo was not measured again (P8).
- [ ] P8. Split view on a physical Duo: not changed. The other app is read through Apple's translator, which asks for one element at a time and waits for each answer, so those requests cannot simply be sent together; overlapping them means predicting the translator's requests. The Duo was in use for most of the day and was not taken.
- [x] P9. Astra reviewed P3 to P6 and found four defects: a failed readiness read did not stay failed for the lease; typing's kept read could override a live check that the field had lost focus; a label that only contained the captured one confirmed a different control; the covered mapping also caught the application lookups. All four are fixed in `61b329be2`, with unit tests for the first and third. Its checks of those fixes found more gaps in the kept read's live confirmation (`ec152cca8` closed one), and the kept read was then removed (P5). Reviews: `e2e-results/v2-signoff-20261202/astra-review-perf*.txt`.
- [x] P10. Xcode 26.5 in the Tart VM `axe-xcode26` (macOS 26.6.2), release build of `7915657a9`, the Playground built there with Xcode 26.5 after two iOS 27-only APIs were fenced off (`a52021be3`). iPhone 17 Pro and iPad Pro 13-inch (iOS 26.5): plain 22 of 23 on both, agent 21 of 21 on the iPad and 20 of 21 on the iPhone; screenshot, describe-ui, describe-ui --point, record-video and button home ran. Results in `e2e-results/v2-signoff-20261202/xcode26`.
- [ ] P11. Three things that do not work on Xcode 26, each the same with the previous main's release build, so none is a regression: (a) plain `slider` to a value between the ends lands 0.1 to 2.6 % off, because on an iOS 26 runtime it takes the older route, one drag planned from the frame with no feedback; correction drags from the read-back value were tried and moved nothing (a sub-point drag is no drag, and on the iPad the start missed the thumb), so they were taken out; (b) agent `slider --value` on the iPhone ran out of time in 3 of 4 runs; (c) `rotate` turns the app but reports `rotationUnconfirmed`, and agent taps in landscape are refused as covered, because an Xcode 26 simulator's display keeps reporting portrait while the app turns. Plain taps and `describe-ui --point` in landscape do work there.
- [ ] P13. `make e2e-devices` on the physical iPad Pro (the Duo was in use), release payload of `14d5a85cd`: 13 of 14 checks (`e2e-results/devices-20261203T122048Z`). The failure is rotation with taps: 1 of 4 simulated turns confirmed, where 11 and 23 November confirmed 3 of 4. In each failed turn the app's interface turned but the device's display report kept the old orientation, and AXe refused the taps that followed (`displayOrientationMismatch`), as designed. The previous main's release build did the same that afternoon (1 and 2 of 4 against HEAD's 1 and 0 of 4), so it is the iPad's state, not a change in AXe. After the run the iPad's display report disagreed with its simulated orientation until it was turned seven times; it was left with the app in landscape and the report still out of step, which a physical turn of the iPad resets.
- [x] P12. The full end-to-end suite at `98de2be81`: 898 cases on the iPhone, Duo and iPad simulators (iOS 27.3), none failed, no issues, in 2 h 56 min (`e2e-results/20261203T083450Z`). The run reads FAIL only because it expected 895: `PlaygroundSketchTests` had gained the PencilKit slider case on 2 December without its count. The count is corrected in `61b329be2`, and that suite alone then passed 6 of 6 on each simulator with a release build of `61b329be2` (`e2e-results/rerun-sketch-20261203`). The physical iPad's plain and agent sweeps passed 22 of 22 and 21 of 21 on the same build.

Not pushed: `git push` still fails with an access-rights error, and the commits are unsigned.

## Open items for the owner

- Whether to report the Reminders defect to Apple; the log extracts in `e2e-results/benchmark-reminders/root-cause/` are enough for a report. The benchmark now works around it (Phase 13).
- The v1.8.0 timings in Phase 13 are the ones measured on 6 November. The release binary was in an earlier session's scratch folder and is gone, so they were not measured again beside today's build, which is what `AGENTS.md` asks for. Doing that needs the release downloaded again (`gh release download v1.8.0`).
- Interior slider values on a simulator take about 9.4 s since Phase 17 (one read process for all six reads, where each read had its own; 11.5 s before). The contact itself is about 7.5 s of that and was left alone.
- Split view on the physical iPad (S12, V8, V9) waits on the iPad being switched from Full-Screen Apps to Windowed Apps, which is the owner's setting to change.
- The autonomous `axe agent` loop in split view (V14) needs `TYPESAFE_API_KEY`.
- A simulator that has taken input for hours answers new input connections 3 to 4 s late (Xcode 27.2 beta 3). AXe now waits instead of failing, on plain connections since `cc39c8d49` and on owned ones since `d0885cfa2` (Phase 13), but the first command on each new connection is slow there until the simulator is rebooted. On the same simulator the ordinary-suite agent also saw typed text gain doubled spaces (`Hello,   x`), which cleared after a reboot; I could not reproduce it and have not investigated it.
- Ordinary `stream-video --format bgra` output cannot be decoded reliably: it ignores `--scale`, pads rows and has no frame boundaries. Unchanged from v1.8.0; no end-to-end case covers it.
- Closed on 6 December (P42): the selected input path stopped input when its display or motion feed was more than 0.5 s old. That tripped twice on the Duo in November: the display feed (0.57 s) at a load average above 100, with input quarantined, and the motion feed (0.51 s) at a load average of about 40, released cleanly. The owner decided busy machines get more margin; the limit is 1 s.
- The early-boot accessibility wedge ("No translation object" or every read timing out until reboot) hit three Duo suites on 10 November. The matrix's boot gate does not catch it; a rerun on a fresh boot passes.
- The plain keyboard commands (`key`, `type`, `key-sequence`, `key-combo`) and a `touch --down` lifted by a later `touch --up` still measure the screen in the client. Selected input has different rules for both (a focus identifier, a contact token), so folding them in would change behaviour.
- On the Duo, about 1 plain command in 1,000 stopped mid-input ("Input stopped") with the new route: 4 in about 3,700, against 0 in 680 with the previous build. The samples are too small to show a difference, and both routes use the same session and the same freshness check, which is the open item two bullets above.

## Future improvements

Not needed for the release; noted so they are not lost.

- Send the car picture's strokes through `axe batch`. The picture player runs one `axe` command per stroke and per swatch tap, about 290 in all. `batch` accepts `draw` and `tap` steps on simulators and devices, so each run of "tap a swatch, draw several strokes" could go out as one batch, with the tool changes left as separate commands because they read the screen. Estimated saving: about 30 s of a 5 to 7 minute device run, not measured. The player would also have to work out which strokes landed when a batch stops on a failed step. The owner decided on 10 November to leave it out for now.

AXe Mirror, from the review of 22 November. Nothing here is broken; in each case the better fix is bigger or riskier than the problem. The owner decided on 22 November not to fix these for now.

- The phone makes its own install key. Today the Mac makes the install certificate and sends each paired device the same key for the three local names. The certificate's name limit already stops that key vouching for any other site. A key made on the phone and never shared would be cleaner, but it means certificate signing in the app, a changed setup flow and a full retest of installs on a real device.
- A separate, low-priority stream for build downloads. Build pieces travel on the control stream, which outranks video, so on a slow link the picture stutters while a build downloads and recovers afterwards. Moving them touches the most delicate code in the product and needs an experiment on a throttled link first.
- Signed settings. The app reads a small settings record from plain DNS, so a hostile network could fake it, for example to show "Update needed". That network could block the connection anyway. The options are a signature published in DNS with each change, or reading the record over HTTPS from two resolvers that must agree.

## Decisions

Decisions made without the owner, with the reason.

- "Geo support" in the request is read as "Duo support".
- The device support working log (`docs/device-support.md`) is kept until the audit decides whether to condense it.
- `axe settings` wraps `devicectl` rather than private simulator APIs. `devicectl device info appearance` on the booted iPhone simulator and on the physical iPhone both returned the full appearance record, and a `--mode dark` write on the simulator took 0.28 s. There is no `simctl` fallback: without a `devicectl` that has these subcommands the command fails with `settingUnsupported`.
- `axe settings` never exposes `devicectl device settings reset` (factory reset), audio, biometrics or StandBy.
- One agent at a time edits Swift sources in the main checkout, because a second agent's half-finished edits would break the first one's build. End-to-end runs use a separate checkout (`/Volumes/Developer/AXe-verify`) on the three "AXe E2E" simulators; agents use other simulators.
- Mixed v1.8.0 and v2 installs are not supported, so the probe for a v1.8.0 raw broker is removed.
- The selected input wire protocol has never been released, so it may change without a compatibility path.
- Order of work on the input stack: bugs and behaviour-neutral removals first, then merging duplicate payload types, then folding the "ordinary" route into the selected route. The last step changes the path of every ordinary tap, so it needs a timing comparison before it is kept.
- `icon.png` is kept: nothing in the repository uses it, but it may be the GitHub social image.

## Blockers

- **Physical devices unreachable through CoreDevice (closed at 09:35 on 10 November, when the owner made them reachable).** From about 22:45, `devicectl device info lockState` and `details` time out for both the iPhone and the iPad (20 to 30 seconds each, still failing at 00:09), while `devicectl list devices` shows both as connected and simulator calls answer in 0.5 s. Every AXe device command makes those calls, so no device check can run. A direct tunnel screenshot by the device agent showed both devices awake and unlocked. It started during the device agent's first `make e2e-devices` run, whose harness then had the bug of leaving capture processes running. Restarting the user-level `CoreDeviceService` is the likely fix; the permission system refused that action, so it was not done. To clear it: quit and reopen Xcode's Device Hub, or run `killall CoreDeviceService`, or unplug and replug the devices. Device verification of tonight's fixes waits on this.
- **Duo screens read as "still changing" when nothing moves (fixed and merged).** The refusal appeared once more on 10 November, in `PlaygroundDuoHardwareInterruptionTests` at a load average of about 40, and not when that suite was rerun alone. Cause and fix are described under Phase 8. Workaround on older builds: fold the Duo open and closed once.

## Commit log

All 159 commits made on `v2` since `0aa6ed21b` before the one that last updated this log, oldest first. None is pushed. This table is generated from `git log`.

| Commit | Subject |
| --- | --- |
| `6ab92d88d` | docs(release): Add the v2 release readiness log |
| `2c7044ad1` | test(playground): Add Drawing and Zoom screens |
| `198a1e702` | feat(settings): Add axe settings for appearance, accessibility and location |
| `9f9d96ac9` | docs(release): Record audit results, settings and Playground evidence |
| `eecb92b82` | chore(repo): Remove orphan scripts, stale goldens and unused fixtures |
| `3d938025a` | fix(hid): Release a held contact before the raw broker exits |
| `6a7361854` | fix(output): Keep exit status and codes the same with --verbose |
| `19ffbeddf` | fix(batch): Use the measured screen for Duo gesture presets |
| `3979992b8` | fix(input): Report a shut-down simulator as not booted |
| `2f991f496` | docs(help): Correct tap, batch and --expected-pid help |
| `7ad37746a` | ref(input): Build each command's events once and share signal scoping |
| `8d1c5a0f8` | ref(input): Remove unused coordinate helpers and dead wrappers |
| `01ac672d3` | fix(settings): Let the text size alone decide Larger Accessibility Sizes |
| `3054520ba` | docs(release): Record the input-stack fix wave |
| `379715af0` | docs(release): Record the invalid baseline end-to-end run |
| `8f8f4a061` | fix(output): Code every error and print compact results by default |
| `a6fc4426d` | feat(output): Publish a payload schema for every command result |
| `526878eac` | fix(input): Check legacy edge insets on the measured size; code slider failures |
| `aab61ae57` | docs(output): Document result shapes, error codes and the payload schema |
| `342581d55` | fix(output): Keep framework dumps out of messages; name unparsed commands |
| `eadb117e5` | docs(release): Record device and agent waves, second e2e run and blockers |
| `274eea28b` | test(device): Generate the Playground project and stop leaked captures |
| `8cd8dc359` | fix(device): Keep the whole drag duration and sleep post-delays locally |
| `b7659d37a` | perf(device): Resolve devices in the broker and share one display read |
| `38f773ca0` | ref(device): Run translator lookups off the pool and drop duplicate checks |
| `0912e1cea` | ref(device): Name device files after the types they hold |
| `e044d5a3f` | fix(device): Print readable check names in doctor text output |
| `80b3bcb74` | ref(device): Share the readiness and lock gate with the display stream |
| `f9084fd4c` | fix(agent): Refuse plain-HTTP model URLs for remote hosts |
| `c7050c0e5` | fix(agent): Bind retries to the same native object and type refusals |
| `402e4e121` | fix(agent): Refuse a page of a snapshot whose screen changed |
| `7d4fe21c5` | fix(agent): Admit single actions on screens with ticking text |
| `8a16aa638` | fix(agent): Keep the shared table on a caller's own request error |
| `05471c02b` | fix(agent): Give ID and option refusals their own codes |
| `7c95e5f9e` | perf(agent): Trim the compact agent reply to what an agent acts on |
| `a57fd8df9` | ref(agent): Remove dead agent code and share repeated checks |
| `df461bc96` | ref(agent): Merge the three owned-tree input paths in performReserved |
| `b8bf74027` | ref(agent): Split AgentModeController into batch, focus and planner files |
| `1294da23a` | ref(agent): Split AgentModeSnapshot into capture, fingerprint and index files |
| `976137639` | docs(agent): State the HTTPS rule for model base URLs |
| `4f28af3ee` | test(agent): Read the held-touch receipt from the full view |
| `b93050d72` | docs(release): Record the merge, output-contract evidence and gesture plan |
| `abedff34f` | feat(draw): Add axe draw for one-finger strokes through many points |
| `f53c105bf` | feat(gesture): Run coordinate gestures on simulators without a flag |
| `f75a93767` | test(e2e): Check draw and pinch on the Drawing and Zoom screens |
| `3d3edfeeb` | docs(gestures): Document draw and flag-free gestures |
| `be2335b1e` | test(e2e): Type only after the page settles above the keyboard |
| `a7c65702d` | fix(output): Use one error vocabulary on device and agent paths |
| `4b859379d` | ref(device): Treat explicit default options as given and drop duplicates |
| `49a587d4d` | test: Share test fixtures and helpers and drop dead tests |
| `1c6da9be2` | docs(release): Record gesture evidence, triage results and open items |
| `bdd9ddcce` | ref(device): Route physical device commands through one protocol |
| `762e228b3` | docs(readme): Rewrite the README as a user guide |
| `614371b77` | docs(skill): Match refusal codes, device output and settings limits |
| `e837aa93a` | docs(changelog): Describe v2 as its net change against v1.8.0 |
| `6c7807450` | docs(device): Replace the device working log with a design document |
| `cb6cc95f2` | docs(agent): Separate the environment summary heading |
| `d9de6dfd8` | docs(release): Record the documentation rewrite |
| `f3060e258` | ref(input): Carry ordinary swipe, drag and draw in SelectedHIDPath |
| `9cfd54a05` | ref(input): Make Home a selected button kind |
| `bdbde8021` | ref(input): Use one keyboard primitive list and drop the file channel |
| `d6fa0cf73` | ref(input): Send raw keys without the raw broker's keyboard branch |
| `5d18508a7` | ref(input): Let the selected owner decide success |
| `48ca3215e` | ref(input): Rename LegacyDuo types to OrdinaryBroker |
| `8a6daeff4` | docs(release): Record the Duo display investigation and IDBKit prune |
| `f4f717862` | docs(help): Shorten the shared input and agent option help |
| `0f66f3ff1` | docs(help): Rewrite the input command help as synopses and examples |
| `db36a515a` | docs(help): Rewrite the media and device state command help |
| `ed0814ce3` | docs(help): Rewrite the root, settings and setup command help |
| `a3dfc799b` | fix(duo): Trust a steady stale display report that fits the hinge |
| `e0ecca91f` | ref(idbkit): Remove two unused AX admission members |
| `1c92ef4de` | ref(idbkit): Remove XCTest, REPL and device-only protocol leftovers |
| `68eea2ed9` | ref(idbkit): Remove unreached FBControlCore utilities |
| `667da47b8` | ref(idbkit): Remove instruments and xctrace support |
| `fb12b4021` | ref(idbkit): Remove command families AXe never calls |
| `75d57037e` | ref(idbkit): Remove code the command removals orphaned |
| `085823b4f` | docs(idbkit): Describe what the trimmed IDBKit keeps and removes |
| `e048b33da` | docs(release): Record the architecture wave and merged state |
| `4f266cec1` | fix(gesture): Size presets from the measured screen on every simulator |
| `20527d12c` | docs(readme): Match the bgra stream and follow-active recording to the code |
| `1a0584df9` | fix(batch): Print a sentence for a selected step that fails to parse |
| `e45b0d3db` | test(displays): Pin display read failures to a sentence and a code |
| `2a4ee5093` | docs(release): Record the polish wave and the final run start |
| `b623e4f21` | test: Check command option refusals and list-simulators as unit tests |
| `7bc02cf5a` | test(e2e): Run plain commands on ordinary simulators in the matrix |
| `879674514` | test(e2e): Delete unregistered suites now covered by matrix suites |
| `963cae85f` | test(e2e): Fit the ordinary suites to the iPad and drop the BGRA case |
| `5b2427fd1` | fix(batch): Report malformed agent batch JSON as invalid arguments |
| `46c18a694` | fix(stream): Declare the ordinary MJPEG boundary without hyphens |
| `a35e1270d` | fix(displays): Read a locked or dark rigid simulator screen |
| `dbdb01118` | docs(testing): Say the capture suites cover ordinary screens too |
| `cc39c8d49` | fix(hid): Wait for the guest input service before plain input |
| `e908ab579` | docs(release): Record the third run, its triage and the four fixes |
| `0d8a5b0d9` | docs(agents): Limit the full e2e suite to major milestones |
| `edbb353fe` | fix(selected): Word a failed wait instead of printing its Swift type |
| `6463de619` | test(duo): Match three Duo suites to the audited output |
| `c06e149e8` | test(duo): Read the held Home receipt under the button key |
| `25dfab0ca` | docs(release): Correct the run counts and record the Duo triage and timing |
| `2faeeedbc` | fix(gesture): Keep a default pinch radius inside the screen |
| `ba8619661` | test(device): Rerun single device checks with AXE_E2E_CHECKS |
| `ce809e81a` | docs(release): Record the device run, the pinch fix and the zoom reruns |
| `e9cb2485c` | docs(release): Close the device items in the progress log |
| `c1995e53f` | feat(playground): Add a PencilKit Sketch screen and a painting demo |
| `ea1115840` | test(e2e): Add PencilKit sketch checks for simulators and devices |
| `2a8dc0834` | docs(release): Record the drawing evidence, PencilKit work and comparison |
| `f97d11824` | docs(release): List the gesture gaps, painting bugs and remaining refactors |
| `cea002db1` | test(device): Find the Sketch canvas through elements a device lists |
| `a551b96ff` | feat(gesture): Add long press, double tap, drag hold and scroll-until |
| `9e325e7c5` | test(e2e): Cover the new gesture options on simulators and devices |
| `5974d8507` | test(device): Name the touch gesture check without commas |
| `abaa6cc23` | test(e2e): Open the Control Centre check from a screen with a known marker |
| `4c6501a46` | test(e2e): Paint a picture in the PencilKit checks |
| `47f7cec06` | fix(gesture): Retry a failed device screen read while scrolling until |
| `79ca2f220` | test(e2e): Drop repeated points from a picture's fill strokes |
| `986ecf927` | ref(selected): Give a request one payload enum instead of thirteen optionals |
| `76f538fd9` | test(device): Close a tool's options from a point read before they opened |
| `5f783420e` | docs(release): Record the gesture options, the picture checks and SEL-16 |
| `95335a390` | feat(gesture): Scroll inside an element, and stop at the end of the content |
| `6a5eaab54` | fix(gesture): Treat an empty point lookup as not visible while scrolling |
| `4b6b93964` | fix(gesture): Wait for the content to rest before scroll-until succeeds |
| `ad67ba737` | test(e2e): Paint a shaded 3D car in the PencilKit checks |
| `f657505b1` | docs(release): Record SEL-16's end-to-end run, the car picture and the slider limit |
| `0fd758ac1` | test(e2e): Tap the Sketch swatches by position and keep a tool in hand |
| `a1b74d1c3` | fix(gesture): Judge scroll-until only at rest, and let an element own its parts |
| `7ca36099c` | perf(device): Skip readiness reads after recent input and tap from one tree read |
| `614b25e5d` | fix(gesture): End each scroll-until step at rest so nothing is flicked past |
| `948517299` | test(e2e): Start the Sketch screen on the pen and scroll the picker under its tools |
| `04762105a` | test(e2e): Tap a picker tool for its options only once the strip is at rest |
| `588a1e9d0` | docs(release): Record the device timings, the Device MCP comparison and the scroll-until fix |
| `eaf1d3a51` | fix(device): Read large accessibility trees and scroll short strips on a device |
| `c96e375c9` | test(playground): Keep the Sketch canvas's strokes out of the accessibility tree |
| `16f331be5` | docs(release): Record the device rerun, the tree read limit and the passing checks |
| `81601c0fc` | docs(release): Close the items in the log that later work finished |
| `a1ee6c835` | docs(release): Note batching the car picture's strokes as a future improvement |
| `bad29dfa8` | build: Add make release-check, the quick release checks in one run |
| `37bf37ae3` | docs(changelog): Bring the unreleased section up to date |
| `0e9cff650` | docs(release): Record the release check and the CHANGELOG review |
| `8c1e45ac6` | docs(release): Record the SEL-17 timing of plain against selected input |
| `d4b9952fd` | perf(input): Let a running broker bind the screen for plain touch commands |
| `4ac61b349` | test(e2e): Confirm the first colour after a tool change in the picture player |
| `829069eeb` | docs(release): Record the plain-input change, its timings and its isolated runs |
| `96f6ebe53` | fix(bench): Read the current screen from a compact refusal reply |
| `d0f87e0e0` | docs(release): Record the agent benchmark against the last run and the baseline |
| `0a9b7f215` | docs(release): Record what the Reminders benchmark failure is and what is still unknown |
| `1c5c3eeba` | fix(agent): Send the typing phase again while the keyboard catches up with a focus tap |
| `95415b39e` | docs(release): Record the type --focus regression, its fix and its evidence |
| `d0a22a5f3` | test(e2e): Press Siri again when the simulator's Siri closes itself as it opens |
| `0fb3bb7ca` | test(e2e): Wait for the field to lose focus before the Duo selector comparison |
| `d0885cfa2` | fix(hid): Wait for the guest to answer a new owned connection as long as a plain one |
| `f7278726a` | docs(release): Record the three full end-to-end runs and the fixes they led to |
| `3e2ce1661` | docs(release): Record the owner's decision to skip the iPad device rerun |
| `199606564` | fix(bench): Accept the file an AXe screenshot was asked to write |
| `b3a721fc0` | docs(release): Record the 11 November agent benchmark against the baseline |
| `b27781e98` | docs(release): Record single-command timing against the v1.8.0 release |
| `56fd13315` | docs(release): Record the cause of the Reminders benchmark failure |
| `b1fb805ca` | fix(bench): Close Reminders' review gate before each Reminders job |
| `ca4249d40` | docs(release): Record the Reminders benchmark fix and its proof |
| `15fa2cf68` | fix(bench): Measure every tool with its official skill on UI interaction only |
| `ec2ed3e22` | fix(bench): Read FlowDeck and RocketSim output the way their skills produce it |
- [x] P14. A lagging iPad display no longer refuses every touch. After the device checks the iPad (on a keyboard case) reported `landscapeLeft`, its app frame was 1389 × 970 and a screenshot confirmed `landscapeLeft`, but its display still reported upside-down portrait, so AXe refused all input until the iPad was turned by hand. When the two reports disagree, a tree read now settles it by the shape of a screen-sized app frame; windows and the two landscapes still refuse. In that state, with the display report stale throughout: coordinate taps landed exactly, plain 22 of 22, agent 21 of 21 (`e2e-results/v2-signoff-20261202/stale-display`). Screenshots there are still turned by the device and come out sideways.
- [x] P15. Split view on the physical Duo (P8). With two apps on screen, one lookup confirms the left app's place instead of seven; the divider's and card's identifier and frame are one request each; and the other app is read a level at a time, each level's whole-element reads sent together and matched by order, since their answers name no element. 42 reads of five screens, each read both ways in the same read, gave the same tree every time, with up to 21 requests in flight answered in 0.1 s. Reading the right half's app: Settings 0.89 to 0.18 s, the Playground's controls page 1.5 to 0.29 s, Agent Examples 1.6 to 0.21 s. Left-half agent capture, release builds of `54123f3ad` and of this change, interleaved, medians of 9: 3.00 s to 2.38 s. Sweeps with the new build: right half plain 22 of 22 and agent 21 of 21; left half plain 22 of 22 and agent 21 of 21 (a first run lost three key checks when the right half was taken over by hand mid-run). A right-half agent capture end to end was not timed: the right half was in use. On the simulators, which share the placement code, `PlaygroundDuoSplitViewTests` passed 5 of 5 and `PlaygroundPadWindowTests` 2 of 2 (`e2e-results/split-batch-sim-1516`). Results: `e2e-results/v2-signoff-20261202/split-batch`.
- [x] P16. Xcode 26 rotation (P11 c). An iOS 26 simulator's screen was built from the host catalogue with its rotation fixed at upright, so `rotate` never confirmed and every agent action in landscape was refused. The row now takes SimulatorKit's UI orientation, which plain input already used (1 upright, 2 upside down, 3 at 90 degrees, 4 at 270), and agent input on these runtimes takes the Indigo route at any rotation, turning each point back to portrait points first: in landscape it had chosen Xcode 27's DTUHID route, which Xcode 26 does not have. In the VM (Xcode 26.5, iOS 26.5), four turns each on the iPad and iPhone simulators: every turn confirmed and all 8 agent taps landed. Sweeps with the fix, against the build before it on the same simulators: iPad landscape agent 21 of 21 (refused before), iPad portrait agent 21 of 21, iPhone landscape agent 14 of 21 (2 of 21 before), iPad portrait plain 19 of 23 (16 of 23), iPhone landscape plain 17 of 23 (13 of 23). What fails on both builds is the known slider gap, three `--inside` scroll presets on the iPad, and on the iPhone in landscape controls that do not fit its 402-point height. IDBKit's tests 336 of 336, AXe's 1546.
- [x] P17. The physical iPad on the release build of `49a0704a2`, display report still stale: plain 22 of 22, agent 21 of 21.
- [x] P18. Xcode 26 slider (P11 a and b). Plain `slider --value` on an iOS 26 runtime took the older drag planned from the frame, with no read-back, because the feedback route once could not bind the legacy display; since #101 it can, as agent mode's slider already showed. It now takes the feedback route: on the VM, 5 values each on the iPad in both orientations and the iPhone in portrait landed within 0.03 (before: up to 1.8 points off, every one failing the value check). A long move on these runtimes took 14.6 s against 10.2 s on Xcode 27 and about one in five ran out of the 15 s budget (the agent slider "timeouts" of P11 b); runtimes before iOS 27 now get 25 s, and 12 of 12 moves of 80 to 90 points passed at 16 to 18 s. Sweeps with the final build (`xcode26/landsweep-v7.txt`): iPhone portrait plain 23 of 23 and agent 21 of 21; iPad portrait and landscape agent 21 of 21 each and plain 20 of 23 each, the three misses being `--inside` scroll presets that also fail with the build before today's changes on the same simulator; iPhone landscape plain 17 of 23 and agent 14 of 21, where the misses are controls below the 402-point screen. Astra reviewed the split-view batching (`astra-review-split-raw.txt`): no bugs, and it names the one assumption, in-order answers, which the device measurements support.
- [x] P19. One simulator input route, stage 1: touches and buttons. Plain touches and hardware buttons on a runtime before iOS 27 go through the selected broker, which binds the one built-in display from the host catalogue and sends through Indigo on Xcode 26, or DTUHID where Xcode 27 runs `dtuhidd` for an iOS 26.5 simulator. Keys and batch kept their route. Plain sweeps against `00dffc2fd` on the same simulators: Xcode 26.5 VM iPhone portrait 23 of 23 (23), landscape 18 of 23 (17), iPad portrait 23 of 23 (20), landscape 23 of 23 (20); Xcode 27.3 with iOS 26.5, iPhone and iPad portrait 23 of 23 (23 and 23), landscape iPhone 18 of 23 (17), iPad 23 of 23 (14); iOS 27.3 iPhone 23 of 23 (23). What still fails on the iPhone in landscape is the controls below its 402-point height. Agent sweeps unchanged except one agent `slider --ref` that stopped at 15 s, which passed 12 of 12 when repeated on both builds. Xcode 26 tap 0.24 s (0.5 s before), first tap 0.6 s, Home 0.23 s (0.13 to 0.32 s). `button apple-pay` leaves the same screen as before on Xcode 26. Results in `e2e-results/consolidation-20261203`.
- [x] P20. One simulator input route, stage 2: keys. `type`, `key`, `key-sequence` and `key-combo` before iOS 27 go through the selected broker too; a session on Xcode 26's CoreSimulator (before 1155.4) opens Indigo at once instead of trying DTUHID first, which also started a log reader for every key command. Same sweeps as P19 with the same results, agent sweeps in the VM unchanged (iPhone 21 and 14 of 21, iPad 21 and 21), and four more typing checks (210 characters of punctuation, standard input, composed characters, 20 keys in a sequence) 4 of 4 on every simulator with both the old and the new build. Keys on iOS 26.5 with Xcode 27 and no `dtuhidd` running: 0.19 to 0.23 s each on the old direct Indigo route, 0.14 to 0.18 s through the broker; 70 characters 0.21 s and 0.16 s. In the Xcode 26 VM the broker is slower than the direct route (a key 0.4 s against 0.2 s): every broker phase there takes about four times as long as on this Mac, and its 25 ms stabilization wait 40 to 160 ms, while its main thread is idle. That is the VM's treatment of a background process; the same phases on this Mac, reading the same host display catalogue, take 8 to 30 ms.
- [x] P21. One simulator input route, stage 3: batch. A plain batch before iOS 27 runs in the broker's ordinary batch session, so one rule now decides every plain simulator input: the Duo, an iOS 27 verified profile with `dtuhidd` running, or any single-screen profile before iOS 27. Eight batch checks (taps by ID and at a point with a sleep, a press split over two steps, a swipe, a scroll preset, focus-type-edit, a 100-character text, dismissing the keyboard) 8 of 8 on the Xcode 26 VM iPhone and iPad with the old and new build, on iOS 26.5 with Xcode 27 (both builds), on iOS 27.3 and on the iPhone Duo simulator; plain sweeps 23 of 23 on each. On iOS 26.5 the checks took 0.46 to 1.45 s each, against 1.47 to 3.13 s on the batch's own connection. `gesture double-tap` in a batch is refused on both builds with a message that names pinch. The message now names the gesture refused.
- [x] P22. One simulator input route, stage 4: held touches. `touch --down` and `touch --up` as separate commands go to the selected broker's retained contact on every simulator the broker takes, rigid ones included; the raw broker now serves only a simulator the broker refuses. Three split presses (down, 0.8 s, up) 3 of 3 with the old and new build on the iOS 26.5 iPhone and iPad (Xcode 27), the iOS 27.3 iPhone, the iPhone Duo simulator, and the Xcode 26 VM iPhone and iPad; 1.22 to 1.29 s each on iOS 26.5 against 2.26 to 2.46 s. The app records the finger 15 to 56 ms after `touch --down` returns. Plain sweeps 23 of 23 and batch checks 8 of 8 in the VM. Full `make e2e` on the iOS 27.3 iPhone, iPad and iPhone Duo simulators: every suite passed but two. `PlaygroundInputHandoverTests` (iPhone) expected the old refusal of a selected press while a plain touch is held, `failedNoReplay`; the broker now holds that touch and refuses before input, `rejectedBeforeInput` with `busy` and nothing sent, as on the Duo. Test updated; the suite passes alone. `PlaygroundDuoHingeWindowTests` missed one rotation confirmation and passes alone.
- [x] P23. One simulator input route, stage 4b: `slider --label`. Its drag, still planned from the slider found by its label, goes through the broker on every simulator the broker takes, with the same 120 steps over 2.4 s and the same rests (0.05 s before moving, 0.2 s before lifting; a broker drag path can now carry its own end rest). Six values by label on the Playground's slider, 6 of 6 with the old and the new build on the iOS 27.3 iPhone, iPad and iPhone Duo simulators, on iOS 26.5 with Xcode 27 (iPhone and iPad) and in the Xcode 26.5 VM (iPhone and iPad; the old build stopped once at 15 s on the iPad).
- [x] P24. One simulator input route, stage 4c: `axe agent`. The autonomous loop sends its taps (a switch with the physical style), typing, Return and scrolls through the broker, as the plain commands do, instead of a cached direct connection and its own orientation probe. Checked against a scripted stand-in for the TypeSafe API on this Mac (seven actions on the Playground: two taps, a switch, a text field typed into, Return, a list shown and scrolled): 7 of 7 with the old and the new build on the iOS 27.3 iPhone, iPad and iPhone Duo simulators, iOS 26.5 with Xcode 27 and the Xcode 26.5 VM. 9.2 to 10.0 s a run before, 6.1 to 7.1 s now on this Mac; the loop reads the screen sooner after each action and so asks again about a screen that was still changing, 9 or 10 requests for the 7 actions against 8. The stand-in first moved on after a discarded decision, which skipped actions on the Duo; it now waits for each action to run, as a model proposes it again.
- [x] P25. One simulator input route, stage 5: the first seconds after a boot. The broker takes every single-screen profile with metadata, `dtuhidd` running or not. On iOS 27 before `dtuhidd` runs, its session opens Indigo first, the transport the plain commands used there, and the broker starts `dtuhidd` itself once the boot is 10 s old (until then a DTUHID connection holds its first keys and lands its first taps late). Only a profile without metadata keeps the direct route; every one of the 133 installed device types has it. Cold boot of the iOS 27.3 iPhone and iPad with Device Hub closed: a tap at 6.5 s, typing at 7.8 s and taps after 10 s land with the old and the new build alike (on the iPhone three taps after typing miss on both, under the keyboard); first tap 1.2 s (old 1.2 s iPhone, 3.9 s iPad), then 0.07 to 0.09 s. Isolated reruns pass: iPhone `PlaygroundColdInputHandoverTests`, `PlaygroundInputHandoverTests`, `PlaygroundOrdinaryInputTests`, `PlaygroundOrdinaryBatchTests`, `PlaygroundCoreTests`; iPad `PlaygroundOrdinaryInputTests`, `PlaygroundOrdinaryBatchTests`; Duo `PlaygroundSimulatorLifecycleTests`.
- [x] P26. One simulator input route, stage 6: the old routes deleted. With the broker taking every simulator AXe can take, the direct route (`HIDInteractor`, each command's fallback, the batch's own connection), the raw touch broker (`hid-broker` without `--selected` is refused) and the orientation probe (`OrientationAwareCoordinates`, `SimulatorOrientationReader`) are gone: about 2,600 lines with their tests, 180 added. A profile without metadata is refused before input with `inputUnavailable`. Unit tests 1509 of 1509 (40 removed with the code they covered). Plain sweeps 23 of 23, agent sweeps 21 of 21, batch checks 8 of 8, split presses 3 of 3, slider by label 6 of 6 and the agent loop 7 of 7 on the iOS 27.3 iPhone, iPad and iPhone Duo simulators and on iOS 26.5 with Xcode 27 (iPhone and iPad); one agent sweep stopped in its own set-up straight after an app relaunch and passed 21 of 21 when repeated. The same set 23, 21, 8, 3, 6 and 7 of each in the Xcode 26.5 VM (iPhone and iPad). Isolated e2e reruns pass: iPhone `PlaygroundCoreTests`, `PlaygroundDrawingTests`, `PlaygroundGestureConvenienceTests`, `PlaygroundOrdinaryRegressionTests`, `PlaygroundOrdinaryInputTests`, `PlaygroundOrdinaryBatchTests`, `PlaygroundInputHandoverTests`, `PlaygroundColdInputHandoverTests`, `PlaygroundKeyboardTests`, `PlaygroundOrdinaryTextTests`, `PlaygroundOrdinaryButtonTests`; iPad `PlaygroundOrdinaryInputTests`, `PlaygroundOrdinaryBatchTests`, `PlaygroundGestureConvenienceTests`, `PlaygroundKeyboardTests`; Duo `PlaygroundDuoBatchCoverageTests`, `PlaygroundDuoLegacyBatchInterruptionTests`, `PlaygroundDuoRawLongTextTests`, `PlaygroundSimulatorLifecycleTests`. No full `make e2e` since.
- [x] P27. Unused code left by the one input route removed (about 580 lines): `connectToHID` and the simulator `disconnect` that only closed its cached connection; `FBSimulatorHID`'s replacement connection (a touch refused for an unusable touchscreen now fails that command and the next one opens a fresh connection, as the input service always did on iOS 27), its `send(event:)` helpers and `flush`; `FBSimulatorHIDEvent.pinchAt` and `shortKeyPressSequence`; `FBSimulatorHIDGesture.swipe` and `drag`; the letterbox helpers; the test-only text converter in `TextToHIDEvents` and the unused reverse key table; Mirror input's unread CSV logs. AXe unit tests 1509 of 1509, IDBKit tests 336 of 336; `rotate left`, a landscape tap and `rotate right` checked on the iOS 27.3 iPhone simulator. `scripts/e2e-mirror.py` not run.
- [x] P28. Device and simulator input, stage 1: one wire definition. A device's digitizer, keyboard and button messages and a simulator's DTUHID messages come from one builder (`CoreDeviceHIDMessage`) over one value type (`RemoteXPCValue`, moved into IDBKit); the simulator now sends the device's envelope (a feature name for each kind, no `isBarrier` key). A device's points go through the simulator's `FBSimulatorHIDDisplayContext`, and both use one edge mapping with the device's measured numbers (left 1, bottom 3, right 4, top none); the simulator only ever sent bottom and right, which did not change. `XPCEncoder`, the DTUHID `Encodable` models and `OrientationCoordinateMath` are gone: +203, -468. Unit tests 1509 of 1509, IDBKit 336 of 336. Plain sweeps 23 of 23 on the iOS 27.3 iPhone, the iOS 26.5 iPhone (Xcode 27) and the iPhone Duo's inner screen in landscape; Home pressed on both iPhones; `split-view left` and `full left` on the Duo simulator. Physical iPad and iPhone Duo (inner screen), both landscape: 20 of 23, the three misses being `--inside-id` scrolls naming scroll views, which a device's tree does not hold.
- [x] P29. Device and simulator input, stage 2: one input layer. A device's HID connection is a transport (`PhysicalHIDTransport`) under `FBSimulatorHIDSession`, which owns, validates and releases every contact, key and button as it does on a simulator; a touch held between operations stays in the session that began it. Device commands, the device agent and the slider send the simulator's own `FBSimulatorHIDEvent`s (one Codable `.input` operation replaces the device's touch, keys and button operations); `PhysicalTouchStep`, `PhysicalKeyStep`, `PhysicalDeviceButton`, the device's pinch, rotate and two-finger geometry, its ledger and its signal handling are gone. Device timing kept: 0.05 s taps, 0.08 s buttons, 30 ms between keys sent back to back (the 30 ms after a key that a wait already follows, and after the last key, are dropped). Pinches and two-finger gestures now take the simulator's motion and read the display once more. Stage total +513, -583. Unit tests 1509 of 1509, IDBKit 336 of 336. Physical iPad and iPhone Duo, landscape: plain 20 of 23 and agent 18 of 21, every miss an `--inside-id`/`--ref` naming a scroll view a device's tree does not hold; a held batch touch, Home, and an interrupted held touch (released, pad counted once, next tap on a fresh connection). `gesture swipe-from-bottom-edge` does not go home on the iPad Pro in landscape, with released v2.2.0 either.
- [x] P30. Device and simulator input, stage 3a: one input service program. `hid-broker --udid` serves a simulator or a physical device, chosen by the UDID; the separate `physical-device-broker` command and the `--selected` flag are gone. The device client starts its service through the simulator's connect-or-start loop (`HIDBroker.connectToReadyBroker`, now taking each target's handshake), both services accept through one helper, and the device's agent requests and replies travel typed instead of as JSON inside JSON: +104, -161. Unit tests 1509 of 1509. Physical iPad plain 20 of 23 and iPhone Duo agent 18 of 21 (the scroll-view misses again), iOS 27.3 iPhone plain 23 of 23 and a three-step batch; each target ran one `hid-broker` process. The two wire formats (newline JSON with one request per connection for a simulator, length-prefixed frames with leases for a device) and their request types remain.
- [x] P31. Device and simulator input, stage 3b: one wire. Every input service message, for a simulator and a device, is one frame (four-byte length, then JSON) written and read once (`HIDBroker.frame`, `readFrame`), and every service greets its client with one `HIDBroker.Hello` (version, process, build, target, or a refusal). The simulator's newline reader, its handshake and `SelectedAXWire.readResponse` go, and so do the device socket's own frame loops; each target keeps its own request type (one request per connection for a simulator, leases for a device) and its own peer and build checks. Wire versions: simulator 96, device 2. +181, -232. Unit tests 1509 of 1509. iOS 27.3 iPhone: plain 23 of 23, agent 21 of 21, batch 8 of 8, split press 3 of 3, a cancelled 4,000-character `type` (stops; the simulator works through about 2,200 keys already sent for some 20 s, the same on the previous build). Physical iPad: plain 20 of 23, agent 18 of 21 (scroll-view misses), a held batch touch; the iPhone Duo dropped off CoreDevice during the run.
- [x] P32. Device and simulator input, stage 4: shared screen logic (3b89849ae). One rotation table on `FBSimulatorHIDDisplayContext` (`nativePointSize`, `nativePoint(fromLogical:)`, `nativePoint(from:)`, `logicalRect(fromNative:)`) replaces the device display's, the panel frame transform's, opaque-frame admission's, the Indigo transport's, the translation request's and the slider pickup's own copies. `AccessibilityQuery.matches` decides whether a selector names an element on a simulator and on a device; `GesturePreset.inside`, the slider drag fraction and the shortcut modifiers are shared; `FBAXSplitView` holds the divider and status-bar probe points, the card test and the frame parser. Unused accessibility features removed: the profiling collector and coverage grid, request options and response fields nothing set or read, seen PIDs, remote content, the live-batch comparison and test-only helpers. +206, -984. Unit tests 1510 of 1510, IDBKit 336 of 336. Sweeps on the iPhone, iPad and iPhone Duo simulators (iOS 27.3) and an iPhone 17 (iOS 26.5): every plain (23) and agent (21) check passed except `gesture scroll-up --inside-id` on the Duo and the iOS 26.5 iPhone, which the previous build and released v2.2.0 miss as well; physical iPad 20 of 23 and 18 of 21 (the scroll-view misses), device scroll-until and element tap pass. Left out on purpose, because they would change behaviour: the device's and the simulator's element lookup rules (a simulator prefers switches and actionable elements, a device needs one owning match), the device's iPad window placement, and the agent's half and home-screen rules. Sharing the split-view probe itself would need a reader protocol over two tree APIs that ask different questions, more lines than it saves.
- [x] P33. Bug: on a physical device, `swipe`/`gesture --until-id` stopped scrolling while another branch's frame (a toolbar) still covered the target, because the device was never asked what was on top; a simulator asks, and a device tap already did. Scroll-until and tap now share one check (fcd2c9401). A unit test fails on the old rule and passes now.
- [ ] P34. `gesture swipe-from-bottom-edge` does not go home on the physical iPad Pro (iPadOS 27.2.1) in landscape, with v2.2.0 as well. Ruled out on 4 December: the edge number (each of 0, 1, 3, 4 forced in the input service), the start point (20, 1, 0.5 and 0.25 points from the edge), the speed (0.3 to 1.0 s) and the app (the Playground and Settings). A top-edge pull opens Notification Centre on the same iPad, and the Home button goes home. Not yet tried: portrait, comparing the stroke with a real finger's events, and edge number 2, which is a simulator's number for the panel's native left edge (P35): a landscape iPad's bottom is a native side edge.
- [x] P35. Regression from P28 (aa3a8b6d9), found by `make smoke` (P36): `split-view left` and `right` failed on the iPhone Duo simulator's inner screen in landscape at rotation 270 ("The app did not snap to the left half") and worked at 90. At 270 the screen's bottom is the panel's native left edge, and P28 gave the simulator the device's edge numbers, so its stroke from the bottom went out flagged 1 instead of 2, and iOS took it for a touch on the app. P28's note that the simulator only ever sent bottom and right was wrong. Each side now sends its own number: a simulator top 1, left 2, bottom 3, right 4 (as before P28), a device left 1, bottom 3, right 4 and top none (unchanged); the native top is its own case again, so a stroke from it is not taken for an edgeless one. At rotation 270: b277304ae (before P28) splits, 7f65ed379 (P31) and 5434f18f1 fail, the fix splits twice; at 90 all split. A plain sweep at 270 passed 23 of 23 before the fix: ordinary input carries no edge. New unit tests pin both numberings and the touch message. Unit tests 1515 of 1515, IDBKit 336 of 336. Isolated reruns pass: Duo `PlaygroundDuoSplitViewTests`, `PlaygroundDuoMotionOptionsTests`, `PlaygroundGestureConvenienceTests`; iPad `PlaygroundGestureConvenienceTests`, `PlaygroundPadWindowTests`; iPhone `PlaygroundGestureConvenienceTests`. `PlaygroundPadWindowTests` failed twice with the fix after a smoke run had left Settings' window place in the iPad's right half, so Settings came back beside the tiled Playground; from a clean start it passes with the fix and with the previous build, and the smoke run now ends its split view as that suite does.
- [x] P36. `make smoke` (`scripts/smoke.py`), the check to run after a change: every command once, plain and in agent mode, on the iOS 27.3 iPhone, iPad and iPhone Duo simulators (outer screen, inner screen and the right half of split view), an iPhone on the newest older runtime (iOS 26.5), through AXe Mirror (the whole `scripts/e2e-mirror.py`) and on the Mac; a physical device only when named with `--device`. The targets run in parallel on simulators that stay booted: 416 checks and 32 of 32 commands in about 7 minutes on this Mac. `axe agent` runs against a local stand-in for TypeSafe. A sweep with up to four failures tries them once more in the same layout when the Mac is less busy, and the summary lists those. Its first runs found P35 and P37, and three things it now does itself: it turns each screen upright (a full e2e had left the Duo's outer screen in landscape, where its 466 points hide the slider and switch and AXe rightly refuses an element off screen), relaunches the Playground before the command checks (the sweep leaves the page scrolled), and ends a split view as `PlaygroundPadWindowTests` does. On the physical iPhone Duo (`make smoke DEVICE=00008160-001844641E280036`, device only) the first run passed both sweeps (22 of 22 plain, 21 of 21 agent) and failed `describe-ui` and `record-video` because the device stage did not relaunch: a device's tree holds only what is on screen, and the counter was above it. With the relaunch it passed 57 of 57 in 6 minutes, the agent sweep taking 226 s of them.
- [x] P37. A plain `tap --id` on an element that its scroll view has scrolled out of sight, while its frame is still on the screen, reports success and taps whatever covers that point. On the Duo Controls page scrolled 63 points, the counter sits under the page header and the tap lands on the header. Released v2.2.0 does the same; `tap --id --agent` refuses before input (`failedBeforeInput`). Fixed on 4 Dec, as the owner asked, on the condition that a plain tap is no slower than v2.2.0. A plain selector tap on a simulator now looks up what is at its tap point before sending (`AccessibilityPoller.requireOnTop`) and taps only when the lookup finds the element, one of its parts or something that holds it: `AccessibilityTargetResolver.owns`, scroll-until's rule moved where both use it, so scroll-until cannot call an element on screen that the next tap refuses. Another element, a popover's dismiss region, another app's alert, or nothing accessible at the point refuses with `elementNotHittable`; a failed lookup lets the tap through. The device's way, looking only when the tree shows another element over the point, does not work on a simulator: its tree has containers the size of the screen in other branches, so 64 to 82 % of the named elements on the Playground, Settings and Contacts had their tap point inside another branch's frame. The lookup runs every time and pays for itself: the selector's tree read asks only for the attributes a tap uses (`selectorRequestKeys`), and the lookup reuses that read's simulator and measured screen (`AccessibilityFetcher.fetchSelectorTree`, `ReadContext`); scroll-until reads the same way. `tap --id feature.tap` on the Playground, 7 alternating pairs of 5 warm taps, medians: iPhone 18 Pro 349.2 ms in v2.2.0, 320.2 now; iPhone Duo inner screen 389.7, 363.8; iPad Air 347.6, 322.4; faster in every pair on each; the lookup alone, before the cheaper read, had cost 10 ms on the iPhone and 29 ms on the Duo. The coordinate tap is unchanged. Red/green on the iPhone and the Duo with the counter scrolled under the navigation bar: v2.2.0 reports success at the bar and the counter does not change; the fix fails with "Another element, Heading 'Duo Controls', is at the matched element's tap point" and sends nothing. The first suite run found `PlaygroundDuoKeyboardInterruptionTests` relying on the old tap: holding a letter opens the software keyboard's accent picker, whose dismiss region covers the page, and the test's `tap --id text-input-field` only ever closed the picker; the test now closes it first (`closeAccentPicker`), 4 of 4. Left as they are: `batch` selector steps (they reuse one tree read and do not look), a covered target under `--wait-timeout` is refused at once rather than waited for, as on a device, and the device's and simulator's verdicts stay two functions over different trees. Unit tests 1522 of 1522, 7 of them in `TapCoverTests`; isolated suites with the first version: iPhone 59 of 59 (Core, gestures, keyboard, ordinary input and regression, sketch, handover, independent pair, semantic switch, agent), iPad 49 of 49, Duo 54 of 54 once the keyboard test closed the picker; with the shared rule: iPhone 41 of 41, iPad 27 of 27, Duo 21 of 22 (`longPressAtAPoint`: `simctl launch` failed with "No such process" before any AXe command). `make smoke` with the shared rule: 404 of 409; the five were agent `slider --value 25` on the iPhone and iPad under the run's own load (5-minute average 18; alone it passes in 9.4 s), a clipboard check that raced another target's copy through the shared Mac pasteboard (the smoke run now takes turns), and one Mirror swipe.
- [ ] P38. Left for the owner from the review of the consolidation (4 Dec, five read-only reviewers over 1b97ccc26^..HEAD); the rest of what they found was fixed in its own commit. a) `button apple-pay` on an Indigo session (Xcode 26, or iOS 27 in its first seconds) now goes out as two side-button presses, because the input session always adapts events for DTUHID; the old route sent Indigo's own Apple Pay button. Fix: adapt by the session's transport; needs the Xcode 26 VM to check. b) iOS 26 under Xcode 27 lost the early-boot wait the deleted `HIDInteractor` made before opening DTUHID (until the boot is 10 s old); `opensIndigoFirst` covers iOS 27 and later only, so taps in an iOS 26 simulator's first seconds may land late. c) On a rigid iOS 27 simulator before `dtuhidd` runs, `gesture swipe-from-bottom-edge` takes `SplitViewStroke`'s own DTUHID connection, which starts `dtuhidd` early, where 24f52c5bf used the ordinary route. d) A device `swipe`/`gesture --until-id` waits its pre- and post-delay on every scroll (predates the range). e) A device batch tap after `touch --down` now drags the held finger, as a simulator batch does, where the old device owner refused it. f) The device `.input` delay cap rose from 60 s to 600 s. g) `split-view` strokes, the home swipe and one-screen `rotate` still open simulator input themselves rather than through the input service (about 40 lines; needs split view rerun at rotations 90 and 270). h) Naming: the one input service is still called `Selected…`/`Ordinary…`/`Legacy` in about 90 types; a rename of the central types is mechanical but large. i) The simulator's one-connection-per-request protocol and its batch channel could move to the device's lease protocol (about 250 lines; a lease is exclusive where the simulator service takes 8 clients).
- [x] P39. The full end-to-end suite at `c897446f9`, after P37 and the consolidation clean-up: 897 of 898 cases on the iPhone, Duo and iPad simulators (iOS 27.3, Xcode 27.3 beta 2), in 2 h 58 min (`e2e-results/20261205T000404Z`); iPhone and iPad passed every suite. The one failure: in `PlaygroundDuoSplitViewTests`, `split-view pin` straight after two swaps refused with "The screen is not split" while the screen was split. A read can miss the divider just after a change, and a missed read counts as no split view; the loop that confirms an action already tried again, but the first read before `swap`, `pin`, `unpin`, `full` and `home` refused on one miss. It was seen once in about 60 swap-then-pin sequences that night (the suite had passed its previous 8 runs, and 3 isolated reruns on the same build passed) and 15 scripted swap-swap-pin rounds did not reproduce it, so the red/green is at unit level: a read that misses the divider and then finds it refused before the fix and goes through after it. The command now reads again for a second before refusing, which is one more read on a device; a command that goes through costs nothing more (`f9033894c`). Unit tests 1522 of 1522 twice; the Duo split-view suite passed twice on the fixed build and the 15 scripted rounds stayed clean. `make release-check` at `f9033894c`: 7 of 8, the readiness log's open items being the only failure. Device smoke on the physical iPhone Duo at `f9033894c` (5 Dec, once its accessibility reads answered again): the first run 52 of 57, the agent-mode `type --focus --ref` stopping with `focusObservationFailed` after 25 s (13 s when it passes) and the four key checks after it, which need that typed field, failing with it; the rerun, traced, 57 of 57. The first run had no trace, so its failed read is not explained.
- [x] P40. The e2e suite overhauled on 5 Dec, as the owner asked: each behaviour proven once, on the simulator where it can differ, with checks sharing one Playground launch. A full `make e2e` now plans 209 cases (iPhone 78, iPad 38, Duo 93) instead of 898, about 1 h 25 min of matrix time instead of 2 h 58 min (Duo 131 to 43 minutes). The reference iPhone holds every device-independent check. The Duo holds what it changes: plain, selected and agent input in all 7 positions on the renamed Controls page, both halves of split view at 90 and 270 degrees, split-view arrangement, input stopped by a fold, open or rotation for every input kind and route, hinge, display identity and media per display. The iPad holds plain input, the windowed iPad, PencilKit and media. `make e2e` then runs smoke for the iOS 26.5 iPhone, AXe Mirror and, new, a commands target for the five commands the matrix never calls (`settings`, `serve`, `agent`, `device-port`, `shutdown`), so one run covers all 32 commands. Six coverage maps in `e2e-results/overhaul-2026-12-05/` record where each of the 533 old cases went: 275 kept, 218 merged, 40 removed as duplicates; a read-only coverage review found six gaps, five restored and the Siri check kept as changed. The full run at `d8e555f32` (`e2e-results/20261205T141331Z`): iPad 38 of 38, smoke 105 of 105 (Mirror 51 of 51), iPhone 77 of 78 (a test that read the Agent Examples page before it settled, fixed in `39c82d3fa`). The Duo stopped after 47 cases: an agent `type` during an open timed out its guest barrier 24 minutes after boot, AXe quarantined input, and the matrix stops on a quarantine. The Duo now reboots after 12 minutes instead of 25 (`d1910bc0d`). Isolated reruns then passed every planned case: the iPhone fix, the 57 Duo cases (53 passed; a batch check that did not allow the tap a stopped step had started, fixed in `376cbc5cb`, and three intermittent Duo slowdowns), the three affected Duo suites twice (19 of 19 both times) and the lifecycle case. Three AXe fixes came out of the work: `slider` waits out one stalled read after release (`91513c012`), `split-view full` fills the iPad screen with a window that has slid aside (`d361a533b`), and a refused selector tap says what covered it (`9bdb5d177`). Split view on a physical Duo (`0be4efe89`) is committed but has not run on hardware.
- [x] P41. Left for the owner from the e2e overhaul (5 Dec), answered and closed on 6 Dec. a) Carry on after an input quarantine: done (c077121d2). The runner keeps the record with the results, shuts the simulator down, removes the record, boots afresh and runs the rest; the run still fails. Live on the iPhone simulator with a made-up record: second try and the next suite passed, device FAIL, exit 1. b) Retry a failed suite once on a fresh boot and list it: done (c077121d2). Live with the first `swift test` made to fail: fail, fresh boot, pass, listed under `retried`, exit 0. The live test found a fault in every fresh boot the runner makes: for about two seconds after a boot reports ready, `simctl launch` fails outright ("did not return a process handle"), so the second try failed in half a second, 3 of 3. A fresh boot now ends with one Playground launch that worked (c555d3d4a). c) Plain `type` returning while the app still shows 52 to 156 of 256 characters: the owner's answer is to do nothing; long text is an edge case. d) The Siri check stays as it is (the owner picked option A): SpringBoard's logged press, release and activation, with the window or iOS's own dismissal. The Duo hardware suite still needs the real window. e) The "recent simulators" failure was the test, not AXe Mirror (af29ed752). The app lists running simulators first, so with seven or more running the recent ones start below the viewer's screen, where a list row is not in the tree; the check waited for a row it had to scroll to. Red with a seventh simulator booted (42 of 43), green 51 of 51 with it. The same run showed a second race in the demo check: Safari was started in the same second the viewer's move to the relay restarted the sample app (CoreSimulator log, 17:34:17), so the lock had nothing to notice; the check now waits for the second stream. Seen and left alone: a demo visitor on the host's own network, where macOS closes that network to the host, has the sample app started twice, about four seconds apart. f) The selected `slider` at about 9 s a value on iOS 27 (10 to 13 s on a busy Mac): the owner's answer is to leave it. About 1 s is the contact moving; the rest is reading, because iOS 27 refreshes a held slider's accessibility value only every 0.3 to 0.35 s and each of five settle waits costs 0.5 to 0.8 s. g) Device smoke on the physical Duo with split view: PASS, 125 of 125 in 841 s (`e2e-results/smoke-20261206T171007`): full screen 43 of 43, split-right 44 of 44, split-left 23 of 23, both swaps. iPad windowing is not for this release (owner, 6 Dec); the research branch is kept.
- [x] P42. Smoke from shut-down simulators, and input limits on a busy Mac (6 Dec). The owner's `make smoke`, started with every simulator shut down on an idle Mac, failed the agent slider on all four simulators and quarantined the iPhone, which then refused `record-video`, `serve`, `batch`, `agent` and `button home`. Cause: the run boots its simulators at once (load average 600 to 830 for about two and a half minutes) and tested while they were still starting; sliders that take 9 s took 13 to 27 s. Processor load alone does not do it (72 busy processes: sliders still 9 s). Reproduced with a boot storm (six simulators shut down and booted together, plain sliders on four at once) and each stop's reason logged: the slider's 15 s budget ("deadline" at 13.9 to 17.5 s); the display feed 0.543 s old against its 0.5 s limit, which stopped held input with nothing changed; and after that stop both 100 ms reads that confirm a release running out around a release sent and drained in 0.6 s, which is what quarantined. Three storms at those limits: 5, 2 and 6 failed sliders of about 48, 2 quarantines. Three with wider limits: 3, 0 and 2, no quarantine. Changed: slider budget 30 s on every route and runtime (the endpoint route and the frame drag had their own 15 s), feed age 1 s, each release read 1 s inside 5 s for the whole release. A change the feed carries still stops input at once; the feed is still read every 0.1 s. Wider limits do not make sliders reliable during a boot storm, so smoke no longer tests in one: it boots every shut-down simulator of the run first, the Mirror ones too, waits until the processors are at least half idle three readings in a row, asks each for its screens and boots again any that cannot answer (the Mirror viewer came out of a seven-simulator boot that way and still could not twelve minutes later). Cold-start `make smoke` after the changes: 409 of 409 on the simulators with the Mirror stage failing on that viewer (`e2e-results/smoke-20261206T151603`), then 462 of 462 with no second tries once the screen check was in (`e2e-results/smoke-20261206T153055`, 459 s after 49 s of booting). Isolated suites on the new limits (`e2e-results/limits-20261206`): the ten Duo suites for input stopped by a fold, open or rotation and for held contacts, 33 of 33 cases; `PlaygroundSelectedSliderTests` and `PlaygroundAgentSliderTests` on the iPhone, 2 of 2. Unit tests 1361 of 1361; script tests 64 of 64. Not measured again: plain tap speed, which these limits do not enter (they are upper bounds, and the feed's reading interval is unchanged). Also new: `make cleanup` (`ALL=1` deletes the dedicated simulators too), one Ctrl-C stops smoke and tidies up, a quarantine after `slider` records what could not be confirmed, and the sweep keeps the whole reply of a failed agent command.
