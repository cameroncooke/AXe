# Physical device support

How AXe drives a connected iPhone or iPad, what it supports and where it stops. Wire formats are in [device-protocols.md](device-protocols.md); usage is in the [physical device reference](../agent-plugin/skills/axe/references/physical-device-reference.md).

## Rules

- Devices use the same commands, options and error codes as simulators. `--udid` decides the target: AXe looks the UDID up in the simulator set first, then in CoreDevice's device list, and `targetNotFound` names both.
- AXe never pairs a device, enables Developer Mode, mounts a developer disk image or unlocks the device. `doctor` detects each of these and prints the fix.
- AXe uses the connection that Xcode's CoreDevice manages. It does not create its own tunnel.
- Anything a device cannot do fails with `unsupportedOnDevice` before any work.
- Protocol code is written from [device-protocols.md](device-protocols.md) and AXe's own captures, never ported from GPL code (pymobiledevice3).
- `devicectl` output is read only through its JSON file output, accepting both the current `properties` shape and the older `connectionProperties`/`deviceProperties` shape.

## How a command reaches a device

1. CoreDevice (`devicectl device info details`) gives the tunnel address and the pairing, Developer Mode, connection, disk image and lock state. An idle network tunnel is reconnected by this call; `list-devices` reports it as unchecked rather than blocked.
2. AXe finds the device's service directory (RSD) port on that tunnel (the port `axe device-port` saved for the current tunnel, then `nettop`; see [device-protocols.md](device-protocols.md)), connects, and checks the device's `UniqueDeviceID` against the hardware UDID before opening any service. When nettop finds nothing, the error prints a line to paste in Terminal that finds the port with `netstat` and saves it.
3. A per-device broker process holds the RSD session, the HID connection and the accessibility channel across commands, so a warm command opens no connection. A broker from a different AXe build is refused (`deviceBrokerMismatch`) until it exits on its idle timeout.
4. A command reads the device's readiness and lock state from CoreDevice when it starts: two `devicectl` runs, about 0.5 s together. It skips them when the broker sent input to the device in the last 25 seconds, because that input went through a working connection to an unlocked device and restarted its auto-lock timer. A failed operation or `button lock` ends that, so the next command reads again. A batch checks the lock state before input that follows a quiet gap of 25 seconds or more, and refuses input after its own `button lock` step. CoreDevice reports a device without a passcode as unlocked, even on the lock screen.
5. A read of the accessibility tree is a new request to the device each time. The device answers in about 1 s plus 44 ms per element, in two parts; the identifiers come in the second. A read may take 20 seconds, which is about 330 elements; beyond that it fails with `treeUnavailable`. `tap --id`, `--label` or `--value` taps from one read. Only a target that appeared while `--wait-timeout` was polling is read a second time, and the tap is refused with `targetChanged` if it moved.

| Capability | Service |
| --- | --- |
| Screenshots, screenshot streams and recordings | `com.apple.coredevice.screencaptureservice` |
| Display size and orientation | `com.apple.coredevice.deviceinfo` (`displayinfo`) |
| Touch, keyboard and buttons | `com.apple.coredevice.hid.indigo` |
| `rotate` | `com.apple.coredevice.devicecontrol` |
| Accessibility trees, point lookups, semantic press | `com.apple.accessibility.axAuditDaemon.remoteAXService` (DTX) |
| Native H.264 (`stream-video --format h264`, `record-video`) | `com.apple.coredevice.displayservice` |
| `settings` | `xcrun devicectl` |

## Supported and refused

