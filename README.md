<img src="banner.png" alt="AXe" width="600"/>

AXe is a command-line tool that automates iOS simulators, including the dual-screen iPhone Duo, and connected iPhones and iPads. It reads the accessibility tree, sends taps, typing, gestures and hardware buttons, captures screenshots and video, and changes device settings. An agent mode gives AI agents checked, stateful control of the UI, and `axe remote` puts this Mac's simulators on your iPhone or iPad, live and touchable, with your builds to install.

[![CI](https://github.com/cameroncooke/AXe/actions/workflows/release.yml/badge.svg)](https://github.com/cameroncooke/AXe/actions/workflows/release.yml)
[![Licence: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)

## Install

```bash
brew install cameroncooke/axe/axe
axe --help
```

For `axe remote` from the menu bar, there is also [AXe for Mac](#axe-for-mac), a menu bar app with `axe` inside.

### AI skill

`axe init` installs the skill bundled with your AXe binary for the AI clients it detects (`--client claude|agents`, `--dest <dir>`, `--force`, `--uninstall`, `--print`). To keep the skill updated as releases ship, install it from this repository's marketplace instead, and keep the CLI on the latest release:

```bash
claude plugin marketplace add cameroncooke/AXe --sparse .claude-plugin agent-plugin && claude plugin install axe@axe
codex plugin marketplace add cameroncooke/AXe --sparse .agents --sparse agent-plugin && codex plugin add axe@axe
```

The plugin is the `agent-plugin` folder: its manifests and the skill in `agent-plugin/skills/axe`. `--sparse` fetches only the marketplace files and that folder, not the rest of the repository.

## Quick start

```bash
axe list-simulators                       # find a booted simulator's UDID
export UDID=<UDID>
axe describe-ui --udid "$UDID"            # accessibility tree as JSON
axe tap --label "Continue" --udid "$UDID"
axe type 'Hello world' --udid "$UDID"
axe screenshot --udid "$UDID" --output screen.png
```

Every command needs an explicit `--udid`; AXe never picks a device for you. Coordinates are logical points in the current orientation, the units `axe displays` reports, not screenshot pixels. Run `axe <command> --help` for every option.

## Output and errors

Without `--output`, commands print text:

- Commands that read or change state print that state in a few lines (`displays`, `settings`, `hinge`, `rotate`, `split-view`, `doctor`, `shutdown`, `clipboard copy`, `wait`).
- Input commands print nothing on success, except `tap`, `slider` and `batch`, which print a `✓ … completed successfully` line.
- `screenshot` and `record-video` print the file path.
- A failure prints `Error: <message>` to stderr and exits nonzero.

Put `--output json` before the command for one `axe.output.command-result` object on stdout:

```
$ axe --output json screenshot --udid "$UDID" --output shot.png
{"command":"screenshot","data":{"result":{"path":"/…/shot.png","pixelHeight":2868,"pixelWidth":1320}},"didError":false,"nextSteps":[],"schema":"axe.output.command-result","schemaVersion":"1"}

$ axe --output json tap --id no-such-element --udid "$UDID"
{"command":"tap","data":{},"didError":true,"error":{"code":"elementNotFound","message":"No accessibility element matched --id 'no-such-element'. …"},"nextSteps":[],"schema":"axe.output.command-result","schemaVersion":"1"}
```

`command` is the full command path, such as `settings status-bar set`. `data.result` is the command's typed result. `error` is present exactly when `didError` is true. Input commands return `{outcome: "completed"}`; media commands return `{path, pixelWidth, pixelHeight, frames?}`. Branch on `error.code`, not on messages or `nextSteps`, whose wording can change. A failure never repeats input. After `screenshot` and `record-video`, `--output` is still the file path; `stream-video` refuses an output format. SIGINT or SIGTERM exits with 128 + the signal.

`--verbose` prints the full receipt (context reads, target checks, cleanup evidence) where AXe owns the input or capture. It only adds detail: the exit status and the error code are the same with and without it.

Simulators and physical devices share one error vocabulary. The codes that matter most:

| Code | Meaning |
|---|---|
| `invalidArguments` | Options or values are wrong, including characters `type` cannot send; nothing was sent |
| `targetNotFound`, `notBooted` | No simulator or device has the UDID, or the simulator is shut down |
| `busy`, `timeout`, `interrupted` | Another AXe command holds the device, a deadline passed, or a signal stopped the command |
| `elementNotFound`, `ambiguousElement`, `elementNotHittable` | A selector matched nothing, several elements, or an element without a usable frame or with something else at its tap point |
| `rejectedBeforeInput`, `inputFailed`, `inputUnavailable` | Input was refused before sending, stopped after some input, or AXe could not reach the input service |
| `cleanupUncertain`, `quarantined` | A touch or key may still be held; input stays blocked until you check the device |
| `screenChanged`, `screensDidNotSettle`, `bootChanged` | The screen or boot changed under the command |
| `captureFailed`, `outputFailed`, `readFailed`, `xcodeUnavailable` | Capture, output file, a state read, or the selected Xcode failed |
| `actionOutcomeUnknown` | A shutdown, clipboard copy or `type --paste` may have happened but could not be confirmed |
| `pastePermissionRequired` | iOS's paste permission sheet is on screen; AXe does not answer it |
| `unsupportedOnDevice`, `settingUnsupported` | The target does not offer this command or setting |
| `unsupportedInDeviceSet` | The command works in the default device set only and `AXE_DEVICE_SET_PATH` selects another |
| `unsupportedDevice` | The simulator has no built-in touch display, as on Apple TV; AXe supports iPhone and iPad simulators |
| `commandFailed` | Anything else |

Feature-specific codes are listed in their sections. JSON Schema (2020-12) files are in [schemas/](schemas/): the [command result envelope](schemas/axe.output.command-result.v1.schema.json), [each command's `data.result`](schemas/axe.output.command-payloads.v1.schema.json) (in `$defs`, keyed by the full command path), and the agent result [version 1](schemas/axe.output.agent-result.v1.schema.json) (`--view full`) and [version 2](schemas/axe.output.agent-result.v2.schema.json). Receipts printed by `--verbose` are not described. Ignore fields you do not know; AXe can add them within a schema version.

## Reading the UI

```bash
axe describe-ui --udid "$UDID"                 # the whole tree as JSON
axe describe-ui --point 200,400 --udid "$UDID" # the element at one point
axe describe-ui --minimal-keys --udid "$UDID"  # fewer fields, faster
axe wait --id LoadingSpinner --state absent --udid "$UDID"   # until the spinner has gone
axe wait --label "Saved" --timeout 5 --udid "$UDID"          # until the label appears
```

`--minimal-keys` reads only each element's label, identifier, value, frame, role, role description, type and enabled state (plus an empty `traits` list), which made a read of the Settings screen about 30 ms faster. For agents, `describe-ui --agent` returns compact rows with refs instead; see [Agent mode](#agent-mode).

`wait` reads the screen until one element is there (`--state present`, the default) or gone (`--state absent`), and sends no input: use it in place of a `sleep` before a screenshot or a read. Name the element with `--id`, `--label` or `--value`, narrowed with `--element-type`, as for `tap`. It reads at once and then every `--poll-interval` seconds (0.25 by default) for up to `--timeout` seconds (10 by default, 30 at most; 0 reads once), so a state that already holds returns on the first read. An element is present when the accessibility tree holds it; it can still be scrolled out of view or under another control. A physical device's tree also marks hidden elements, and one that is hidden, or inside a hidden one, does not count there. A read that comes back without the screen's content, as while an app is starting or for one of two apps side by side, is not taken as the element being gone: `--state absent` goes on waiting, and fails with `treeUnavailable` if the last read was still empty. A physical device reports a tree it cannot read as `treeUnavailable`: the wait reads again, and if that is still the answer when the time runs out, the command fails with that error and the device's own message, whichever state it waited for. `timeout` means the reads worked and the state did not come. One case is not caught: in split view on an iPhone Duo, an app whose tree could not be read is left out of that read altogether, and an element in it then counts as gone, so `--state absent` can succeed too early there. Success prints `--id 'LoadingSpinner' is absent after 1.2 s (5 reads)`; JSON is `{udid, state, elapsedSeconds, reads}`. When the time runs out and the screen could be read, it fails with `timeout`; when the last read could not be, it fails with `treeUnavailable`, as described below. A read is never cut short, so the command can end one read after `--timeout`. It works on simulators and on physical devices, where a read takes over a second. `wait --agent` prints the settled screen as a capture instead; see [Agent mode](#agent-mode).

If a simulator's accessibility connection drops, AXe restarts `testmanagerd` on that simulator and reads once more. That also ends the session of any other XCUITest runner on it, such as Maestro's or WebDriverAgent's, so AXe says on stderr when it has done it. Set `AXE_NO_TESTMANAGERD_RESTART=1` when you share a simulator with one: the read then fails with its own error and the runner is left alone.

## Taps, typing and keys

```bash
axe tap -x 200 -y 400 --udid "$UDID"
axe tap --id SaveButton --element-type Button --udid "$UDID"
axe tap --label "Done" --wait-timeout 5 --udid "$UDID"   # poll until it appears
axe tap --label "Photo" --hold 1 --udid "$UDID"          # long press an element
axe tap --id Map --count 2 --udid "$UDID"                # double tap
axe tap --id Canvas --touches 2 --udid "$UDID"           # two-finger tap
axe type 'Hello' --udid "$UDID"
printf 'line one\nline two' | axe type --stdin --udid "$UDID"
axe type 'Grüße an @alle' --udid "$UDID"                  # typed on the simulator's keyboard layout
axe type '안녕하세요 👋' --paste --udid "$UDID"              # pasted: text no keyboard layout can type
axe key 40 --udid "$UDID"                                 # Return
axe key-sequence --keycodes 42,42 --udid "$UDID"          # two Backspaces
axe key-combo --modifiers 227 --key 4 --udid "$UDID"      # Cmd+A
axe button home --udid "$UDID"
axe touch -x 100 -y 200 --down --up --delay 1.0 --udid "$UDID"   # long press
axe slider --id volume --value 75 --udid "$UDID"
```

`slider` finds a slider by `--id` or `--label` and sets it to `--value`, a percentage of its range; it prints the value the slider then reports. A native slider is set to within 0.07 % of its range, or to the nearest value it can hold when it is too short for that (under about 730 pixels). A slider that reports only a percentage or a number from 0 to 1, as the opacity slider of PencilKit's tool picker does, is dragged along its frame and read back until it is within half a percent; if it cannot be, the command fails and says what the slider reads.

`tap` selectors are `--id`, `--label` or `--value`, optionally narrowed with `--element-type`. A selector tap on a simulator looks up what is at the element's tap point before it sends anything, and taps only when that is the element, one of its own parts or something that holds it, the rule scroll-until uses to decide an element is on screen. When another element is there, such as a navigation bar over content scrolled under it, a popover's dismiss region or another app's alert, or nothing accessible answers there, it sends nothing and fails with `elementNotHittable`, naming what is in the way: scroll the element into view or close what covers it. A physical device looks only when its tree shows another element over the point. `batch` steps reuse one read of the screen and do not look. On a point or an element, `--hold <seconds>` makes a long press, `--count 2` a double tap and `--touches 2` a two-finger tap (two contacts 40 points apart); these three send real touches and need plain input, without `--agent` or `--input-mode selected`. `--tap-style` chooses `automatic` (the default: a touch for switches, a simulator tap otherwise), `simulator` or `physical`. `type` picks its keys from the simulator's own hardware keyboard layout, read from the simulator's keyboard settings, so text arrives as written on German, French, British and other keyboards, including characters that need Option or a dead key (`@` and `é` on German). A character the layout has no key for, such as `日`, fails with `invalidArguments` before anything is typed; on a simulator, `--paste` puts such text in the focused field through the clipboard. It opens the field's edit menu, taps Paste and checks that a text field changed, which takes about 3 s, for 1 to 65,536 bytes. It replaces the clipboard, which can be shared with the Mac. iOS does not ask for permission to paste from that menu, as it does for Cmd+V of text another program copied. AXe never answers a permission sheet: if one is on screen it stops with `pastePermissionRequired`. `--paste` takes no `--agent`, `--layout` or selected-screen options and is not a `batch` step. `--layout <name>` names a layout the runtime ships (`German`, `French`, `Dvorak`); `--layout us` sends US key positions whatever the simulator is set to, which is what `type` always did before. An app keeps the layout it first typed with: after changing the simulator's keyboards, relaunch the app or pass `--layout`. With a keyboard that has no Latin letters, such as Russian, iOS types US positions in fields that take only ASCII (email, URL, password), so text only the US table can type is sent that way; pass `--layout us` for other text in those fields. A physical device decodes keys with its own layout too, but it does not report which keyboard is in use, so `--layout auto` is refused there: AXe sends US key positions unless you name the device's layout, for example `--layout British` on a UK iPhone, using the layout data of the installed simulator runtime closest to the device's iOS version. Keys take HID usage codes. Buttons are `home`, `lock`, `side-button`, `siri` and `apple-pay`.

## Swipes, gestures and drawing

```bash
axe swipe --start-x 200 --start-y 600 --end-x 200 --end-y 300 --udid "$UDID"
axe gesture scroll-up --udid "$UDID"
axe gesture scroll-down --distance 0.6 --udid "$UDID"               # 60% of the screen height
axe gesture scroll-up --until-label "Privacy" --udid "$UDID"        # scroll until it is on screen
axe gesture scroll-left --inside-id Toolbar --until-label "Share" --udid "$UDID"   # inside one strip
axe gesture swipe-from-top-right-corner --udid "$UDID"              # Control Centre
axe drag --start-x 200 --start-y 300 --end-x 200 --end-y 500 --hold 0.6 --udid "$UDID"  # reorder a row
axe gesture pinch --scale 2 --udid "$UDID"                          # zoom in at the screen centre
axe gesture pinch -x 200 -y 400 --radius 60 --scale 0.5 --udid "$UDID"  # zoom out
axe gesture rotate -x 200 -y 400 --radius 80 --degrees 90 --udid "$UDID"
axe draw 100,400 300,400 --udid "$UDID"                             # a line
axe draw 200,300 300,480 100,480 --close --duration 1.5 --udid "$UDID"  # a triangle
```

Presets are `scroll-up|down|left|right`, `swipe-from-left|right|top|bottom-edge` (`--edge-inset` moves the start of an edge swipe) and `swipe-from-top-right-corner`, which opens Control Centre. `swipe-from-bottom-edge` is the home gesture: it starts on the edge itself and sends the app home, on a physical device and on a simulator with the DTUHID touch service (iOS 27). A scroll preset moves 200 points, or `--distance` as a fraction of the screen's height or width (0.05 to 0.95). With `--until-id` or `--until-label` a scroll preset, or a `swipe` between your own points, reads the screen, scrolls and reads again until that element is on screen, at most `--max-swipes` times (default 10, up to 50). An element counts as on screen when a lookup at its centre finds it, so one that sits past the edge of a strip or under another control does not. Each of these scrolls slows to a stop before the finger lifts, so the content moves the length of the scroll and no further; a plain scroll flicks it about as far again. It sends no input when the element is already there, and fails with `elementNotFound` when the limit is reached or as soon as a scroll moves nothing, which means the content is at its end. `--inside-id` or `--inside-label` lays a scroll preset out inside that element instead of the screen, for a list or strip that is only part of the screen (simulators). `drag --hold <seconds>` rests the finger on the start before it moves: about 0.6 starts a list reorder or lifts an icon. Presets act on the screen's size in points in the current orientation; `--screen-width` and `--screen-height` override it. Two routes do not measure the screen and assume 390×844 unless you pass both: a simulator without the DTUHID touch service, and a `gesture` step in a batch on a simulator other than the iPhone Duo. Coordinate gestures are `pinch`, `double-tap`, `rotate`, `two-finger-tap`, `two-finger-hold` and `two-finger-swipe`; they need no mode flag. `pinch` without `-x/-y` uses the centre of the active screen, and without `--radius` starts a quarter of the screen's shorter side from it, or closer so that the wider end stays 16 points inside the screen; `--scale` above 1 zooms in. On a simulator without the DTUHID touch service (Xcode 26), coordinate gestures send through the plain commands' Indigo input instead.

`draw` moves one finger down at the first of 2 to 1,000 `x,y` points, in straight lines through the rest, and up at the last; `--close` returns to the first point. The stroke takes `--duration` seconds (default 1, at most 30). A point outside the active screen fails with `invalidArguments` before input. `drag` is the two-point case with explicit move events.

None of these commands proves that the app recognised the gesture; read the screen afterwards.

## Batches

```bash
axe batch --udid "$UDID" --step "tap --id BackButton" --step "type 'hello'"
axe batch --udid "$UDID" --file steps.txt         # one step per line
```

Steps are `tap`, `swipe`, `gesture`, `draw`, `touch`, `type`, `button`, `key`, `key-sequence` and `key-combo`, plus `sleep <seconds>`. They run in order, back to back, in one input session: add a `sleep` step where the app needs time to catch up. A failure stops later steps, and earlier steps are not undone. On a simulator, `--continue-on-error` runs the remaining steps after a failed one; on the iPhone Duo it still stops after a context change or input failure. Success prints `✓ Batch completed successfully (N steps)`. Agent batches (`batch --agent`) take JSON instead; see the [batch reference](agent-plugin/skills/axe/references/batch-reference.md).

## Serve: one process for many commands

Every `axe` command starts a process, loads the simulator frameworks and finds the simulator before it does any work. A test harness that sends hundreds of commands can keep one process open instead:

```bash
axe serve --udid "$UDID"
```

Write one command per line to its standard input, as you would type it after `axe` but without `--udid`. Each command gets one line on standard output: the JSON that `axe --output json <command>` prints, in order. serve prints a ready line first and exits when its standard input closes; logs go to standard error.

```text
describe-ui --minimal-keys
tap --label General
ping
```

Commands are `describe-ui`, `displays`, `screenshot`, `tap`, `swipe`, `drag`, `draw`, `type`, `button`, `key`, `key-sequence`, `key-combo`, `touch`, `gesture`, `slider`, `rotate` and `hinge`; `ping` answers without touching the simulator. A failed or refused line gets its error reply and serve carries on. Each command takes the same route as the one-off command, so taps still go through the shared input broker, and other `axe` commands can use the simulator while serve runs. While serve waits for its next line it keeps a running broker from shutting down, so a tap after a long pause is as quick as any other. On an iPhone 17 Pro simulator with Settings open, reading the screen and then tapping took about 176 ms through serve, or 146 ms with `describe-ui --minimal-keys`, against about 290 ms with one-off commands.

## Screenshots and video

```bash
axe screenshot --udid "$UDID" --output screen.png
axe record-video --udid "$UDID" --fps 15 --output recording.mp4      # Ctrl+C to stop
axe stream-video --udid "$UDID" --fps 10 --format mjpeg > stream.mjpeg
axe stream-video --udid "$UDID" --fps 30 --format ffmpeg | \
  ffmpeg -f image2pipe -framerate 30 -i - -c:v libx264 -preset ultrafast output.mp4
```

`stream-video` formats are `mjpeg` (multipart JPEG), `raw` (4-byte big-endian length, then a JPEG), `ffmpeg` (concatenated JPEGs) and `bgra` (packed pixels; a selected-screen stream prints its width and height on stderr, the ordinary simulator stream does not, so pass `--screen-id` and `--screen-uuid` when you need them). On a physical device `--format h264` streams native H.264 Annex B. Stream bytes go to stdout and diagnostics to stderr; keep them separate. `--fps` is an upper limit. A plain `record-video` of an iPhone Duo simulator records the lit screen, upright, from that screen's own surface: it follows a fold or a turn within a quarter of a second into one fixed-size movie, reached 25 frames a second at `--fps 30`, and holds no input lock, so other commands work while it records. On any simulator, `record-video --follow-active-display` follows the active screen through folds and rotations into one fixed-size movie, measuring the simulator around every frame under the input lock (about 1.5 frames a second on a Duo, and input sent meanwhile is mostly refused as busy), and `--screen-id` with `--screen-uuid` captures one screen and fails if it stops being active; see the [recording reference](agent-plugin/skills/axe/references/recording-reference.md).

## Mirror: a simulator on your iPhone or iPad

`axe remote` serves this Mac's simulators and builds to the free [AXe Mirror app](https://apps.apple.com/app/id6836545597) on iPhone and iPad. The app shows the simulator's screen live and sends your touches back to it. The app is open source: you can [build it yourself](AXeMirror/README.md#build-it-yourself-for-your-iphone-or-ipad) from this repository without the App Store.

```bash
axe remote pair                      # show a one-time code and QR code for the app to scan or type
axe remote                           # host; choose, boot or create the simulator in the app
axe remote mirror --udid "$UDID"     # host this booted simulator only; Ctrl+C to stop
axe remote devices                   # list the paired devices
axe remote unpair "Ada's iPhone"     # remove one by name or ID
```

`remote pair` prints a ten-character code (`XXXXX-XXXXX`) and the same code as a QR code in the terminal, then waits for the app to use it. The code works once and for ten minutes, and the host does not have to be running. `--name` sets the name the app shows for this Mac (the Mac's own name by default), and `--json` prints JSON lines instead of the QR code: one with the code, one when a viewer has paired. Only paired viewers can connect; any other is refused before any video or touch is exchanged. `remote devices` lists them by name, date paired and ID (`--json` for JSON, which also gives each one's `app`: the product, version and features its app said it has, absent for an AXe Mirror older than 1.3), and `remote unpair` removes one by its name, its ID or the first six or more characters of its ID. iOS tells an app only that its device is called "iPhone" or "iPad", so a second device with a name already on the list is listed as "iPhone 2". Unpairing takes effect at once: a running host closes the session that viewer has open within a second and prints `unpaired` (`viewer`). The app looks for the Mac on every relay it could be on, so pairing does not depend on both sides picking the same one; a Mac on a relay named with `--relay-url` puts it in the QR code, and the code typed by hand will not find that Mac.

A host also announces itself on the local network, so that a device on it can list the Macs to pair with. Choosing one in the app asks that Mac for a code and pairs nothing: with AXe for Mac open, its pairing window comes up with a code to type; a Mac that runs `axe` alone has nowhere to show one, so the host prints who asked and the app says to run `axe remote pair` there. The host prints `pairRequest` (`name`) each time, and answers one device at most every five seconds. Only the Mac's name is announced (Bonjour service `_axe-remote._tcp`). `--no-nearby` announces nothing, and a `--demo` host or one that serves a single `--udid` never does. macOS and iOS each ask once before an app may look at the local network; the list stays empty until that is allowed.

`axe remote` opens no simulator at first. The app opens the Mac on a menu, Simulators and Apps, and says whether it reaches the Mac directly or through a relay. Simulators lists this Mac's iPhone and iPad simulators, running ones first. The app is sent the list when it connects and after anything it changes itself; pull the list down to read it again, for a simulator booted, shut down or made on the Mac since. Tap one to open it; one that is shut down is booted first, which takes a few seconds, or about a minute for a simulator that has never run. "New simulator" creates one from a name, a device and an installed iOS version, then boots and opens it. The host prints the UDID of each simulator it creates or opens, and the app shows it and copies it with one tap, so you can paste it into an agent or a command: "use this simulator". Info, beside that button, says what the simulator on screen is: its name, its device, its iOS version with the build, its screen size and its ID, and how the Mac is reached. Close goes back to the list and asks whether to leave the simulator running or shut it down; the list's Close leaves the Mac. When the simulator on screen stops answering (its screens, its touches, a fold, or a process started in it), the host prints `unresponsive` (`udid`, `reason`) and the app says so with a Restart button, which shuts the simulator down, by force if it will not stop, then boots and opens it again; `responsive` follows when it answers again. Restart is also in each running simulator's menu in the list. The host never restarts a simulator by itself: that closes the apps in it, and an agent may be using it. The host also watches the Mac's own load: after ten seconds of overload it prints `macBusy` (`load`, `cpu`) and the app says that the simulator may lag, or, if it has stopped answering too, that it is slow to answer and may catch up; `macNotBusy` follows ten quiet seconds later. Each simulator in the list has a menu that shuts it down or deletes it; deleting asks first, and removes the simulator and everything in it from the Mac. A simulator left running stays booted when the viewer leaves and when the host stops. Anyone you paired can do all of this, deleting included, so start the host with `--udid` when a viewer should see one simulator and no more.

AXe also gets a build of your app onto the device in your hand. It builds or takes a signed IPA, checks it, and offers it in the AXe Mirror app with an Install button:

```bash
axe remote build --project App.xcodeproj --scheme App --notes "Fixes the login screen"   # archive, export for Ad Hoc, publish
axe remote publish App.ipa --notes "Fixes the login screen"                             # an IPA you already have
axe remote build --project App.xcodeproj --scheme App --group "Downloads" --group-description "Resumable downloads"   # one line of work's builds, listed together
axe remote builds                                                                       # what is on offer; --remove, --keep, --notes, --group and --clean manage it
```

`build` archives the scheme with xcodebuild and exports it for Ad Hoc (Release Testing) distribution with the project's own signing (`--team-id`, `--configuration`, `--export-options`). With automatic signing Xcode uses the team's Ad Hoc profile for the app, which holds the devices registered with the developer account when the profile was made; `--allow-provisioning-updates` lets Xcode make it again, which is how a device registered since gets in. The Xcode archive and the logs, some hundreds of megabytes, are removed once the build is published; `--keep-archive` keeps them, for the debug symbols, and prints where; they stay until `axe remote builds --clean` removes them. A build that fails keeps them to be read, and the next build removes any older than three days. A build that is still running is never removed, by either. Every IPA is checked before it is offered: it must be a device app signed for Ad Hoc distribution, with profiles that have not expired and that match its bundle ID, team and signing certificate, and with `--device <udid>` that device must be in the profile. An IPA that iOS would refuse is refused here, with the reason. The result says how many devices the build is signed for and, by name, which of the devices this Mac knows it will and will not install on (`devices_covered` and `devices_not_covered` with `--json`, which prints the build as one object). An app cannot read its own device identifier, so the AXe Mirror app cannot say whether the device it is on is one of them: a build that is not signed for it is refused by iOS when it is installed.

A running `axe remote` host offers the builds in the store to its viewers. The app lists them on the Mac's menu when Apps is tapped. With builds of one app, the list is that app's builds, newest first. With builds of several, it has one row for each app however many builds it has: tap an app for its builds, or hold it down to install its latest build. A build opens on a screen of its own with Install, its notes in full and its details. A line at the foot of the screen says so when a build is published while you are connected, or when the Mac has a newer build of AXe Mirror itself. `--notes` is the build's release notes: the list shows the start of them and the build's own screen all of them, up to 4,000 characters. `--group <name>` publishes the build in a group: the builds of one feature, branch or agent, when several lines of work are building the same app at once. The app lists an app's builds under their groups, each with its name, what it is about (`--group-description`, a line) and its builds newest first, the groups in the order of their newest build, and the builds published in no group under Other builds. Each group shows its newest three builds, and a row under them opens all of the group's builds on a screen of their own, so a line of work that publishes often does not push the others off the screen. A menu over the groups orders them by name instead, which keeps each group in its place as builds arrive; the app remembers the choice. An app with no build in a group has the one list it always had. A group is made by publishing into it and is gone when its last build is: there is nothing else to create or remove. Its name is one line of up to 40 characters, and the same name spelt another way is another group. An AXe Mirror app from before groups shows the same builds as one list by time. Pairing is all a build needs to reach the device: there is no other network, VPN or server in the way. An app cannot install another app: iOS downloads a build itself, only over HTTPS, and only from a name whose certificate the device trusts. So the build goes to the app over the paired connection, direct when it can be and through the relay when not, and the app serves it to iOS from the device itself, under a real name that resolves to 127.0.0.1 (iOS does not connect to `localhost` or `127.0.0.1` for this; measured on iOS 27.3). The host makes the certificate for that with the system's openssl, throws away the key that signed it, and sends it to the app. The authority you are asked to trust can vouch only for those three names: its certificate carries name constraints, the app checks them before it offers it, and iOS refuses anything else signed by it, so trusting it gives nobody a way to pass for another site. It can be removed in Settings › General › VPN & Device Management. The first time you tap Install, the app opens a setup for it: it opens the certificate in Safari and says where in Settings to install it and to switch it on (General › About › Certificate Trust Settings), once for each Mac. It checks by itself when you come back and offers the build you asked for; after that, Install is one tap. A short video of the taps plays on that screen and goes on playing in Picture in Picture while you are in Safari and Settings, so you can follow it there. The names are `local.axe-cli.com`, `localtest.me` and `lvh.me`; a network that refuses to resolve a public name to 127.0.0.1 cannot install builds this way, and the setup screen says so when that is what is wrong. A download that loses its connection carries on from where it stopped once the Mac is back, and one that fails keeps what had arrived for Try Again. While a build is coming the app shows how much has arrived, of how much, and the speed, with Cancel, which removes what had arrived. Before it fetches anything the app checks the device's storage: a build that cannot fit is refused with what it needs, and a download over 250 MB, or an install that would leave under 1 GB free, is asked about first. The app knows what a build takes once installed because the Mac measures it when the build is published (`installed_size_bytes` with `--json`).

Each build can also have a web page, to install from Safari when the app is not there to install from: a first install, or a copy of the app that iOS will not replace. `axe remote --web` serves the pages on the Mac itself, at `http://127.0.0.1:48174/` (`--web-port` changes the port): a list of the builds, and a page for each with its notes, its details and an Install button. iOS installs an app only from an HTTPS address whose certificate it trusts, so the pages are not reachable from a device as they are. Put whatever makes your Mac reachable from the device in front of that port, such as the HTTPS proxy of a private network both are on, and give AXe the address it has there:

```bash
axe remote --web-url https://my-mac.example.net:8443    # serve the builds' pages, reached at this address
axe remote builds --json                                # each build's page_url, and web_url for the list
```

`--web-url` (or `AXE_MIRROR_WEB_URL`) turns `--web` on. AXe does not set up the proxy and does not know which one it is. Without `--web-url` the pages use the address the proxy reports of each request (`X-Forwarded-Proto` and `X-Forwarded-Host`, or `Host`). While a host is serving the pages, `axe remote build` and `axe remote publish` print the new build's page (`page_url` with `--json`), and `axe remote builds --json` gives every build's `page_url` and the list's `web_url`. The host prints a `web` event when it starts (`port`, `local`, and `url` when it was given one). The pages are served only while the host runs, and anyone who can reach the address can install the builds their device is signed for. The list of builds in the app works as before, with or without the pages.

The host prints `buildsChanged` (`count`, `newest`) when the builds change while a viewer is connected, and `installRequested` (`bundleID`, `name`, `version`, `build`) when a build has reached the device and been handed to iOS; it cannot tell whether iOS then installed it. `buildPassedOn` (the same fields, and `to`) is printed when someone using AXe for Mac sends a build to the iPhones and iPads connected to this Mac: `to` names the devices that were offered it, and is empty when none was connected. Builds are kept in `~/Library/Application Support/AXe/mirror/builds`; `--builds <folder>` or `AXE_MIRROR_BUILDS` uses another store, and `--no-builds` offers none. `axe remote builds` manages the store: `--remove <id>` removes a build by its ID or the start of it, and can be repeated; `--keep <n>` keeps the newest n of each app and removes the rest, counting each of an app's groups, and its builds in no group, on their own; `--notes <id> "<text>"` replaces a build's notes; `--group <id> "<name>" ["<description>"]` puts a build in a group, and with an empty name takes it out; `--clean` removes any archives and logs left behind, kept ones included; `--json` prints the builds, what was removed, and how much is left behind. Removing a build stops it being offered. It does not take it off a device that has installed it: nothing can, and it stops working there only when its signing profile expires. A build's app is never changed once published.

```text
{"event":"ready","relay":"<relay URL>"}
{"event":"viewerConnected"}
{"event":"simulatorCreated","model":"iPhone 18 Pro","name":"Checkout test","os":"iOS 27.2","udid":"<UDID>"}
{"event":"simulatorSelected","name":"Checkout test","udid":"<UDID>"}
{"event":"streaming","height":"2296","width":"1056"}
{"event":"simulatorReleased","udid":"<UDID>"}
{"event":"simulatorShutDown","name":"Checkout test","udid":"<UDID>"}
{"event":"simulatorDeleted","name":"Checkout test","udid":"<UDID>"}
```

`simulatorSelected` is printed when the simulator is booted and about to be streamed, and `simulatorReleased` when the viewer goes back to the list. `simulatorShutDown` and `simulatorDeleted` are printed when the viewer has had the host do that, and `simulatorRestarting` when it has asked for a restart, before the simulator is booted and selected again. `simulatorServiceRestarted` is printed when the viewer has had the host restart the Mac's simulator service (`CoreSimulatorService`), which the app offers, and asks about first, only for a simulator that a restart of its own did not bring back: every simulator on the Mac shuts down with the service, and the one the viewer had is booted and selected again. A viewer that only lost its connection carries on with the simulator it had. An app older than 1.2 cannot show the list: the host prints a `warning` with code `viewerTooOld`, and that viewer needs the app updated or a host started with `--udid`.

Any number of paired viewers can be connected at once, and none takes another's place. Each has its own session: its own simulator, its own picture and its own builds. An event that comes from a viewer also carries `viewer`, its ID as `axe remote devices` lists it, and `viewerName`, so the lines of two viewers can be told apart. Two viewers may open the same simulator, and all viewers of a `--udid` host have the one: each gets its picture and the touches of all of them reach it, and a viewer that shuts it down, deletes it or restarts it does so for the others too: they are told which, and sent back to the list.

`axe remote mirror --udid <UDID>` hosts that one simulator, which must be booted, and the app opens it at once.

An iPhone Duo simulator is streamed from whichever of its two screens is lit, the outer one closed and the inner one open, and touches go to that screen. The app shows it flat, as any simulator, and says how it is folded. Fold turns the live picture into a 3D Duo that you fold by dragging its halves, from any iPhone or iPad: it opens like a book held in both hands, and closed it shows its outer screen. While you fold, touches move the Duo, not the simulator, and the simulator's hinge follows your finger. When you let go the host holds the simulator the way the Duo is shown, upright whenever it is closed (event `folded`; a fold whose hinge has not arrived within three seconds prints a `warning` with code `foldFailed`), and a second and a half later the picture is flat again. A fold takes about a third of a second. iOS lights the screen it lights at that angle, and the picture follows; shut, the host makes sure it is the outer screen, opening the hinge to 8 degrees and shutting it again if iOS has left the inner one lit, as it often does after the simulator has stood half open on the home screen. It does that too for a simulator it finds shut with its inner screen lit while a viewer is watching, which is the one time the host moves a hinge unasked.

The picture follows the simulator's screen: turned to landscape, by the app's Rotate button, by Simulator.app or by the app in front, it is streamed upright and wide, and touches still land where they are shown. The app can turn the simulator a quarter turn left or right, and turns an iPad simulator to fit the room it has for the picture (landscape when the room is wide), unless Fit to Screen is turned off or the simulator has been turned by hand. Either way the host streams the screen as HEVC video at up to 60 frames a second, with a bitrate that adapts to the link, to one viewer at a time. It replays the viewer's touches, with one or two fingers, and its Home, app switcher and Lock buttons. It prints one JSON line per event on standard output and its logs on standard error; with `--udid`:

```text
{"event":"relays","relays":"https://eu1.relay.axe-cli.com","source":"published list"}
{"event":"endpoint","hostID":"<host ID>"}
{"event":"ready","relay":"<relay URL>","udid":"<UDID>"}
{"event":"viewerConnected"}
{"event":"streaming","height":"2296","width":"1056"}
{"event":"path","kind":"direct"}
{"event":"viewerDisconnected"}
{"event":"stopped"}
```

`path` has `kind` `direct` or `relay`. `rotated` (`udid`, `orientation`: `portrait`, `landscapeLeft`, `landscapeRight` or `portraitUpsideDown`) is printed when the simulator's screen turns, whoever turned it; touch coordinates change with it. On an iPhone Duo, `screenChanged` (`udid`, `screen`: `outer` or `inner`) is printed when the other screen lights, and `folded` (`udid`, `posture`: `closed`, `tabletop`, `book`, `open`, or `angle` for a hinge angle chosen by hand) when a fold the viewer asked for is done; one that fails prints a `warning` with code `foldFailed`. The other events are `refused` (`viewer`, `reason`), when a viewer that is not paired tries to connect, `unpaired` (`viewer`), when a connected viewer was removed with `remote unpair` and its session closed, `warning` (`code`, `message`) and `error` (`message`). A host that cannot listen for viewers prints `error` and stops with a failing status; one that has reached no relay after 20 seconds prints a `warning` with code `relayUnreachable` and keeps trying. Every value is a string. Ctrl+C, SIGTERM or closing its terminal (SIGHUP) stops the host, and the viewer is told at once.

Connections are encrypted from end to end (QUIC, through the [iroh](https://github.com/n0-computer/iroh) library), and a relay cannot read the video or the touches. Which way the two devices connect depends on where they are:

- **On the same Wi-Fi or network:** directly, over that network. The video and touches stay on it.
- **On different networks** (the phone on mobile data or another Wi-Fi): a relay introduces the two, and they then try to reach each other directly across the internet. Through most home routers that works, and the video and touches then go straight between the two with nothing passing through the relay. No port forwarding or VPN is needed.
- **When a direct route cannot be made** (some mobile carriers and office networks do not allow one): everything goes through the relay. It still works, a little slower.

So away from home the relay is always used to start the connection, and only sometimes to carry it. The app says which it is, Direct or Relay, on the Mac's menu, and `axe remote` prints it as `path`.

AXe reads its relay list from the DNS TXT record `_relays.axe-cli.com` and falls back to a built-in list. iroh's public relays are a last resort, for when none of AXe's answers. `--relay-url <URL>`, on `remote`, `remote mirror` and `remote pair`, uses that relay and no other; an address that is not one is refused.

If the stream is slow and the app shows Relay while both devices are on the same network, macOS is probably keeping `axe` off the local network. `axe remote` checks at start: it prints a warning, with the event `warning` and code `localNetworkBlocked`, and when a viewer on the same network connects, the host moves to the relay alone for it, which is slower than a direct connection but steady. That viewer reconnects by itself, once, after a few seconds. Viewers on other networks still connect directly. The host asks macOS again whenever a viewer on the same network arrives, so it returns to direct connections by itself once it is allowed. Allow the app you run `axe` from in System Settings > Privacy & Security > Local Network. Apple's Terminal and SSH sessions are always allowed; other terminal apps and launch agents need the permission.

```bash
axe remote mirror --udid "$UDID" --demo --demo-app com.example.MyApp
```

`--demo` runs a public demo host: any viewer may connect without pairing, one at a time, for three minutes when someone else is waiting. It keeps the viewer inside one app: the hardware buttons are off, touches that start at the top or bottom edge of the screen are dropped, and the bitrate is capped. `--demo-app` names that app, and `--demo` is refused without it. It is started afresh for each visitor, and while one is connected the host checks four times a second which app is in front: if it is another, the visitor's touches are dropped and the app is brought back. The app is started with the arguments `--launch-arg demo=1`, so that it can hide whatever leads out of it; a text field does, because its menu offers Search Web and Share. If the app cannot be started, the host reports an `error` event and stops. A demo host has its own key, so it never opens this Mac's paired host.

`axe remote` needs an Apple silicon Mac with macOS 14.5 or later. The Mirror host shares simulators and builds. Access to an [Xcode-paired physical device](#developer-vpn-for-a-remote-device) uses a separate, optional service. The host key and the list of paired viewers are in `~/Library/Application Support/AXe/mirror/` (`host.key`, `viewers.json`), readable by you only. The commands were `axe mirror …` before AXe 2.2 (`axe mirror viewers` for `axe remote devices`), and still run under that name. The app's source is in [AXeMirror/](AXeMirror/README.md).

`axe`, AXe Mirror and AXe for Mac are released apart, so any of them can meet an older or a newer one. Each tells the other its version and what it can do when they pair, and again each time they connect, so a feature one side lacks is said the same way everywhere, with what it requires and what that side runs: "Developer VPN requires AXe 2.4 or later. Studio runs AXe 2.3.0. Update AXe on that Mac." A Mac's screen in the app leaves out a section that Mac cannot offer. An `axe` before 2.4 and an AXe Mirror before 1.3 say nothing, and are treated as having none of the features added since; everything they had keeps working. A pairing made before either side asked says nothing as well, whatever each runs now, so it is not called old. Nothing needs pairing again for a new feature: what the Developer VPN needs from each side goes with the same exchange, so a device paired long ago has it the next time it connects.

To run the default host in the background, use `axe remote service start server`. `axe remote status` shows it (`--json` for a script, `--watch` to follow it as it changes) and `axe remote service stop server` stops it. A service that stops by itself is started again (after two seconds the first time, then more slowly, at least once a minute) until it is stopped; `--no-restart` turns that off. A host that reads `external` was started in a terminal, and is stopped there. `service start server --no-nearby` starts it without announcing the Mac, and the status has `pairRequest` (`name`, `at`) for the last device nearby that asked for a code. When no valid Xcode is selected, the status also has `xcodeSelected: false`, and neither service can start until one is.

### AXe for Mac

AXe for Mac is a menu bar app for the same two services: a switch each for AXe Server (this host) and the Wireless Bridge, what each is doing, who is connected, and pairing with a QR code. It starts them again if they stop, picks them up if they are already running, and can open with your Mac. It uses the Xcode selected with `xcode-select`, as `axe` does; when none is validly selected the menu and the welcome say so, with a button that opens Terminal to select one. Download [AXe.dmg](https://github.com/cameroncooke/AXe/releases/latest/download/AXe.dmg), drag it to Applications and open it.

The app has its own copy of `axe` inside, the one it was released with, and the Wireless Bridge beside it, so it needs nothing else installed, and it updates itself along with both. It has a version of its own, starting at 1.0; About shows the `axe` inside. Every AXe release ships both: use the app, the command line, or the two together, since they run the same services and see the same paired devices. The app also shows the simulators of another Mac. Choose Connect to Another Mac, pick it from the Macs found nearby or type its code, and it is listed in the menu under Other Macs; that Mac needs only AXe Server running, from the app or from `axe remote`, so a Mac with no screen does. Each Mac opens in one window, laid out as Xcode's Device Hub is: its simulators and the apps it has builds of in a sidebar, the one you pick in the middle, and an inspector beside it. A running simulator opens when you pick it and one that is shut down has a Start button; the sidebar lists the running ones and the few used most recently, with the rest behind Show More, and its search finds any of them. On the picture a click is a tap, a drag a swipe, Option with a drag two fingers that mirror each other about the middle of the picture, the scroll wheel or a two-finger scroll on the trackpad a finger that drags the page, and what you type on the Mac's keyboard is typed on the simulator once you have clicked it; the toolbar's keyboard button keeps the keys with the Mac instead. The toolbar also has Home, the app switcher and Lock, rotation, zoom, and Pop Out, which makes the window the simulator alone, the size of its picture, with Home, a menu and Pop In in its title bar; Settings can keep that window in front of others. An iPhone Duo folds in 3D by dragging a half, pinching on the trackpad or the Closed, Half open and Open buttons. The inspector says what the simulator is and copies its ID, restarts it or shuts it down, and shows how the Mac is reached.

Pick an app in the sidebar for its builds, in a table. Builds published in groups are under their group, a row that opens: the group with the newest build starts open, and a group lists its eight newest builds with the older ones behind one row. An app whose builds are all in one group, or in none, is listed without group rows, and the group is described in the inspector. The inspector shows the build picked: what is new, its sizes, what it needs and its ID. A Mac cannot install an iOS build, so in place of Install there is Send to iPhone, which offers the build in AXe Mirror on every iPhone and iPad connected to that Mac at that moment, as a build published just now is offered (the host prints `buildPassedOn`, with `to`), and says which devices were offered it. It needs AXe Mirror 1.3 or later. When that Mac serves its builds as web pages at an HTTPS address (`--web-url`), Install Code shows the build's page as a code to scan with a phone's camera.

Settings > Signing keeps the key a cloud agent signs your builds with, lists the Macs that may have it, and makes a payload to hand over by hand ([Signing on a Mac with none of your certificates](#signing-on-a-mac-with-none-of-your-certificates)). Settings > Advanced can point the app at another `axe`, and can put the one inside on your `PATH`. It needs an Apple silicon Mac with macOS 14.5 or later. The source is in [AXeRemote/](AXeRemote/README.md).

## Displays, hinge and rotation

```
$ axe displays --udid "$UDID"
iPhone 18 Pro Max  C096259C-C8FB-42E8-B2E5-8BBE4F8C5AE8

Active  main   440×956 pt @3x  portrait
        id 1   C5182A5C-ECD6-48EE-A5A9-2D7707ED1542
```

`displays` waits for a fold or rotation to finish, then shows each screen's role (`main` on a one-screen device, `outer` or `inner` on the iPhone Duo), size in points, scale and orientation, which one is active, and the Duo's hinge angle. JSON is `{udid, name, hinge?, activeScreen, otherScreens}`. It fails with `displayUnavailable` while the simulator has not reported a consistent set of screens, as in the first seconds after boot, and with `screensDidNotSettle` if they keep changing; read again. Pass the active screen's `id` and `uuid` as `--screen-id` and `--screen-uuid` when a command must refuse to act on any other screen.

On the iPhone Duo:

```bash
axe hinge read --udid "$UDID"
axe hinge set tabletop --udid "$UDID"     # 0...180, or closed, tabletop, open
axe rotate left --udid "$UDID"
```

`hinge read` returns `{udid, hinge: {degrees, mechanicalDegrees, posture}}`: `degrees` is the angle iOS senses, `mechanicalDegrees` the angle `hinge set` drives, and `posture` is `closed`, `partiallyOpen` or `open`. `hinge set` sends one request, waits up to 8 seconds for the screens to settle (`--no-wait` skips this) and returns `{udid, previousDegrees, hinge, activeScreen?}`. `rotate left|right` works on the Duo, on ordinary iPhone and iPad simulators and on physical devices, and returns `{udid, direction, previousRotation?, activeScreen?}`; it is not the two-finger `gesture rotate`. On an ordinary simulator it sends the device orientation, as Simulator's Rotate menu does, and waits for the screen to follow: an iPhone skips upside-down portrait, and an app that does not take the orientation fails with `rotationUnconfirmed`. Read the UI again after any of them. Failures: `noHinge` (one-screen simulator), `bootChanged`, `hingeUnavailable`, `screensDidNotSettle`, `rotationFailed`, plus the common codes. Duo-specific input, selected-screen input and capture are in the [device reference](agent-plugin/skills/axe/references/device-reference.md).

### Split view

In landscape the iPhone Duo's inner screen can show two apps side by side.

```bash
axe split-view left --udid "$UDID"                    # snap the app on screen to the left half
xcrun simctl launch "$UDID" com.apple.reminders       # the next app opened takes the other half
axe split-view status --udid "$UDID"                  # Split view: Settings | Reminders
axe split-view swap --udid "$UDID"                    # Split view: Reminders | Settings
axe split-view pin --udid "$UDID"                     # the two now leave and come back together
axe split-view home right --udid "$UDID"              # that half goes back to the home screen
axe split-view full left --udid "$UDID"               # the left app has the whole screen again
```

`left` and `right` make the home gesture and carry it to that side, so they need one app on the whole screen; they fail with `splitViewNotEntered` if it did not snap and `splitViewUnavailable` if the screen is already split. Everything else uses the actions iOS gives its own split-view divider: `swap`, `full left|right`, `home left|right`, and `pin` and `unpin` (iOS's name for joining the two apps, done by hand by holding the bar between them). With the home screen in one half iOS ignores those actions, so `swap`, `full` and `home` make the gesture a person would, and `pin` is refused. They fail with `splitViewUnavailable` when the screen is not split or the half has no app, `splitViewActionFailed` when the divider refuses, and `splitViewUnconfirmed` when the screen did not show the result in time. Each command waits for the result and prints it: `Split view: Settings | Reminders (pinned)`, `Split view: home screen | Settings` or `No split view`; JSON is `{split, pinned, left?, right?}`. It works on the Duo simulator, where a command takes from 0.2 s to 4 s for the gestures, and on a physical Duo, where it takes 2 to 7 seconds.

While the screen is split, `describe-ui` lists both apps as two applications, the left one first, with every position as it is on screen, and `describe-ui --point` and `tap --id`, `--label` and `--value` work in either half. An ID or label that both apps use is ambiguous, as within one app.

Agent mode keeps to one app at a time, in either half, on the simulator and on a physical Duo (where a half that shows the home screen is named but its icons cannot be captured). A capture with no `--expected-pid` holds the frontmost app, which is the left half's, or the right half's when the left shows the home screen. While the screen is split its `capture.splitView` names both halves: `{"left": {"pid": 57759, "name": "AxePlayground"}, "right": {"pid": 57789, "name": "Settings"}}`, with `"home": true` and SpringBoard's PID for a half that shows the home screen. `describe-ui --agent --expected-pid <PID>` captures the other half, and every ref from that capture acts there: `tap`, `type`, `swipe`, `drag`, `touch`, `key`, `key-sequence`, `key-combo`, `gesture double-tap` and `pinch`, `slider`, `tap --semantic-press` and `batch`, checked 21 of 21 in each half, pinned and not, on the Duo simulator and on a physical Duo. A selector tap (`--id`, `--label` or `--value`) with `--expected-pid` works the same way. On the simulator, capturing the home screen's half by SpringBoard's PID gives its icons as refs, so an agent can choose the app for that half.

Every plain input command works in either half, pinned or not: `tap`, `touch`, `swipe`, `drag`, `draw`, `type`, `key`, `key-sequence`, `key-combo`, `slider` and the coordinate gestures, checked 23 of 23 in each half on the Duo simulator and 22 of 22 on a physical Duo. One thing differs. A scroll preset with no `--inside-id` or `--inside-label` starts in the middle of the screen, which is the bar between the apps, so nothing scrolls: name the element to scroll inside, or `swipe` between points in one half. `slider` keeps to the slider's own app, so it sets an end of the range or a value between in either half. An app that can open several windows keeps the window it had before a `swap`, and iOS goes on listing it with every control a second time; AXe leaves out an app's windows that nothing on screen belongs to, in agent mode too. For the half second the halves take to settle after a swap a read can still hold both.

On an iPad (simulator, iPadOS 27) apps are windows, and two tiled side by side are the same thing. `left` and `right` tile the one app on screen to that half through its window menu; iPadOS then slides the window off that side and shows the home screen, and an app launched next takes the other half and brings the first back beside it. An app that has had a window comes back where that window last was, even after it was terminated; when that is on top of the tiled app, `status` shows the second app alone (`Settings | home screen`), and `split-view right` on it gives the pair. `swap` and `full left|right` need two tiled windows; `full` also minimises the other window, which iPadOS would otherwise leave in front. `status` names the window tiled to each side. `home`, `pin` and `unpin` are for the iPhone Duo and are refused, and a physical iPad is not supported yet. Of two tiled windows iPadOS counts the left one's app as frontmost; `slider` works in either window, and agent mode reaches the right window's app with `describe-ui --agent --expected-pid <PID>`, the PID being the one plain `describe-ui` gives for that application. It works in portrait and in landscape (`axe rotate left`); in landscape iPadOS may open an app in a floating window, which is read where it is. A command takes 3 to 7 seconds, most of it the long press that opens the menu.

`describe-ui` on an iPad lists every app window on screen as its own application, the frontmost first, with positions as they are on screen and the application's frame as its window's. While a tiled window is set aside for the home screen, the tree is the home screen's.

## Settings

`axe settings` changes device-wide settings on a booted simulator or a connected iPhone or iPad, through `xcrun devicectl` (Xcode 27 or later).

```
$ axe settings show --udid "$UDID"
Appearance            light
Text size             large
Increase Contrast     off
Reduce Motion         off
Reduce Transparency   off
Show Borders          off
Liquid Glass          opacity 0.5
Colour filter         off
VoiceOver             off
```

```bash
axe settings set --udid "$UDID" --appearance dark --text-size accessibility-large
axe settings set --udid "$UDID" --color-filter grayscale --reduce-motion on
axe settings set --udid "$UDID" --hardware-keyboard off   # simulator: show the software keyboard
axe settings location set --latitude 37.7749 --longitude -122.4194 --udid "$UDID"
axe settings location scenarios --udid "$UDID"
axe settings location scenario "City Run" --udid "$UDID"
axe settings location clear --udid "$UDID"
axe settings status-bar preset screenshot --udid "$UDID"   # also low-battery, no-service, charging
axe settings status-bar set --udid "$UDID" --time 9:41 --wifi-bars 3 --battery-level 100 --battery-state charged
axe settings status-bar clear --udid "$UDID"
```

`set` accepts `--appearance`, `--text-size`, `--increase-contrast`, `--reduce-motion`, `--reduce-transparency`, `--show-borders`, `--liquid-glass`, `--liquid-glass-opacity`, `--color-filter`, `--color-filter-intensity` and `--voiceover`. It validates every value before changing anything and prints the result as `show` does. An accessibility text size turns Larger Accessibility Sizes on and a standard size turns it off, so setting the original size restores the device. JSON for `show` and `set` is `{udid, appearance, textSize, increaseContrast, reduceMotion, reduceTransparency, showBorders, liquidGlass: {style?, opacity}, colorFilter: {enabled, type?, intensity?}, voiceOver}`; a setting the device does not report is omitted.

Limits:

- iOS 27.2 offers one Liquid Glass style, so `--liquid-glass` fails with `settingUnsupported`; `--liquid-glass-opacity` works.
- Status bar overrides are simulator-only; on a physical device they fail with `settingUnsupported`.
- Turning VoiceOver on shows a one-time "VoiceOver Gestures" alert. It stays on screen after VoiceOver is turned off again, and blocks input, until you tap its OK button.
- A simulated location lasts until `settings location clear`.

Failures: `settingUnsupported`, `settingFailed` (with devicectl's message), `invalidArguments`, `targetNotFound`, `notBooted`, and on a device that is not ready its `doctor` check code.

## Agent mode

Add `--agent` to `describe-ui`, `tap`, `type`, `swipe`, `drag`, `key`, `key-combo`, `key-sequence`, `slider`, `touch`, `gesture double-tap`, `gesture pinch` and `batch` for checked, stateful control. A capture returns a snapshot ID and rows `ref|actions|role|label|value`, such as `e9|tap|button|AXe Playground|`. An action names a ref from that snapshot; AXe checks that the target is still the control you saw, sends the input, and returns the settled screen as a new capture.

```bash
axe describe-ui --agent --view navigation --udid "$UDID"
axe tap --agent --udid "$UDID" --snapshot-id "$SNAPSHOT_ID" --ref e9
axe type 'Ada' --agent --focus --udid "$UDID" --snapshot-id "$SNAPSHOT_ID" --ref e18
axe batch --agent --udid "$UDID" --steps-json '{"snapshotID":"<SNAPSHOT_ID>","steps":[{"action":"tap","ref":"e12"},{"action":"type","ref":"e7","text":"Ada","focus":true}]}'
```

Web pages are listed too with `--web`: `axe describe-ui --agent --web` adds the links, buttons, fields and checkboxes of WKWebViews (in any app, whether or not they set `isInspectable`), Safari, SFSafariViewController and ASWebAuthenticationSession sign-in sheets as `w` rows such as `w2|typeText|text-field|Email|`. `tap --ref w3`, `type --focus --ref w2` and `key-sequence --ref w2` act on them, so an agent can fill in a form, pick from a drop-down or a search suggestion and move around a site or web app; page text is left to screenshots. Safari sheets also list Back, Forward, Reload and the keyboard's Done. A `--web` capture took about 0.29 s against 0.13 s without on an iPhone 18 Pro simulator (release build). See the [agent reference](agent-plugin/skills/axe/references/agent-reference.md#web-pages).

`wait --agent` takes a selector instead of a ref: `axe wait --id Checkout --agent --udid "$UDID"` waits until that element is there (or, with `--state absent`, gone), sends no input and returns the capture of the screen it found, so the next action needs no read of its own. The capture is read after the wait ends: an element that was there only briefly, such as a toast, can be missing from it.

Results are JSON by default; `--output text` prints the same result compactly. `--view navigation` lists controls, `reading` (the default) adds visible text, and `full` returns the complete schema version 1. A refusal sends no input and carries a typed code such as `screenChanged`, `targetCovered`, `keyboardCovered`, `busy` or `observationFailed`, usually with the current screen. AXe retries inside the call only when the screen or target changed and the target is the same control. Agent mode works on simulators and on physical devices; a shut-down simulator reports `notBooted`. On a device an action takes 5 to 7 seconds, because each read of the screen takes over a second, and `--web` is refused; see [Physical iPhone and iPad](#physical-iphone-and-ipad). `AXE_TIMING=1` prints a phase table to stderr after each agent command.

The [AXe skill](agent-plugin/skills/axe/SKILL.md) is the guide for agents; the [agent reference](agent-plugin/skills/axe/references/agent-reference.md) has every code, limit and output field. `--agent` needs no model or API key and is separate from `axe agent`.

## Autonomous agent command

`axe agent "<goal>" --udid <UDID>` turns a natural-language goal into AXe actions with TypeSafe AI's Jev model, one checked action at a time, from the accessibility tree without screenshots. It needs `TYPESAFE_API_KEY`; values that the goal does not state need an OpenAI-compatible text model (`AXE_TEXT_MODEL_API_KEY`). Base URLs must use HTTPS, except for `localhost`, `127.0.0.1` or `::1`.

```bash
axe agent "Open Settings and turn on Airplane Mode" --udid "$UDID"
```

See [docs/agent.md](docs/agent.md) for configuration, tracing and limitations.

## Physical iPhone and iPad

```bash
axe list-devices
axe doctor --udid "$DEVICE_UDID"
axe screenshot --udid "$DEVICE_UDID" --output device.png
axe describe-ui --udid "$DEVICE_UDID"
axe tap --udid "$DEVICE_UDID" --id "$ELEMENT_ID" --wait-timeout 15
axe record-video --udid "$DEVICE_UDID" --output device.mp4                          # the device's own stream, 50 to 60 fps
axe record-video --udid "$DEVICE_UDID" --fps 3 --scale 0.5 --output screenshots.mp4  # from screenshots
```

Pair the device in Xcode, enable Developer Mode and keep it unlocked; AXe never pairs, enables Developer Mode, mounts disk images or unlocks. `doctor` checks that CoreDevice on the Mac answers, then pairing, Developer Mode, connection, developer disk image, lock state and screenshot service, and a failed check ends with `Error: <name> is not ready.` (for a simulator it checks that the Mac's simulator service lists it, that it is booted and that it answers). Screenshots, video, accessibility reads, `wait`, `displays`, `rotate`, taps, swipes, drags, `draw`, gestures, `touch --down --up`, typing, keys, `slider`, buttons, batches, `settings` (except the status bar) and agent mode work with the hardware UDID.

macOS's `CoreDeviceService` can stop answering for a device it still lists as connected: every `devicectl` request fails or times out, for AXe and Xcode alike, until the service is restarted. `doctor` reports this as `Mac device service: blocked` (code `deviceServiceUnresponsive`), and `axe doctor --udid "$DEVICE_UDID" --restart-device-service` restarts the service and checks again. The flag does nothing when the service answers. Xcode and Device Hub reconnect by themselves; whatever another tool is doing with a device at that moment is cut off.

A booted simulator can stop answering too: `doctor` reports `Answering: blocked` (code `simulatorNotAnswering`) when it does not start a process within 8 seconds, and `Mac simulator service: blocked` (`simulatorServiceUnresponsive`) when `simctl` cannot list the simulators at all. Restart the simulator first. `axe doctor --udid "$SIMULATOR_UDID" --restart-simulator-service` restarts `CoreSimulatorService` when doctor finds either, and does nothing otherwise. Every simulator on the Mac shuts down with the service, whoever is using it, so do not pass the flag as a habit; boot the simulator again afterwards.

If `doctor` reports "The CoreDevice service directory port was not found", AXe could not see macOS `remoted`'s connection to the device. Some managed Macs hide network connections from programs that are not notarized, which includes the Homebrew build. The error ends with one line to paste in Terminal: your shell runs `netstat`, which lists the connection there, and passes the port to `axe device-port`, which checks it with the device and saves it. AXe uses the saved port until the device's tunnel is recreated, for example after a restart or reconnection; then the error prints a new line. `axe device-port --udid "$DEVICE_UDID"` prints the line at any time.

`button lock` needs `--allow-lock`. Selected screens, `shutdown`, `hinge`, `clipboard`, side button, Apple Pay and `describe-ui --agent --web` return `unsupportedOnDevice`.

Agent mode (`--agent`) is the same on a device as on a simulator: a capture, refs, checked input and the settled screen in every reply. What differs is in [docs/device-support.md](docs/device-support.md#agent-mode); the three an agent meets first: A device's accessibility tree is the list of an app's accessibility elements, without the views that hold them, so a capture has one scroll area per app, around its elements, and `gesture <preset> --inside-id` takes an element or an app's label, not a scroll view's ID. A ref names an element by its type, ID and label, because the device numbers its elements afresh in every read. And each read takes 1.3 to 2.1 seconds, so a capture takes about 3.5 seconds and an action 5 to 7. `slider`, plain or with `--agent`, drags the knob with one held finger and reads the slider's value back after each move.

A device on Wi-Fi needs nothing else open: AXe keeps CoreDevice's tunnel to it up while it works. Without that the tunnel closes about ten seconds after the last `devicectl` call and commands time out, which Xcode's Device Hub used to hide by holding it open. Physical `record-video` prints the output path; JSON is `{path, pixelWidth, pixelHeight, frames}`, and `--verbose` prints the full receipt. It saves the device's own H.264 stream, about 56 frames a second, without encoding it again. The movie has the size the device chooses (2016 × 1408 for an iPhone Duo's inner screen, where a screenshot is 2853 × 2007), and like native `stream-video` it cannot run beside Device Hub's screen view. After Ctrl+C the file is complete at once and the command returns when the device has ended its stream, up to 20 seconds later. With `--fps`, `--quality` or `--scale` it builds the movie from screenshots instead, at full size and about 2 frames a second. A failed batch step keeps the step's own code. Device-specific codes include `deviceLocked`, `rotationLocked`, `rotationUnconfirmed`, `displayOrientationMismatch` and `deviceStreamReplaced`. Read the [physical device reference](agent-plugin/skills/axe/references/physical-device-reference.md) for input rules and video, and [docs/device-support.md](docs/device-support.md) for the design and limitations.

### Developer VPN for a remote device

The Developer VPN lets Xcode on a Mac build, run and debug on an iPhone or iPad that is on another network: at home while the Mac is in the office, or in your hand while the Mac is a cloud machine with nobody at it. The device need never have been on the Mac's network, and Xcode there need never have met it. The iOS packet tunnel runs in the background. Regular Mirror sessions and build installs work without the VPN. It is in beta.

The Mac's side is the Wireless Bridge. It comes with `axe` (in an `AXeVPN` folder beside it) and inside AXe for Mac, where it is a switch in the menu. It needs an Apple silicon Mac with Xcode 27 or later selected: older Xcodes have no wireless pairing of this kind, and on one the bridge says so and does not start (`oldXcode` in `axe remote service setup bridge --json`).

#### A Mac with nobody at it

This is all of it, from nothing, on a Mac you reach over SSH or that an agent drives. (For the agent to build your app for the device as well, see [Signing on a Mac with none of your certificates](#signing-on-a-mac-with-none-of-your-certificates).)

```bash
axe remote service start server   # the host, in the background
axe remote pair                   # a one-time code: scan or type it in AXe Mirror on the device
axe remote service start bridge   # once the device has paired
axe remote status --watch         # what each is doing, and the pairing code when there is one
```

Then, on the device:

1. In AXe Mirror, open the Mac, then **Developer VPN**, then **Connect VPN**. Approve the iOS prompt only for a development Mac you trust.
2. If Xcode on that Mac has not met the device, the app's step list says **Not paired with Xcode yet**. Open Settings › Privacy & Security › Developer Mode, tap the Mac under Other Devices and enter the device's passcode. This is Apple's own pairing, the one Xcode's Pair Nearby Device does: AXe carries it over the VPN and adds nothing to it. The Mac makes a six-digit code, which would be in a window on its screen; AXe shows it in AXe Mirror, in a notification on the device, and in `axe remote status` (`bridge.xcodePairing.code`). Type it in Settings. `bridge.xcodeState` says where this stands: `unknown` while the Mac finds out whether its Xcode has met the device, then `notPaired`, `pairing` while a code waits to be typed, `pairFailed` when a try did not finish, and `paired`.
3. Xcode connects by itself. `bridge.state` reaches `ready`, and `xcrun devicectl list devices` on the Mac shows the device.

Pairing happens once. From then on, connecting the VPN is all there is to do, and a device Xcode already trusts is never asked to pair. If you remove the device from Xcode on the Mac, a running bridge notices at once, starts again by itself and lists the Mac in the device's Settings to pair with once more the next time the VPN is connected. Removed while the device's VPN is connected, the bridge starts again under it: the VPN drops for a few seconds and reconnects by itself. If you remove the Mac on the device instead, Xcode on the Mac still believes it is paired and nothing can offer a new pairing: remove the device in Xcode too (Window › Devices and Simulators, or `xcrun devicectl manage unpair --device <udid>`), then connect the VPN. The Mac is listed in Settings only while the device's VPN is connected and Xcode does not know it, and only on that device: the listing is on the device's own loopback interface, and the Mac's pairing service is reached through the VPN's authenticated link and nothing else.

Both services are started again if they stop by themselves, sooner at first and never less often than once a minute, and `axe remote service stop` ends that. `--no-restart` leaves a stopped service stopped, which is what AXe for Mac passes, since it restarts them itself. They do not start by themselves after a restart of the Mac: run the two `start` commands again, or use AXe for Mac, which opens at login.

`AXeVPNAgent/check-pairing.sh <ssh-host>` checks the Mac's side of pairing between two Macs with no device: it runs the host on the far Mac as a cloud Mac would, plays the device from this one, and checks the offer, the listing, a tap reaching the far Mac's pairing service, retries, and that the Mac stops being pairable when the device goes.

#### Building it beside a local axe

Use an Apple silicon Mac with macOS 14.5 or later, Xcode, XcodeGen, Python 3 and Go 1.27.4 or later (`mise install` gets the Go). From the repository root, with the IDBKit frameworks already built:

```bash
swift build --product axe
AXeVPNAgent/build-host.sh
AXeVPNAgent/install-runtime.sh .build/debug/axe
export PATH="$PWD/.build/debug:$PATH"
```

#### Details

1. Enable Developer Mode on the device and install AXe Mirror 1.3 or later, which has the Developer VPN. (A development copy that installs alongside it is described in [AXe Mirror Dev](AXeMirror/DEVELOPER-VPN.md).)
2. Run `axe remote pair` and scan the code in Mirror. Use `axe remote devices --json` to find the viewer's `id`. If `vpnDeviceID` is absent, `app` says which AXe Mirror the device runs; one older than 1.3 says nothing. Update it and connect to this Mac in it once: the app gives the Mac its VPN key each time it connects, so a device that is already paired is never paired again for this. Pairing leaves the VPN off.
3. Start the bridge. With one paired device there is nothing to choose; otherwise `--viewer` takes the device's name or ID.

   ```bash
   axe remote service setup bridge          # what the bridge needs, and what is missing
   axe remote service start bridge
   axe remote status --json
   ```

   Both say what AXe for Mac shows, in the same words. `setup --json` has the check-list as `steps` (each with `text` and `done`) and anything in the way as `problem`. In `status --json` a running bridge has a `title` of a word or two ("Waiting for iPhone", "Enter the code", "Connected"), a `tone` (`good`, `busy` or `warn`) and a `detail` sentence; a pairing code is in `xcodePairing`, as `code` and, spaced for reading, `shown`.

   With AXe Mirror 1.3 the device says where it is over the VPN, so nothing has to be captured on the Mac's network first. A device Xcode knows and has already seen on this Mac's network is served from what was saved then, as before, and `--udid` with `axe remote capture --udid` still does that by hand for an older AXe Mirror. The bridge uses the network this Mac reaches the internet through and follows it from Ethernet to Wi-Fi and back; while the Mac is on neither it waits. `--lan en0` holds it to one interface.

4. In AXe Mirror, select **Connect** on the Mac's card, then **Developer VPN**, then **Connect VPN**. The Mac's screen has Simulators and Apps beside it. Approve the iOS prompt only for a trusted development Mac. This can disconnect another VPN and use mobile data. The Mac's Mirror host can stay off: the screen that says the Mac is not answering has a **Developer VPN** button too.
5. Xcode connects by itself. With the VPN on and the device on any Wi-Fi network (the Mac's, another one, or another phone's hotspot) there is nothing to do: `axe remote status` and the app's step list say "Connecting Xcode" until it has. The bridge asks for something only when it knows it is needed:
   - The device is on mobile data alone. A device refuses a new connection from Xcode there, so the bridge asks for any Wi-Fi network and carries on by itself when the device has joined one. It need not be the Mac's network.
   - Xcode still reaches the device by cable or on the Mac's own network, and keeps to that for as long as it works. The bridge asks for the cable out, or Wi-Fi off for a minute, so that Xcode lets go and comes to the bridge.
6. Wait for `bridge.state` to reach `ready`. A state of `connected` alone does not confirm Xcode access: `ready` is said only after a live read of the device has moved data through the bridge. From then on the device can move to mobile data, since a connection that is open carries on there. After the VPN has been off, or has lost the Mac for longer than it can recover from, Xcode needs the device on a Wi-Fi network again to start a new one.

The bridge keeps Xcode connected to one device at a time. `axe remote service start bridge` for another device while it runs says which device it is running for and leaves it alone; stop it first. The Mac's network is not needed for any of it: on 22 December 2026 an iPad on a phone's hotspot was paired with AXe Mirror by code and connected to Xcode from nothing in 27 seconds, and on 23 December an iPad on a hotspot was paired with Xcode for the first time on a Mac it had never met.

```bash
xcrun devicectl device info lockState --device "$DEVICE_UDID"
axe doctor --udid "$DEVICE_UDID"
```

To finish, use `axe remote service stop bridge` on the Mac and **Disconnect VPN** in Mirror. To revoke the viewer's Mirror and managed VPN access, use `axe remote unpair "$VIEWER"`. Xcode pairing remains separate.

The [AXe Mirror Dev handoff](AXeMirror/DEVELOPER-VPN.md#changeover-to-axe-mirror-dev) verified single-code pairing, CLI startup, live Xcode reads and AXe device checks on an iPhone Duo over mobile data. The [standalone VPN Agent](AXeVPNAgent/README.md) also demonstrated app installation, console output and LLDB. The Duo refused a [fresh Xcode connection over mobile data alone](experiments/remote-device/CELLULAR.md). See the [bridge notes](experiments/remote-device/README.md) for network limits.

### Signing on a Mac with none of your certificates

A cloud Mac starts from an image: no Apple account in Xcode, no certificates, no profiles. A device build made there cannot be signed until it has something of yours. `axe signing` gives it an App Store Connect API key, with which `xcodebuild` signs in to Apple and makes the development certificate and the profile itself. You give AXe the key once and it stays in your Keychain. An agent that needs it asks, and you allow it in the app; or you hand the agent a payload made from it.

#### The agent asks, you allow

The cloud Mac runs `axe remote`, and your iPhone, iPad or Mac is paired with it: that is the connection the key travels on. On the cloud Mac, before a build for a real device, the agent runs:

```bash
axe signing request --note "Install Notes on your iPhone"
xcodebuild -project App.xcodeproj -scheme App -destination "id=$DEVICE_UDID" \
  $(axe signing xcodebuild-flags) build
```

AXe Mirror on your iPhone or iPad, or AXe for Mac on your own Mac, whichever is connected to that cloud Mac, asks **Let <Mac> sign builds?** with the agent's note under it. **Allow** sends your key over the paired, encrypted connection, and `axe remote` on the cloud Mac puts it where `axe signing import` would; **Not Now** tells the agent no, and it is told not to ask again. The build is signed on the cloud Mac, by `xcodebuild`, with the key. Your device signs nothing.

- **Once for each cloud Mac, not for each build.** The cloud Mac keeps the key, and `axe signing request` on a Mac that has one answers at once without asking anybody, so an agent can run it before every build. A new cloud Mac has no key and asks once, and so does one started from a saved copy of a Mac you allowed before: a Mac you pair with again is asked about again.
- **Allow Without Asking** is a switch for each Mac, in that Mac's Signing section in AXe Mirror and under Settings › Signing in AXe for Mac. It is off unless you turn it on. On, that Mac is given the key whenever it asks, which suits a product that starts a new cloud Mac under the same pairing. Nothing is sent to any Mac that has not asked.
- **When you are not looking at the app**, AXe for Mac posts a notification. On an iPhone or iPad with the Developer VPN on to that Mac, the phone posts one even while AXe Mirror is closed, and tapping it opens the question. With the VPN off and the app closed nothing reaches the phone: open the app, and the agent's `--wait` (90 seconds unless given, up to an hour) is how long it keeps asking.
- **Your team ID is found for you.** `axe signing xcodebuild-flags` asks Apple, with the key, which team it belongs to, remembers it, and adds `DEVELOPMENT_TEAM` to the flags, so an app the agent made from nothing needs no team of its own. A team with no certificate or App ID yet has nothing to read it from: then the command says so and the agent asks you.
- `--json` prints `outcome`: `ready`, `declined`, `timedOut` (with `shown`, the devices that were asked, and `tooOld`, those connected with an app too old to be asked) or `noHost` (`axe remote` is not running there). It ends with status 0 only when the Mac has a key.
- The first time, your app needs a key to give: **Sign In to Apple…** in AXe Mirror's Signing, or in AXe for Mac's Settings › Signing, described below. Asked with none, the app says so and asks again once there is one.

#### A payload, by hand

For a Mac your app is not connected to, or one without `axe remote`. On your Mac:

```bash
axe signing add --key ~/Downloads/AuthKey_2X9R4HXF34.p8 --issuer-id <issuer id>
axe signing payload --to ~/Desktop    # writes axe-signing.zip and prints the message to send with it
```

In AXe for Mac none of that is typed. Settings › Signing has **Sign In to Apple…**: you sign in on Apple's own page, in a window of the app, and AXe has Apple make a key named after the Mac and keeps it in your Keychain. AXe never sees your password, and keeps nothing of the sign-in but the key, so you sign in again for each key you make or revoke. With more than one team it asks which the key is for. It takes the team's Account Holder or an Admin. **Create Agent Payload…** then saves the zip and copies the message, and **Copy as Secret** copies the payload as one line. **Revoke…** signs in again and switches the key off at Apple, which stops every payload made from it; **Remove From AXe Only** forgets the key here and leaves it working.

Signing in uses the calls Apple's own App Store Connect site makes. Apple does not publish them and can change them, so **Add a key by hand** stays beside it, and `axe` on the command line has no sign-in: `axe signing add` is the by-hand way. For that, the key is made in App Store Connect under Users and Access, Integrations, Team Keys, and can be downloaded once. The issuer ID is shown above the list of keys there. A key with the Admin role is what this was proven with, on 28 December 2026; a lesser role has not been tried, and a key AXe makes is an Admin key. `axe signing status` shows which key is kept, with most of its ID hidden, and `axe signing remove` takes it out of the Keychain without revoking it.

Attach `axe-signing.zip` to your agent's chat with that message. On the agent's Mac:

```bash
axe signing import axe-signing.zip    # the key goes to ~/.axe/signing, the zip is deleted
xcodebuild -project App.xcodeproj -scheme App -destination "id=$DEVICE_UDID" \
  $(axe signing xcodebuild-flags) build
```

`xcodebuild-flags` prints `-allowProvisioningUpdates -allowProvisioningDeviceRegistration`, the three `-authenticationKey` options and `CODE_SIGN_STYLE=Automatic`; `--json` gives them as a list. The zip also holds `INSTRUCTIONS.md` and a `setup.sh`, so an agent on a Mac without `axe` can follow it to the same result. `import` takes only the key out of the zip and runs nothing in it, and the key is kept as a file only that user can read, since a cloud Mac often has no unlocked keychain. `status`, `add`, `payload` and `remove` take `--json`, which is what AXe for Mac reads.

An agent product that saves a machine's set-up can hand the key to every new agent without a zip: `axe signing payload --secret` prints the payload as one line to store as the secret `AXE_SIGNING_PAYLOAD`, and `axe signing import` with no file takes it in. [A cloud Mac that starts ready](#a-cloud-mac-that-starts-ready) has the whole set-up.

With no Mac of your own, AXe Mirror is where the key is kept. In the app, open Settings (the cog on the home screen), then **Signing**, and tap **Sign In to Apple…**: you sign in on Apple's page and the app has Apple make a key for it, as AXe for Mac does. It is a key of its own, not the Mac's: Apple hands a key over once, to whoever made it. **Add a Key by Hand…** takes one you made yourself: the `.p8` from Files, with its key ID (read from the file's name) and the issuer ID. Either way the app keeps it in the device's Keychain, and a Mac is given it when [it asks and you allow it](#the-agent-asks-you-allow). From then on `$(axe signing xcodebuild-flags)` works there with nothing imported by hand, and `axe signing status` shows the key. A Mac's own **Signing** section turns it off for that Mac, which takes the key back from it; **Revoke Key…** signs in to Apple and switches the key off, and takes it back from every Mac as the app next connects to each; **Remove From This iPhone Only** takes it back and leaves it working at Apple. The app only ever takes back the key it sent. A Mac takes a key from a device it is paired with and no other: a host started with `--allow-unpaired` or `--demo` takes none. A Mac on an AXe from before this shows Older AXe in the app, and is sent nothing until its AXe is updated.

Anyone with the payload, as a zip or as a secret, can sign as your team. The same goes for a Mac you allowed to have the key. Send it to nobody but your agent, and revoke the key when the agent is finished, with **Revoke** in either app or in App Store Connect: removing it from AXe alone does not stop a payload already made from working. See the [signing reference](agent-plugin/skills/axe/references/signing-reference.md).

### A cloud Mac that starts ready

Some agent products save a machine's set-up, so that every new agent starts from it with AXe installed, its services running and the key to sign with. That takes a Mac in the cloud, which in December 2026 means Grok Build's macOS Cloud Agents (a beta). The cloud machines of Claude Code, Codex and GitHub Copilot's agent are Linux, where Xcode does not run: with those, the agent works on your own Mac, where AXe for Mac and your certificates already are.

For Grok Build, commit this as `.cursor/environment.json`, or enter the same in the environment's settings:

```json
{
  "platform": "macos",
  "macos": { "xcode": "27.2" },
  "install": "brew install cameroncooke/axe/axe && axe init --client agents",
  "start": "axe remote service start server; axe remote service start bridge; if [ -n \"$AXE_SIGNING_PAYLOAD\" ]; then axe signing import; fi"
}
```

- **`install`** runs when the environment is built, and what it leaves on disk is what every new agent starts with.
- **`start`** runs each time an agent starts. A saved environment keeps files, not running programs, so the two services are started here and not in `install`. Until a device is paired the bridge does not start and says to pair one; the rest carries on.
- **The key** comes from a secret, never from the repository. On your Mac, `axe signing payload --secret | pbcopy` (or **Copy as Secret** in AXe for Mac) puts the payload on the clipboard as one line. Store it in the environment's secrets under the name `AXE_SIGNING_PAYLOAD`, as the kind that is hidden in output if there is a choice. `axe signing import` with no file reads it, and from then on `$(axe signing xcodebuild-flags)` signs every build. A secret added while an agent is running reaches the next agent, not that one. If an agent starts without it, store it as a personal secret: one report has environment-scoped secrets not reaching macOS agents.
- **Pairing** is still once for each new agent, because each is a new Mac: `axe remote pair`, then the steps in [A Mac with nobody at it](#a-mac-with-nobody-at-it). The same agent, picked up again later, stays paired for as long as its machine is kept.
- **After a sleep** the machine's files are there and its programs are not, and `start` is not run again. `axe remote status` says `stopped`; the two `start` commands bring it back, which an agent with the AXe skill does by itself.

Each part of this was run on a Grok cloud Mac in December 2026: installing, the services, pairing from a phone on mobile data, and a signed build installed on it. The environment file as a whole has not been run yet.

## Simulator shutdown and clipboard

```bash
axe shutdown --udid "$UDID"
printf '%s' 'AXe sample' | axe clipboard copy --stdin --udid "$UDID"
```

`shutdown` shuts down exactly one simulator by UUID through `simctl` and prints `Shut down <udid> (was Booted)` or `<udid> was already shut down`; JSON is `{udid, initialState, outcome}`. `clipboard copy` stages 1 to 65,536 UTF-8 bytes in one booted simulator's clipboard, verifies them by readback and prints `Copied N bytes to the clipboard of <udid> (sha256 …)`; JSON is `{udid, bytes, sha256}`. It does not paste; `axe type --paste` copies and pastes in one command. Both report `actionOutcomeUnknown` when the effect could not be confirmed. See the [clipboard reference](agent-plugin/skills/axe/references/clipboard-reference.md).

## Simulators in another device set

```bash
axe list-simulators --device-set ~/sims                  # the simulators in that set
axe tap --label "Continue" --udid "$UDID" --device-set ~/sims
export AXE_DEVICE_SET_PATH=~/sims                         # or once, for every command in this shell
```

AXe works in CoreSimulator's default device set unless you name another: the directory you give `xcrun simctl --set <path>`. `--device-set <path>` selects it for one command and `AXE_DEVICE_SET_PATH` for every command that inherits it; the flag wins when both are given. It replaces the default set for that command; it does not add to it, so a simulator in the default set is not found while another set is selected. The path must be an existing directory: AXe refuses one that is not, where CoreSimulator would create an empty set there. In `batch` and `serve` the set belongs to the whole run, so a step or a line that carries `--device-set` is refused.

Reading the UI, input, agent mode, screenshots, video, `displays`, `doctor`, `batch`, `serve` and `shutdown` all follow the selected set. So does the `axe remote` host: `axe remote --device-set <path>` offers the app that set's simulators and no others, and a simulator made in the app is made there. Two things do not, and stop with `unsupportedInDeviceSet` when `AXE_DEVICE_SET_PATH` is set: `axe settings` and `axe clipboard copy` reach the simulator through `devicectl`, which finds only simulators in the default set (`xcrun simctl --set <path> ui`, `status_bar` and `pbcopy` do those jobs there). Physical devices are not in any device set and ignore both.

## Xcode compatibility

AXe supports Xcode 26 and Xcode 27. It works with the Xcode named by `DEVELOPER_DIR`, then the one selected with `xcode-select`, and never picks one itself. When that is not a valid Xcode (one an update has since replaced, or the Command Line Tools), a command stops with `xcodeUnavailable` and says to select one with `xcode-select`. Xcode 27 simulator automation uses Device Hub; Simulator.app is not required. Release artifacts are built once and run unchanged with either supported Xcode selected. Compatibility was validated with Xcode 26.5 (build `17F42`) and iOS 26.5 (`23F77`), and with Xcode 27 Beta 3 (build `27A5218g`) and iOS 27 (`24A5380g`). `axe settings` needs Xcode 27. With only Xcode 26 installed, simulators have no DTUHID touch service, so agent input, `--input-mode selected` and coordinate gestures send through the same Indigo input as the plain commands; a gesture with a system-edge hint fails with `inputUnavailable`.

## Development

AXe keeps its own copy of the IDB frameworks it uses, `FBControlCore` and `FBSimulatorControl`, in [Packages/IDBKit](Packages/IDBKit/README.md); edit them directly. XcodeGen is required to generate their project. The AXe Mirror app for iPhone and iPad is in [AXeMirror/](AXeMirror/README.md), also an XcodeGen project.

```bash
make build      # rebuilds the IDBKit frameworks only when stale, then swift build
make test       # unit tests
make release-check   # quick release checks in one run; see below
make e2e        # whole Playground suite on dedicated iPhone, iPad and iPhone Duo simulators
make e2e-devices   # opt-in run on connected iPhones and iPads
make bench-quick   # quick A/B timing of direct commands against a baseline payload
```

`make release-check` runs everything short of the end-to-end suites and reports each check: released CHANGELOG sections unchanged against `origin/main`, the script tests, the two skill copies identical, the licence files in the resource bundle identical to the root ones, the skill lint, no open items in `docs/release-readiness.md`, the release packaging dry run, the unit tests, and a build of the Intel half, which leaves Mirror out. Every check runs even when one fails. `RELEASE_CHECK_SKIP="skill lint,packaging"` leaves checks out by name and `RELEASE_CHECK_BASE` changes the ref.

`AXE_BUILD_ARCHS` defaults to `"arm64 x86_64"`; set `arm64` for local Duo work. `make e2e` creates missing simulators, needs Xcode 27.1 or later for the Playground's Duo hinge view, and exits 2 without an iPhone Duo runtime. `make e2e-devices` exits 1 before building when no device is paired. See [Playground testing](docs/playground-testing.md) for simulator overrides and rerunning single groups. To validate a release payload under another Xcode, build the test bundle with that Xcode, then run `AXE_BIN_PATH=/path/to/release/axe ./test-runner.sh --tests-only`.

### Benchmarks

[benchmarks/](benchmarks/README.md) compares AXe with its best accepted baseline and with FlowDeck and RocketSim on Weather, Contacts and Reminders tasks, recording calls, time and returned tokens. Each run builds and measures the current source.

```bash
./benchmarks/run setup     # then set Xcode, a warm simulator and tool paths in benchmarks/config.local.json
./benchmarks/run doctor
./benchmarks/run
./benchmarks/run --tools axe --scenarios weather
```

Reports stay under `benchmarks/history/`, which Git ignores; accepted baselines are in [benchmarks/baselines.json](benchmarks/baselines.json).

## Documentation

Full documentation is available at [axe-cli.com/docs](https://axe-cli.com/docs).

## Disclaimer

AXe is an independent open-source iOS Simulator automation project and is not affiliated with, endorsed by, or associated with Deque Systems or its axe® accessibility products.

## Contributing

Pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first: it sets out the licence terms that apply to contributions.

## Licence

AXe is licensed under the GNU General Public License version 3 only (GPL-3.0-only). See [LICENSE](LICENSE).

Running `axe` to test an app does not put that app under the GPL. If you distribute AXe, or software that contains AXe's code, you must do so under the GPL and make the corresponding source available.

To use AXe's code in software you do not release under the GPL, you need a commercial licence. Contact [web@cameroncooke.com](mailto:web@cameroncooke.com).

AXe releases up to and including v2.0.4, and all AXe source published before the change to the GPL, were released under the MIT License and remain available under it. That notice, the notice for Meta's IDB frameworks (MIT) and the licences of iroh (MIT or Apache 2.0), which `axe remote` uses, are in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES).

The keyboard signal detector is adapted from sim-use commit `c02295ed` under Apache 2.0. Its [licence and upstream NOTICE](Sources/AXe/Resources/licenses/sim-use) are included in AXe's resource bundle, with the source and changes listed in `ADAPTATION.md`. AXe's own licence, and THIRD_PARTY_LICENSES, are in the bundle too, under `licenses/axe`.
