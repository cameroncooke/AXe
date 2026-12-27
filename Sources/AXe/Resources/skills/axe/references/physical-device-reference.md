# Physical iPhone and iPad

Every command takes the hardware UDID from `axe list-devices`. Agent mode (`--agent`) works as on a simulator, with the differences under [Agent mode on a device](#agent-mode-on-a-device); prefer it for multi-step work, since it checks every input and returns the settled screen.

## Readiness

```bash
axe list-devices
axe doctor --udid "$DEVICE_UDID"
axe screenshot --udid "$DEVICE_UDID" --output screen.png
axe describe-ui --udid "$DEVICE_UDID"
```

- Pair in Xcode, enable Developer Mode, unlock. AXe does none of these.
- Resolve every `doctor` check before continuing. A failure ends `Error: <name> is not ready.` with the check's ID as code: `deviceServiceUnresponsive`, `notPaired`, `developerModeDisabled`, `deviceNotConnected`, `developerDiskImageUnavailable`, `deviceLocked`, `screenshotServiceUnavailable`.
- `deviceServiceUnresponsive` ("Mac device service: blocked", or "CoreDevice on this Mac did not answer"): the Mac's CoreDeviceService is stuck, not the device. Run `axe doctor --udid "$DEVICE_UDID" --restart-device-service`; it restarts the service only when it is stuck, then checks again. Other tools' device work in progress is cut off.
- On a simulator `doctor` checks `simulatorServiceUnresponsive`, `simulatorNotBooted` and `simulatorNotAnswering` (booted but frozen). For a frozen one, shut it down and boot it. `--restart-simulator-service` restarts CoreSimulatorService when the simulator or the service is stuck, and shuts down EVERY simulator on the Mac: use it only when the user asks, never by default.
- Structured checks: `axe --output json doctor --udid "$DEVICE_UDID"`.
- "The CoreDevice service directory port was not found": this Mac hides network connections from AXe. The message ends with one `axe device-port --udid … --port "$(netstat …)"` line; ask the user to paste it in their own Terminal, then retry. AXe checks and saves the port until the device's tunnel is recreated. `axe device-port --udid "$DEVICE_UDID"` prints the line again.
- Open the saved screenshot to verify what is visible.
- Error codes match simulators: `busy` (another command on the device), `timeout` (deadline), `cleanupUncertain` (a touch or key may be held); CoreDevice failure is `xcodeUnavailable`, `readFailed` or `timeout`. A failed batch step keeps the step's code.

## Input and readback

```bash
axe describe-ui --udid "$DEVICE_UDID" --point 160,240
axe tap --udid "$DEVICE_UDID" --id "$ELEMENT_ID"
axe tap --udid "$DEVICE_UDID" --id "$ELEMENT_ID" --wait-timeout 15 --poll-interval 0.25
axe wait --udid "$DEVICE_UDID" --id "$ELEMENT_ID" --timeout 15
axe tap --udid "$DEVICE_UDID" --semantic-press --id "$CHECKBOX_ID"
```

- Logical points in the current orientation; a PNG has pixels.
- Exact IDs, labels or values come from a fresh device tree.
- AXe checks the selector resolves to one visible target that still owns the tap point. Re-read the screen to check the effect.
- A modal alert blocks the tree: close it on the phone, read again.
- `--semantic-press`: exact ID of a visible native checkbox. AXe checks the native reply and the changed Boolean, then prints `Switch <id>: off -> on`; JSON `{identifier, before, after}`; `--verbose` prints the full receipt. Uncertain outcome: read the screen before any more input.
- Coordinate taps, swipes, drags, draws, gestures, touch, rotation, typing, key commands, `slider`, buttons, batches, `displays` and `settings` (except status bar overrides) use the same hardware UDID.
- The tree is the app's accessibility elements only, and only those on screen: no scroll views or groups (20 elements where a simulator lists 316). A container's ID names nothing. `gesture scroll-up --inside-id` takes one of those elements, or `--inside-label "<App name>"` for the app's whole area.
- `slider --id <id> --value <0-100>` drags the knob with one held finger and reads the value back after each move; it takes 8 to 15 s (about 25 s with `--agent`) and lands within 0.5 % of the range, or within 1.5 points of finger travel on a short slider where that is more (2.5 % on a slider 60 points long).
- `type`: focus the field first. Up to 256 UTF-8 bytes per command, US key layout; other characters fail with `invalidArguments`.
- Standalone `touch` needs both `--down` and `--up`. A batch can hold a contact across steps and releases it on exit.
- Lock button needs `--allow-lock`, and a person to unlock the device again. A batch refuses input after its own lock step and re-checks the lock after a quiet gap of 25 s or more.
- CoreDevice reports a device without a passcode as unlocked.

## Agent mode on a device

```bash
axe describe-ui --agent --udid "$DEVICE_UDID"
axe tap --agent --udid "$DEVICE_UDID" --snapshot-id "$SNAPSHOT_ID" --ref e9
axe type 'Ada' --agent --focus --udid "$DEVICE_UDID" --snapshot-id "$SNAPSHOT_ID" --ref e18
```

Same commands, refs, refusal codes and replies as on a simulator ([agent-reference.md](agent-reference.md)). What differs:

- Slow reads. A device takes 1.3 s (iPhone) to 2.5 s (iPad) to send its tree, and an action reads before its input and again for the capture it returns: on an iPad a capture takes about 2.6 s, a tap 5.4 s, `type --focus` 11–13 s; in split view the right half's app adds about 2.6 s a read. Batch steps you are sure of.
- One scroll area per app. The device's tree has no scroll views, so the capture has a single `swipe` row covering the app's elements. `swipe --ref` on it scrolls whatever is under its middle.
- Refs follow the element's type, ID and label, plus the text in its row, not its place: a ref's control is found again after a scroll, and a list's identical buttons keep their own rows. A control whose row text changed (a stepper beside its count) has a new ref after the change: use the capture the action returned. Controls that are identical even with their row text are told apart by place and end with any change of text on screen.
- Only what is on screen is listed. Scroll, then capture again, to reach the rest.
- `--web` is refused (`unsupportedOnDevice`); take a screenshot to read a page.
- `fieldNotFocused`: the field lost the keyboard's focus before or during typing. Tap the field, then type from that reply's capture.

## Unsupported and orientation

- `unsupportedOnDevice`: selected simulator display options, side button, Apple Pay, `shutdown`, `hinge`, `clipboard`, `describe-ui --agent --web`.
- Input, reads, video and `rotate` work on iPhone and iPad in every orientation.
- `rotate` needs Orientation Lock off, else `rotationLocked`.
- `rotationUnconfirmed` (rotate) or `displayOrientationMismatch` (touch): display state lagged the interface, or the app does not support that orientation. No input was sent. On an iPad, AXe first reads the screen to tell which is right and goes ahead when a full-screen app shows it, so the refusal means it could not tell. Rotate again, then read the screen before more input.

## iPhone Duo

- Every command follows the screen in use: the outer one closed, the inner one open. Points, screenshots and video are that screen's, so read the screen again after a fold. `screenChanged` means the fold happened mid-command: read again, then repeat.
- `hinge` is simulator-only: a person folds the device.
- Split view (inner screen, landscape): `axe split-view` arranges it, as on the simulator ([device-reference.md](device-reference.md#split-view)); each command takes 2 to 7 s. `describe-ui` lists both apps as two applications, left pane first, with positions as they are on screen. `--point`, `tap --id`/`--label`/`--value`, `--semantic-press` and `slider` work in either pane. The second app adds about 50 ms an element to a read. Agent mode keeps to one pane's app, the left one unless `--expected-pid` names the other; `capture.splitView` names both.
- `record-video` gives about 56 fps at 2016 × 1408 on the inner screen. From screenshots (`--fps`) it reaches about 2 fps at full size.

## Stream or record the screen

```bash
axe stream-video --udid "$DEVICE_UDID" --format raw --fps 3 --scale 0.5 > frames.bin
axe record-video --udid "$DEVICE_UDID" --output device.mp4
axe record-video --udid "$DEVICE_UDID" --fps 3 --scale 0.5 --output screenshots.mp4
axe stream-video --udid "$DEVICE_UDID" --format h264 > device.h264
```

- Screenshot stream: `mjpeg`, `raw`, `ffmpeg`, `bgra`. FPS is an upper limit.
- Recording writes an H.264 MP4 after a clean stop and prints its path; JSON `{path, pixelWidth, pixelHeight, frames}`; `--verbose` prints the full receipt.
- `record-video`: the device's own H.264 stream saved as it comes, about 56 fps. The device chooses the size; the movie plays upright. `--fps`, `--quality` or `--scale` record from screenshots instead, about 2 fps at full size: use them for a full-size or scaled movie, or while Device Hub shows the device's screen. The file is complete at Ctrl+C; the command returns up to 20 s later, when the device has ended its stream. Same one-stream rule as native `h264` below.
- Native `h264`: Annex B to stdout, device's encoding settings. Omit `--fps`, `--quality`, `--scale`.
- Native frames keep the display's native orientation. When they need turning (iPad in portrait), stderr names the clockwise rotation that shows the interface upright at stream start, or says it could not confirm it.
- Ctrl+C stops. Native shutdown waits for AXe's session to leave device status: about 20 s on the tested iPhone.
- One native display stream at a time. Native `h264` and Xcode Device Hub's screen view replace each other's stream; AXe exits with `deviceStreamReplaced`. Close Device Hub's screen view first, or use the screenshot stream, which works alongside it.