Supported: `list-devices`, `doctor`, `screenshot`, `describe-ui` (including `--point`), `tap` by coordinates or `--id`/`--label`/`--value` with polling, `tap --semantic-press` on a native checkbox, `swipe`, `drag`, `draw`, `gesture` presets and coordinate gestures, `touch --down --up`, `type`, `key`, `key-sequence`, `key-combo`, `button home|lock|siri`, `batch` (which can hold a contact across steps and releases it on exit), `rotate`, `split-view` on an iPhone Duo, `stream-video` (`mjpeg`, `raw`, `ffmpeg`, `bgra`, `h264`), `record-video` (the device's own stream, or from screenshots with `--fps`, `--quality` or `--scale`) and `settings` apart from the status bar.

Refused with `unsupportedOnDevice`: agent mode, `--input-mode selected` and the screen options, `displays`, `shutdown`, `hinge`, `clipboard`, `slider`, `button side-button` and `apple-pay`, the `swipe-from-right-edge` preset, and a standalone `touch` without both `--down` and `--up`. `settings status-bar` fails with `settingUnsupported`. The left-edge preset is unavailable upside down.

## Orientation

The digitizer takes points normalized to the device-portrait frame: the display's current mode size, with its axes swapped when the native orientation is `rot90` or `rot270`, divided by the UI scale. The interface rotation is `(currentOrientation + nativeOrientation) mod 360`; on an iPhone (native `rot0`) that is `currentOrientation` alone. On panels whose native orientation is not `rot0`, such as the iPad Pro's `rot270`, every touch, point lookup and screenshot video first compares the device's reported orientation with the display and returns `displayOrientationMismatch` without input when they disagree, because an iPad can keep reporting its previous display orientation after a software rotation. `rotate` needs Orientation Lock off (otherwise `rotationLocked`) and succeeds only when the display reaches the orientation the device reports; it returns `rotationUnconfirmed` once the display has stood still for 2.5 seconds without reaching it, for example when an iPhone is asked to turn upside down.

## iPhone Duo

A Duo reports two built-in displays. `primary` stays on the outer one whichever is lit; `active` marks the one in use. AXe reads the display report before every touch, tree read, screenshot and video start, takes the active display and names it in the request: the digitizer `target` is its `displayId`, the screenshot's `displayUniqueID` is its `uniqueId`, and the native stream asks for its `displayId`. A device with one built-in display is still sent `target` 0 and no display ID.

Measured on an iPhone Duo on iOS 27.3, open, with v2.2.0, which named no display: the screenshot was the outer display, black; a touch sent with the inner display's geometry and `target` 0 did nothing on the inner screen; the native stream, asked for the outer display, sent no frames. With the active display named, the screenshot is the inner screen (2853 × 2007 in landscape), the same touch lands, and the native stream carries the inner screen.

- When the report has neither or both displays active, as a Duo simulator's has while it folds, commands fail with `screenChanged`. A display snapshot taken before a fold does not equal one taken after it, and a held contact, a tap from an earlier tree read and a recording all compare the two and stop with `screenChanged`. On the device, a recording of the inner screen stopped that way when the Duo was closed, and the next screenshot, tree read and `tap --label` used the outer screen. A recording that stops this way is not saved.
- The inner display reports a mode size of 2007 × 2853 and a native size of 1878 × 2670. Screenshots, accessibility frames and the digitizer use the mode size: 669 × 951 points.
- The accessibility tree's application frame is 669 × 951 in landscape as well; element frames are in the interface orientation.
- Split view puts two apps side by side on the inner screen, in landscape only and always split down the middle. The device's tree holds the app in the left pane, whichever pane was touched last or has the keyboard, and each app reports frames relative to its own pane, so the right pane's are 482 points too far left. A read on the inner screen therefore starts with a point lookup on the dividing line, three round trips of 30 to 80 ms each, and stops there unless it finds SpringBoard's `splitview-handle`. In split view SpringBoard names the applications on screen, and gives a card for one application's scene when an app has its attention; the card's frame is that pane, and it supplies the gap between a pane and the handle (4 pixels when there is no card). AXe reads each other application element by element, decides each one's pane by looking a few of its elements up in both panes, moves its frames by the pane's origin and lists the applications left first. An application is listed only when one of its first elements answers at its moved position with its own process, which keeps out an app that has just left the screen; when none can be placed the pushed tree is returned as it came. `describe-ui`, `describe-ui --point` and `tap --id`, `--label` and `--value` work in either pane; `tap --semantic-press` works in the left pane only. The second app costs about one round trip an element: Settings and Claude, 25 elements between them, took 3.7 s, and Claude beside a web page of 70 elements took 5.3 to 7.5 s, where the left app alone took 2.3 s.
- `split-view` reads the same handle. Its value is `Pinned` or `Not Pinned` and its custom actions arrange the halves: `Full Screen <app>` and `Dismiss <app>` for each app, left first, `Swap Positions`, `Pin Apps` or `Unpin Apps`, and `Switch Left` and `Switch Right`, which open an app switcher inside that half. `swap`, `full`, `home`, `pin` and `unpin` perform them: an action request for an element the pushed tree does not hold, admitted for that one command on a fresh tree. `left` and `right` are a touch stroke, the home gesture carried to one side, since there is no handle until the screen is split. With the home screen in one half iOS lists the handle's actions and ignores them, so `swap`, `full` and `home` are strokes then too. Each took 2 to 7 s on the device, most of it reading the handle before and after. The translator on the Mac keeps the first list of custom actions it read for an element, so AXe clears that before each read; without it the handle went on listing `Pin Apps` after it was pinned.
- A stroke from the bottom edge needs the edge named in each touch, or iOS takes it as a touch on the app. In landscape with the camera on the right the bottom of the interface is the panel's right edge, value 4. It was unmapped before, and the bottom-edge preset was refused in that orientation.
- The device's tree carries a link's address as an `NSURL`, which the Mac's decoder for these replies refuses, so a screen with a web link in it failed with "invalid accessibility tree archive" (Claude showing links, X showing a web page). AXe replaces each with its address as text before decoding.
- A recording of the inner screen from screenshots (`record-video --fps`) reached 1.2 to 2.3 fps at full size (2852 × 2006). `record-video` alone reached 56 fps: the native H.264 stream, 1408 × 2016 in the panel's native orientation, saved with a transform that plays it upright at 2016 × 1408.
- `hinge` and `displays` stay simulator-only.

## iPad windows

On an iPad an app is a window that can be anywhere on screen, and it reports its frames from its own window's corner with the window's size as its application frame. This was measured on the iPad simulator (iPadOS 27.3); no physical iPad has been read this way yet. SpringBoard's scene card for the app, the same attribute the iPhone Duo's split view uses, has the window's rectangle on screen. On a device the read hit-tests the status bar to reach SpringBoard, asks for the card, takes it for the pushed app's when it has the window's size, moves the tree by the card's origin and keeps the move only when one of the app's controls answers a hit test at its new place. Anything that does not fit, or any failed request, returns the pushed tree unchanged, so a device that behaves differently reads as it did before. Other windows on screen are not added on a device, and `axe split-view` is refused on a physical iPad: its window menus have been driven on the simulator only.

## Native recording

`record-video` starts the same display stream as `stream-video --format h264` and writes its pictures into an MP4 as they arrive, without decoding or encoding them. The movie starts at the first keyframe that carries its parameter sets; each picture is stored with the time it arrived, and pictures between keyframes are marked as such. The stream keeps the panel's native orientation, so the movie carries a rotation that plays it upright for the interface orientation at the start. Measured on an iPhone Duo's inner screen in landscape: 393 pictures in 6.95 s, 56 a second, in a 177 KB file, against 16 pictures at 2.3 a second from screenshots. The file is finished and in place as soon as recording stops; the command then waits for the device to end the stream, 19.6 s in that run. `--fps`, `--quality` or `--scale` choose the screenshot recording, which those options belong to; a stream that cannot start says so. Rotating or folding the device during a native recording is not handled: the stream follows the display it started on.

## Known limitations

- The device sends one native display stream at a time. Native H.264 and Xcode Device Hub's screen view replace each other's stream, and AXe then exits with `deviceStreamReplaced`. Screenshots, screenshot streams, recording, reads and input work alongside Device Hub.
- Native H.264 frames keep the panel's native orientation. AXe passes them through and states on stderr how many degrees clockwise to rotate them. Stopping waits for the session to disappear, which can take about 20 seconds.
- Status bar overrides are simulator-only.
- Devices with native `rot90` or `rot180` panels follow the orientation rule but are untested.
- The lock button needs `--allow-lock`, and a person must unlock the device again.
- If a modal alert blocks the accessibility tree, close it on the device and read again.
- `type` sends up to 256 UTF-8 bytes per command with the US key layout; focus the field on the device first.

## Device test suite

```sh
DEVELOPER_DIR=/absolute/path/to/Xcode.app/Contents/Developer make e2e-devices
```

The suite is opt-in and exits 1 before building when no physical iPhone or iPad is paired. It installs the Playground on each device and reads every result back from the device; see [Playground testing](playground-testing.md#physical-devices) for the checks, environment variables and what it does not cover. Unit tests in `Tests/PhysicalDeviceFixtureTests.swift` cover both CoreDevice JSON shapes, readiness states, the RemoteXPC codec and the orientation rule without hardware.
