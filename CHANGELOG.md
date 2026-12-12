# Changelog

All notable changes to the AXe iOS testing framework will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- The AXe Mirror app can restart the Mac's simulator service for a simulator that restarting did not bring back. When a simulator restarted from the app stops answering again, the banner offers Restart Simulator Service under Restart Simulator; when a restart does not finish, or the simulator will not stop even when forced, the problem card offers it in place of Restart Simulator. The app asks first, because the Mac's `CoreSimulatorService` is killed and started again and every simulator on the Mac shuts down with it. The host then boots and opens the simulator again, tells any other viewer why its simulator went, and prints `simulatorServiceRestarted`. It needs this AXe on the Mac and this app; an older app is offered Try Again in its place.
- `axe doctor` checks that CoreDevice on the Mac answers for a physical device, and `--restart-device-service` restarts it when it does not. macOS's `CoreDeviceService` can stop answering for a device it still lists as connected, so that every device command fails or times out until the service is restarted. Doctor now reports that first, as `Mac device service: blocked` with code `deviceServiceUnresponsive` and the command that fixes it, where it used to stop with devicectl's own error. With the flag it restarts the service, waits up to 30 seconds for the device to connect again and reports as usual; the flag does nothing when the service answers. Xcode and Device Hub reconnect by themselves, and whatever another tool is doing with a device is cut off. A device's doctor report has one more check, first in the list.
- `axe settings set --hardware-keyboard on|off` connects or disconnects the Mac's keyboard as a simulator's hardware keyboard, the switch Device Hub shows. With it off, a text field that takes focus brings up the software keyboard. The simulator takes the setting but does not report it, so `settings show` leaves it out and `set` prints it only when it changed it. A physical device has no such switch and is refused with `unsupportedOnDevice`.
- `axe remote --web` serves each build as a web page, to install from Safari when the AXe Mirror app is not there to install from: a first install, or a copy iOS will not replace. The pages are a list of the builds and a page for each, with its notes, details and an Install button, served on the Mac itself at `127.0.0.1:48174` (`--web-port`). iOS installs only from an HTTPS address it trusts, so whatever makes the Mac reachable from the device stands in front of that port, and `--web-url <address>` (or `AXE_MIRROR_WEB_URL`) tells AXe the address the pages have there; AXe does not set the proxy up or know which one it is. While a host serves the pages, `axe remote build`, `publish` and `builds --json` give each build's `page_url`, and `builds --json` gives `web_url` for the list. The list of builds in the app is unchanged.
- Builds can be published in groups, so that several lines of work on one app do not shuffle their builds together. `axe remote build` and `publish` take `--group <name>` and `--group-description <a line>`: the builds of one feature, branch or agent. The AXe Mirror app lists an app's builds under their groups, each with its name, what it is about and how many builds it has, the groups in the order of their newest build, and the builds in no group under Other builds. A group shows its newest three builds, and a row under them opens all of them on a screen of their own. A menu over the groups orders them by name instead of by their newest build, and the app remembers which. A build's own screen says which group it is in. An app with no build in a group has the one list it always had. `axe remote builds --group <id> "<name>" ["<description>"]` puts a published build in a group, or with an empty name takes it out; `builds --json` and the publishing commands print `group` and `group_description`, the plain list shows the group beside the build, and the build's web page lists it. `builds --keep <n>` now keeps the newest n of each group, and of an app's builds in no group, so one line of work does not push another's builds out. A group exists while it has a build: there is nothing else to create or remove. An AXe Mirror app from before groups reads the same list and shows it as it always did, by time.
- The AXe Mirror app can cancel a build while it is coming from the Mac, and says how it is going. The build's screen shows how much has arrived, of how much, the share and the speed ("131 MB of 312 MB", "41% · 4.2 MB/s"), with Cancel; holding the build or its app down in a list offers Cancel Download. Cancel removes what had arrived. Before, a fetch could not be stopped once it had started, and showed a percentage only.
- The AXe Mirror app checks the device's storage before it fetches a build. An install needs room for the copy the app fetches, the copy iOS takes from it and the app unpacked: a build that cannot fit is refused, with what it needs and what the device has. A download of more than 250 MB, or an install that would leave less than 1 GB free, is asked about first, with the sizes.
- `axe remote build` and `publish` measure what the app takes on a device once installed (its bundle, each file rounded up to a 4,096-byte block) and keep it with the build as `installed_size_bytes`, which `builds --json` and the publishing commands print. The AXe Mirror app and the build's web page list it beside the download size. A build published before has none; the app then counts the download's own size as the least the app can take.
- Simulator commands can work in a CoreSimulator device set other than the default one, as `xcrun simctl --set <path>` does. Pass `--device-set <path>`, or set `AXE_DEVICE_SET_PATH` once for a whole session; the flag wins. Finding the simulator, reading its UI, input, screenshots, video, `batch`, `serve`, agent mode and `shutdown` all use that set, and so does `axe remote`: the app lists, opens, boots and creates simulators in it. Without either nothing changes. A path that is not a directory is refused. `settings` and `clipboard copy` work in the default set only and say so when `AXE_DEVICE_SET_PATH` is set ([#107](https://github.com/cameroncooke/AXe/issues/107)).
- `axe split-view` arranges two apps side by side on an iPhone Duo's inner screen, on the simulator and on a physical Duo. `left` and `right` snap the app on screen to that half, as the home gesture carried to one side does by hand; the other half shows the home screen and the next app opened fills it. With the screen split, `swap` exchanges the halves, `full left|right` gives one app the whole screen again, `home left|right` sends a half back to the home screen, `pin` joins the two apps so that they leave and come back together (holding the bar between them, by hand) and `unpin` separates them. These use the actions iOS gives its own split-view divider, and the matching gestures when one half shows the home screen, where iOS ignores those actions. Each command waits until the screen shows the result and prints it, as `status` does: `Split view: Settings | Reminders (pinned)`, `Split view: home screen | Settings` or `No split view`; JSON `{split, pinned, left?, right?}`. On the simulator a command takes 0.2 s, or 4 s when it is a gesture; on a device 2 to 7 s. Plain input works in either half; scroll presets there need `--inside-id` or `--inside-label`, because the middle of the screen is the bar between the apps, and `slider` works in the left half only.
- `axe split-view` on an iPad simulator (iPadOS 27), where apps are windows. `left` and `right` tile the one app on screen to that half through its window menu, `swap` exchanges two tiled windows, `full left|right` gives one the whole screen and minimises the other, and `status` names the window tiled to each side. `home`, `pin` and `unpin` belong to the iPhone Duo and are refused. A physical iPad is not supported yet.

- Agent mode works in both halves of an iPhone Duo's split view, on the simulator. A capture with no `--expected-pid` holds the frontmost app as before and now names both halves in `capture.splitView`, with each app's PID. `describe-ui --agent --expected-pid <PID>` captures the other half's app, and every ref from that capture acts there: `tap`, `type`, `swipe`, `drag`, `touch`, the key commands, `gesture double-tap` and `pinch`, `slider`, `tap --semantic-press` and `batch`. A half that shows the home screen can be captured by SpringBoard's PID, which gives its icons as refs. Before, a capture of the right half's app was refused with `observationFailed`, and an app that was frontmost in the right half, with the home screen on the left, had every ref tap refused with `targetCovered`.
- `rotate left|right` turns an ordinary iPhone or iPad simulator, as Simulator's Rotate menu does, and waits for the screen to follow. It was for the iPhone Duo and physical devices only. An app that does not take the orientation keeps the screen as it was, which fails with `rotationUnconfirmed`.
- Agent mode reaches an app in either of two tiled windows on an iPad simulator. iPadOS counts the left window's app as the frontmost one, so `describe-ui --agent --expected-pid <PID>` on the right window's app failed with `observationFailed` and no agent command could act there. A capture by PID now holds that app, with its rows where they are on screen, and every ref action goes to it. Checked on an iPad Air 11-inch simulator (iPadOS 27.3) with the Playground in the right window beside Settings: 21 of 21 agent actions, where the capture failed before.
- Agent mode works on a physical iPhone or iPad. `--agent` on `describe-ui`, `tap`, `type`, `swipe`, `drag`, `key`, `key-combo`, `key-sequence`, `slider`, `touch`, `gesture double-tap`, `gesture pinch` and `batch` takes a hardware UDID and gives the same captures, refs, refusals and replies as on a simulator, in either half of an iPhone Duo's split view. Three things differ on a device: its accessibility tree lists an app's accessibility elements without the views that hold them, so a capture has one scroll area per app; a ref names an element by its type, ID and label, because the device numbers its elements afresh in every read; and a read takes 1.3 to 2.1 seconds, so a capture takes about 3.5 seconds and an action 5 to 7. `--web` is refused there. Checked on an iPhone Duo (iOS 27.3) and an iPad Pro (iPadOS 27.2) against the Playground's own record of what it received.
- `slider` works on a physical device, plain and with `--agent`, in either half of split view. It drags the knob with one held finger and reads the slider's value from the device after each move: on an iPhone Duo's right half 60 gave 59.55, 30 gave 29.87, 80 gave 79.82 and 40 gave 40.06, each in one touch and 8 to 10 seconds; an iPad Pro takes about 15. A device slider's value follows the finger several touch events late, so the finger closes on each stopping point in a few small moves before the value is read.
- `tap --semantic-press --id <ID>` works on a simulator without `--input-mode selected`, as it does on a physical device.
- `displays` shows a physical device's screen in use: its size in points, scale, orientation, and `outer` or `inner` on an iPhone Duo.
- `gesture <preset> --inside-id` and `--inside-label` work on a physical device. The preset is laid out inside the named accessibility element, or inside an app named by its label; a device's tree has no scroll views to name.
- `gesture swipe-from-right-edge` works on a physical device, and `swipe-from-left-edge` with the device upside down. The digitizer numbers the panel's own edges, so the one measured for the bottom-edge stroke in landscape fills in the rest; these two are not measured.
- `AXE_DEVICE_TRACE=<file>` makes the physical-device broker append one line for every step it takes, with the step's time.

### Changed

- Typing on a physical device no longer waits 30 ms between keys. A 229-character line that took 20 seconds takes about one, and was exact in every one of 12 runs on an iPad Pro by cable and an iPhone Duo over Wi-Fi. `key-sequence` and `key-combo` send their keys the same way.
- `tap --label` and `--value` choose their element on a physical device as they do on a simulator. A label that a caption and one control share now means the control, where a device refused it with `ambiguousElement`, and a switch drawn across a row is touched at the switch, at the row's trailing end. A label two controls share is still refused.
- Split view on a physical iPhone Duo reads faster. The app in the right half, which iOS does not send, was read one element at a time, about 70 ms each; its elements are now asked for a level at a time, so the Playground's controls page in that half took 0.29 s instead of 1.5 s and Settings 0.18 s instead of 0.9 s. Placing the two apps also takes 8 fewer round trips, so a left-half agent capture takes 2.4 s instead of 3.0. `AXE_LIVE_BATCH=off` goes back to one element at a time.
- Agent mode on a physical device waits less. A command that followed no input in the last 25 seconds spent 0.75 to 0.9 s reading the device's readiness before anything else; that read now runs beside the command's own screen read, and no input or answer goes before it has passed. An iPad read no longer asks SpringBoard where a full-screen app's window is (0.45 s a read). On an iPad Pro (iPadOS 27.2.1), each command alone: an agent capture 3.8 s to 2.6 s, a ref tap 6.2 s to 5.4 s, `type --focus` 15.5 s to 11–13 s, plain `tap --id` 3.1 s to 2.7 s. A device read itself, 1.3 s on an iPhone and 2.4 s on an iPad, is the device's own work and is unchanged, and an agent action still reads twice: before its input, to check the screen, and after it, for the capture it returns.
- A physical iPad whose display report lags behind a rotation no longer refuses every touch with `displayOrientationMismatch` until it is turned by hand. When the device orientation and the display disagree, AXe reads the screen once and takes the orientation a full-screen app shows; a window, or two landscapes it cannot tell apart, still refuse. Seen on an iPad Pro on a keyboard case after simulated rotations; coordinate taps and the plain and agent input checks there now work.
- `record-video` on a physical device now records the device's own H.264 stream, without encoding it again: 56 frames a second on an iPhone Duo's inner screen, where the recording built from screenshots reached about 2, and seven seconds took 177 KB. The device chooses the size (2016 × 1408 there, where a screenshot is 2853 × 2007) and the movie plays upright. After Ctrl+C the file is complete at once while the command returns when the device has ended its stream, up to 20 seconds later. `--fps`, `--quality` or `--scale` record from screenshots as before. Like native `stream-video`, the device's stream cannot run beside Device Hub's screen view; the error then says to pass `--fps`.
- `batch` on an iOS 27 simulator now sends its input through the same background input service as a single command, on the one connection that service keeps open, where it opened a connection of its own for every run. A batch no longer pays for opening that connection or for keeping it open while the simulator takes the last input: on iOS 27.3 five taps took 3.06 s in v2.2.0 and now take 0.35 s, and typing 15 characters then tapping took 1.32 s and now takes 0.25 s. It also stops a long session slowing the simulator down. The simulator's `dtuhidd` keeps a listener for every input connection it has had since it booted, so each new connection takes longer to set up than the last: after 300 batches in one boot a new connection took about 150 ms, and it now takes about 10 ms because those 300 batches opened 2 connections, not 300. Like a single command, a batch starts `dtuhidd` and the input service when they are not running, and is refused as busy while another command is sending input. A failed batch ends its message with "Input was not repeated.", as it already did on the iPhone Duo, whose batches take the same route now. A simulator on an earlier runtime keeps a connection of the batch's own.
- A batch that keeps its own connection, on a simulator before iOS 27, no longer waits about 0.4 s after every step when that simulator's input goes through `dtuhidd`, as it does while Device Hub shows it. That wait keeps the input connection open so the simulator can take the last input before `axe` disconnects. A batch keeps one connection for all its steps, so it now waits once, after the last step, and only for what is left of the 0.4 s since the last input. Five taps took 2.86 s and now take 1.17 s on iOS 26.5; a tap, a `sleep 0.5` and 449 typed characters took 3.5 s and now take 1.5 s. Steps follow each other about 0.4 s sooner, so a batch that relied on that gap for the app to catch up needs a `sleep` step or `--wait-timeout`. A press split over a `touch --down` step and a `touch --up` step is no longer stretched by the wait: with `sleep 0.2` between them it lasted about 0.77 s and now lasts about 0.34 s. A failed step still waits before `axe` exits, so the steps before it are delivered. Simulators without `dtuhidd` are unchanged.
- An interior `slider` value on a simulator takes about two seconds less. Its six reads of the slider's geometry and pickup point each started a process of their own, about 0.5 s apiece; they now run in one process, which is still gone before the touch goes down, and the reads no longer write their progress to disk for every element. On the iPhone Duo simulator (iOS 27.3) `slider --agent --value` went from 11.4 s to 9.5 s. Under load, where each process start cost far more, the command ran out of its 15 seconds.
- `AXE_TIMING=1` lists the phases of an interior slider value under `agent.input`: the reads, the engagement, each feedback path and its settle, the release and the verification.

- Touches, hardware buttons and keys on a simulator before iOS 27 now go through the same background input service as on iOS 27: `tap`, `swipe`, `drag`, `draw`, gesture presets, a complete `touch`, `button`, `type`, `key`, `key-sequence`, `key-combo`, `batch`, and a press held across two commands with `touch --down` and `touch --up`. The command used to open the simulator's input itself every time and work out the screen's orientation on its own. The service keeps the input open between commands and checks the screen before every event, as agent mode on these runtimes already did. On Xcode 26 a repeat tap took about 0.5 s and now takes 0.24 s; the first one, which starts the service, takes 0.6 s. With an iOS 26.5 simulator on Xcode 27 a key took 0.19 to 0.23 s and now takes 0.14 to 0.18 s. A batch runs its steps on the service's connection: on iOS 26.5 three taps by ID took 1.56 s and take 0.46 s, and a focus, type and edit 2.3 s and 1.25 s. A press split over `touch --down`, a wait of 0.8 s and `touch --up` took about 2.3 s and takes 1.25 s; the service holds the finger between the two commands, as it already did on the iPhone Duo. That also applies to an iPhone or iPad on iOS 27: a selected command sent while such a finger is down is now refused before any input (`rejectedBeforeInput`, `busy`), where it was refused with `failedNoReplay`. Two things change on these runtimes, to what iOS 27 already did. A point outside the screen is refused before any input (`rejectedBeforeInput`, "The point is outside the 402x874 screen."), where `tap -x 900 -y 100` on an iOS 26.5 iPhone was sent and reported success; gesture presets are laid out on the measured screen, so `--screen-width` or `--screen-height` larger than it is refused the same way. And `batch --continue-on-error` stops at a step that changed the screen or failed partway through its input on every simulator, as it did on the iPhone Duo; other failed steps are still skipped past.
- `axe agent` sends its taps, typing and scrolls through the same background input service as the plain commands, on every simulator, instead of opening the simulator's input itself and working out the screen's orientation from its tree. A seven-action run on the Playground took 9.2 to 10 s and takes 6.1 to 7.1 s, on iOS 26.5 and iOS 27.3, the iPhone Duo included. The loop reads the screen sooner after each action, so it now and then asks the model again about a screen that was still changing: 9 or 10 model requests for those 7 actions, against 8.
- `slider --label` sends its drag through the background input service too, with the same steps and rests; the slider is still found by its label on this side.
- An iOS 27 simulator in the first seconds after it boots, before `dtuhidd` runs, takes plain input through the background input service too, which sends it through Indigo there as the command used to itself. Once the boot is 10 seconds old the service starts `dtuhidd` and later input takes its retained connection, as it did when a command started it. On a freshly booted iPad the first `tap --id` took 3.9 s and takes 1.2 s; taps afterwards take 0.07 to 0.09 s either way.
- Every plain simulator input now goes through the background input service, and AXe's other simulator input routes are gone: commands that opened the simulator's input themselves, a batch with a connection of its own, the older service that held a `touch --down` until `touch --up`, and the orientation probe that read the accessibility tree and, when that was not enough, a screenshot to tell a turned simulator from an app shown sideways in portrait. That is about 2,000 lines less, and each input kind has one path to test. A simulator whose device type has no profile AXe can read is refused before any input with `inputUnavailable`; every device type that ships with Xcode has one.

### Fixed

- The AXe Mirror app says when iOS does not come for a build it was offered. iOS fetches a build's manifest from the app before it asks whether to install; when it never did, there was no question and the app said "Confirm when iOS asks" for five seconds and then nothing. After 12 seconds with nothing fetched the build's screen now says so, with Try Again, which offers the copy the device already holds: "iOS did not come for the build" when iOS never connected, and "iOS would not take the build from this device" when it connected and hung up before asking for anything, which is what it does when it does not trust the Mac's certificate. The app also asks its own server whether it still answers before each hand-over, and starts a new one if iOS closed it while the app was suspended; a server that will not start, which was passed over in silence, is said too.
- A build fetch in the AXe Mirror app that fails part-way carries on from where it stopped. When the Mac stopped sending, or said it could not send a piece, what had arrived was deleted and Try Again started from nothing. It is now kept while the Mac still offers the build, Try Again asks for the rest, and the whole file is checked against the build's digest at the end as before. A fetch cut short by the app closing is carried on by the next Install of that build, and parts of builds the Mac no longer offers are removed when the app next connects.
- An install failure in the AXe Mirror app is said for the build it happened to. On the list of an app's builds it showed for every app's failure, with nothing to say which build it was about, so it read as the failure of whichever build was being looked at. It now shows on that build's own screen, on its own app's list and on the list of all apps, and on a list it names the build.
- `swipe --agent --ref --distance` is now a fraction of the element's width or height, as its help says. It was a fraction of what is left after the 15% kept clear at each edge, so `--distance 0.7` across a 393 point wide Home screen moved the finger 193 points, under half the width, and the page fell back. It now moves 275 points and the page turns (iPhone 16 simulator, iOS 27.3). The stroke still stays clear of the edges, so 0.7 and above are usually the same stroke, and the default of 1 is unchanged. A distance below 0.7 now moves further than it did: 0.5 crosses half the element where it crossed 35% of it.
- Agent mode can type into a focused text area. After a tap on Safari's address field on iOS 27 the focused field is an unnamed `TextArea` holding the URL, not the `TextField` "Address" that was tapped, and its row offered no `typeText`, so an agent could only press the on-screen keys one by one. A focused `TextArea` now takes `type`, `key`, `key-combo` and `key-sequence` as its own native object, never by an ID or a label. On an iPhone 16 simulator (iOS 27.3), tap then type went from 0 of 3 to 3 of 3; iOS 26.5, where the field stays a `TextField`, is unchanged.
- `type --agent --focus` types into the field an app puts in place of the one it tapped. Safari on iOS 27 swaps its address field for another as it takes focus, so the tap landed, the tapped field was gone from the next read, and `--focus` stopped with nothing typed. It now follows the swap when the tapped field is gone, the app had no focused text field before the tap and it has exactly one now, which offers `typeText`; in every other case it stops as before. On an iPhone 16 simulator (iOS 27.3), `--focus` on the address field went from 0 of 3 to 3 of 3, and 20 of 20 with Return and the page loading.
- Fixed `slider` and other held input failing on a busy Mac, and blocking the simulator afterwards. A slider value had 15 seconds (25 on a runtime before iOS 27) and stopped part-way when the move needed longer; while several simulators were booting the same moves took 13 to 27 seconds. It now has 30 seconds on every route and runtime. Input held while the simulator's screen reading arrived more than 0.5 s late was stopped although nothing had changed (readings 0.51 to 0.57 s old); the limit is 1 s, and a change the readings carry still stops input at once. After such a stop, a release that had been sent and drained was counted as unconfirmed when either of the two reads that confirm it took more than 100 ms, and every later input command on that simulator was refused with "Device input is quarantined"; each read now has 1 s, inside 5 s for the whole release. A quarantine that follows a `slider` now records what could not be confirmed and what had stopped the slider.
- A `gesture` batch step that is not a preset, such as `double-tap`, is refused with a message that names it and points to presets; it always said pinch.
- Gesture presets on an iOS 26 iPad simulator, `--inside` and `--inside-id` among them, are laid out on the iPad's own screen. They took a 390 × 844 screen when the command sent the input itself, so the three scroll presets in the Playground missed on Xcode 26 and, in landscape on iOS 26.5 with Xcode 27, moved the page so that every later check failed. Now 23 of 23 plain checks pass in both orientations there.

- On Xcode 26, `slider --value` sets a value between the ends exactly. An iOS 26 simulator took an older drag planned from the slider's frame with no read-back, which landed up to 1.8 points off on an iPad and failed the value check; it now uses the same feedback route as iOS 27 and agent mode, which landed within 0.03. On these runtimes the slider has 25 seconds instead of 15, because each read is slower: an 80-point move takes 16 to 18 s.
- On Xcode 26, `rotate` now confirms a turn, `displays` reports landscape, and agent mode works in landscape on an iPhone or iPad simulator. An iOS 26 simulator's screen was always described as upright, so a turn was never confirmed, and every agent action in landscape was refused with `targetCovered` or `displayChanged`. The screen now turns as SimulatorKit reports the UI orientation, which plain input already used, and agent input on these runtimes turns each point back to portrait for the older Indigo touch route.
- An agent ref tap on a control that a pinned toolbar, the keyboard or another view hides was refused with `displayChanged`, which sent an agent to capture again and be refused the same way. Nothing answers at the control's middle, so it is now `targetCovered`, whose message says to scroll the control into view or close what covers it.
- Fixed reading an ordinary iPhone or iPad simulator held in landscape. `describe-ui --point` took its point in the screen's portrait coordinates, so a point of the interface found another element: on an iPhone 18 Pro simulator a point inside one row returned a row 200 points below it, in v2.2.0 as well. Everything that looks an element up at a point was affected, `swipe --until-id` and the scroll presets' `--until-label` among them. AXe now reads a quarter-turned simulator through its measured display, as it reads an iPhone Duo.
- Fixed an iPad simulator in landscape, where apps are windows as in portrait. An app in a window was read as if it started at the screen's corner, so `tap --id`, `--label` and `--value` missed, and `split-view` could not find a window's controls. SpringBoard reports its window cards and menus in portrait there; they are now turned, and `split-view left`, `right`, `swap`, `full` and `status` work in landscape.
- Fixed a plain `record-video` of an iPhone Duo simulator. It was built from the simulator's default screenshot, which on a Duo is always the inner screen in the panel's own shape: a closed Duo's movie showed the inner screen, which is dark, and an open Duo's in landscape lay on its side. It now records the lit screen, upright, from that screen's own surface, follows a fold or a turn within a quarter of a second, and holds no input lock, so commands sent while it records are accepted. At `--fps 30` it reached 25 frames a second on the outer screen. `--follow-active-display` and `--screen-id` are unchanged: they measure the simulator around every frame under the input lock, reached 1.5 frames a second in the same test, and had 5 of 6 taps sent meanwhile refused as busy.
- A failed plain `record-video` printed "The operation couldn't be completed" in place of its reason.
- `screenshot` on a physical device with one built-in display no longer asks the device which display is active before every capture. The first screenshot of a device asks and remembers the answer; an iPhone Duo is asked every time.
- Fixed `gesture swipe-from-bottom-edge` on a simulator with the DTUHID touch service (iOS 27): it swiped inside the app and the app stayed on screen, in portrait and in landscape. A touch counts as coming from the edge only on a connection opened for that edge, so the preset now uses one of its own, starts on the edge itself and sends the app home, as it does on a physical device. On a physical iPhone Duo in landscape the preset was refused, because the bottom edge had no value in that orientation; it has one now.
- Fixed reading an iPad whose app is in a window that does not start at the screen's corner, on the simulator. An app in a window reports every position from its own window's corner, so `describe-ui` gave positions that were not where the controls are, and `tap --id`, `--label` and `--value` tapped the wrong place: a button on screen at (213, 401) was reported at (24, 248) for a window whose corner was at (189, 153). AXe now asks SpringBoard where each window is and moves the positions there; the application's frame is its window's, and every app window on screen is listed, the frontmost first. A window that fills the screen reads as before. The same correction is made for the frontmost window on a physical iPad, where it has not been measured yet and is dropped whenever the device's answers do not fit.
- Fixed an app that was opened beside another, in an iPhone Duo's split view or as a second iPad window, coming back from `describe-ui` as an application with nothing in it. An app launched after the simulator's accessibility was last prepared has none until it is prepared again; AXe now does that when one of several applications is empty.
- Fixed a physical iPhone Duo with its inner screen open. AXe always used the display the device marks as primary, which on a Duo is the outer one even while it is off. `screenshot`, the screenshot streams and `record-video` captured the outer screen, black; `tap --id`, `--label` and `--value` were refused, because the elements were checked against the outer screen's size, and coordinate input was measured against that size and sent to the outer screen; `stream-video --format h264` received no frames. Every command now reads which built-in display is active and names it to the device, so screenshots, video, reads and input all follow the screen in use, closed or open, and fail with `screenChanged` when the device reports no single active display, as it can while folding. Devices with one built-in display are sent what they were sent before.
- Fixed reading an iPhone Duo in split view, where two apps share the inner screen, on the simulator and on a physical device. iOS reports the left half's app as the one at the front, whichever half was touched last, and each app reports positions relative to its own half. So the right half's app was missing from `describe-ui`, `tap --id`, `--label` and `--value` could not reach it, and a point lookup over it found nothing on a device and an element 482 points out of place on the simulator. AXe now asks SpringBoard which apps are on screen and where the halves are, reads each app, and moves its positions to where its half is. `describe-ui` lists both apps as two applications, the left one first, and point lookups and taps by ID, label or value work in either half. An ID or label that both apps use is ambiguous, as it is within one app. When the halves are swapped, iOS makes a new window for an app that supports several and goes on listing the old one, every control a second time at the same place; AXe leaves out an app's windows that no hit test reaches. Agent mode still reads the left app only, and `tap --semantic-press` on a device works in the left half only. On the simulator a read of two apps took 0.28 s against 0.19 s for one. On a device the second app is read an element at a time, about 50 ms each: Claude beside a 70-element web page took 5 to 7 s where the left app alone took 2.3 s. A read with no split view makes three short extra requests on the Duo's inner screen and none anywhere else.
- Fixed reading a physical device's screen when it shows a web link. The device sends the link's address as a URL object, which the decoder for those replies refuses, so `describe-ui` and every tap by ID or label failed with "The device returned an invalid accessibility tree archive", in v2.2.0 as well. Seen with Claude showing links and with X showing a web page. The addresses are now read as text.
- Fixed `gesture swipe-from-bottom-edge` on a physical device held in landscape with the camera on the right, which was refused with `unsupportedOnDevice`. The bottom of the screen is the panel's right edge in that orientation, and AXe had no value for it.
- Fixed `tap`, `touch`, `swipe`, `drag`, `draw`, `slider` and the matching batch steps leaving screen callbacks registered in the simulator's render server each time they read the simulator's orientation. With Xcode 27.2 and earlier the render server retried every one of them on each changed frame after `axe` had exited, so a long run of taps against an animating app grew `SimRenderServer` without bound. The orientation is now read without registering anything ([#106](https://github.com/cameroncooke/AXe/issues/106)).
- Fixed typing on an input connection the simulator had not finished setting up, on a simulator whose input goes through `dtuhidd` (iOS 27). The background input service opens a connection for the first command or batch after a pause, and a batch on a simulator before iOS 27 opens one of its own for every run. Keys that arrived while the simulator was still setting that connection up could stall it, with two results. A tap sent after them could be ignored by iOS while `axe` reported success: a batch that typed and then tapped failed a step or two later, about 1 run in 100, in v2.2.0 as well. And on a simulator that had opened a few hundred connections since it booted, a long `type` as the first input failed with "DTUHID guest barrier timed out" with part of the text typed; as a single command that left input quarantined. `axe` now reads the Mac's log for the simulator's own report of the connection's set-up and holds the first key until it is done: a few tens of milliseconds on a fresh boot, more on a simulator that has slowed, and never past 0.8 s after the connection opened. If the log says the touchscreen was attached unusable, the touch is not sent and lost: a batch with its own connection sends it on a new one, and a command or batch that goes through the input service fails before sending it. A connection opened for a batch holds its first input of any kind the same way: a tap sent before the connection is set up lands only once it is, after the batch has read the screen for its next step, so a step that tapped what the first tap revealed failed on a simulator that had slowed. A single command holds only keys. The log is read only while a connection is being opened, and the reader stops as soon as the connection is set up. Reading the log needs an administrator account, as `log stream` does; without one, and on a runtime whose log does not report the set-up, the first input waits until 0.8 s after the connection opened instead, which makes the first batch or `type` after a pause up to 0.8 s slower.
- Fixed `axe remote` making no certificate for installing builds on a Mac whose name has 40 or more letters and digits: the certificate's name came out one character over what a certificate allows, and Install in the app failed with "openssl req failed". The name is now cut to fit. A Mac name with accented or non-Latin letters was written into the certificate garbled, and failed the same way from as few as 14 characters; it is now written as it is. A failure now says openssl's own reason.
- Fixed `touch --down --up`, alone or as a batch step, holding the press about 0.4 s longer than `--delay` on a simulator whose input goes through `dtuhidd`, as it does while Device Hub shows it. A wait that keeps the input connection open after each event came between the down and the up, so the default 0.1 s press lasted about 0.53 s and Safari took it as a long press. The press now lasts `--delay`, and the command returns about 0.4 s sooner. On a simulator without `dtuhidd` the press was about 0.14 s and is now about 0.11 s ([#108](https://github.com/cameroncooke/AXe/issues/108)).
- Fixed `slider` in the right half of an iPhone Duo's split view and in an iPad's right window, on the simulator. Plain `slider` was refused there with "slider works in the left pane only", and `slider --agent --value` failed with `inputIncomplete` although `--endpoint` worked: the reads that prepare the touch ran in a child process that asked for the frontmost application, which is the left one. They now keep to the slider's own app. Checked by the Playground's own record on the Duo simulator (iOS 27.3) in both halves, pinned and not, and with the home screen in the left half, and on an iPad Air 11-inch simulator (iPadOS 27.3) in both windows: plain and agent, an end of the range and values between.
- Fixed `slider` on a slider that gives no native value range, which failed with `unsupportedValueDomain`. The opacity slider of PencilKit's tool picker reports its value as "80%", a range of 0 to 0 and none of the scrubber geometry AXe reads. Such a slider, and any slider element whose value is a percentage or a number from 0 to 1, is now dragged along its frame: a press where the knob should be, one long move, the value read back, small corrections, and a last read after the release. The value is set to within half a percent, which for a slider that reports whole percentages is the one asked for; a value that cannot be reached fails and says what the slider reads. In plain, selected and agent mode, for `--endpoint` and `--value`; the receipt's `sliderValue` has `phase: "frameDrag"`. `slider --id Opacity --value 40` takes about 4 seconds.
- Fixed an interior `slider` value on a short slider, which failed with "Slider value stalled, reversed or passed the target". The value follows the touch a pixel at a time, and a slider under about 730 pixels long has no value within 0.07 % of some requests: in an iPad window 405 points wide, 75 lies 0.07003 % from the value on either side. The tolerance is now never less than just over half a pixel's worth of value, and the receipt gives the figure used.
- Fixed commands on a physical device connected over Wi-Fi timing out when nothing else was using the device. CoreDevice closes its tunnel to such a device about ten seconds after the last `devicectl` call, whatever AXe is still sending through it, and every request then went unanswered: reads failed after their whole time limit, `split-view` reported "did not respond in time" after it had acted, and a run of commands lost 38 seconds three times in four minutes. Xcode's Device Hub holds the tunnel while it is open, which hid this. AXe's device broker now keeps the tunnel open while it works, by running a `devicectl` command that waits; a device on a cable is unchanged.
- Fixed a read of a physical device's screen failing after 20 seconds with "did not send a complete accessibility tree" when the screen changed while the device was sending it, as it does while a switch animates after a press, or when a read followed another at once. The device sends nothing more on that subscription, so AXe now subscribes again inside the same read. A display report that gets no answer is asked again after 2 seconds.
- Fixed `tap --semantic-press` on a physical device in the right half of an iPhone Duo's split view, where it failed with "requires one visible, enabled AXCheckBox": the press was made from the tree the device pushes, which holds the left half's app only. A control in the other half is now found in the whole screen's read and pressed where the device finds it.
- Fixed `tap --id`, `--label` and `--value` on a physical device refusing a control with "Accessibility elements from different branches cover this point" whenever another element's frame also held the tap point. The tree does not say which is on top, so AXe now asks the device what is at the point and taps when it is the control.
- A plain command that the simulator's input helper refuses because it could not list the simulator's displays in time now says so ("Display enumeration timed out. No input was sent.") in place of "The input was refused.", and that helper stops after its reply so the next command starts a new one.
- Fixed a plain `tap --id`, `--label` or `--value` on a simulator tapping whatever covered the element and reporting success. Content scrolled under a navigation bar keeps its frame on the screen, so the tap went to the bar: on the Playground's controls page scrolled 222 points, `tap --id feature.tap` tapped the page's title and the counter did not change, in v2.2.0 as well. The command now looks up what is at the tap point before it sends anything, and taps only when the lookup finds the element, one of its own parts or something that holds it, by the rule `swipe --until-id` and `--until-label` already used to decide an element is on screen. When another element is there, such as a navigation bar, a popover's dismiss region or another app's alert, or nothing accessible answers there, it sends nothing and fails with `elementNotHittable`, naming what is in the way. A lookup that fails lets the tap through. `--hold`, `--count 2` and `--touches 2` on an element look too. A script that tapped an element to close a popover lying over it now gets that error: close the popover first. The read that finds the element now asks only for the attributes a tap uses, and the lookup reuses that read's measured screen, which more than pays for it: on iOS 27.3 simulators `tap --id` took 349 ms on an iPhone 18 Pro, 348 ms on an iPad Air and 390 ms on an iPhone Duo's inner screen in v2.2.0, and takes 320, 322 and 364 ms. Scroll-until reads the screen the same way. A physical device already looked when its tree showed another element over the point. `batch` steps reuse one read of the screen and do not look.
- Fixed `type --agent --focus` and a `batch --agent` type step failing on a text field that shares its accessibility ID with another field on screen, as the Notes fields of two Reminders rows do (both "Notes text view"). The row offered only `tap`, the command failed with `focusTypeStopped` or `batchStopped`, and the reply named receipts it did not have: no phases, `steps: []`, `stoppedAt: 1`. Such a field is now typed into through its own accessibility object, as a field with no ID already was. The refusals that remain say what happened: `fieldNotTypeable` when the ref is not a text field (a batch names the step, lists it as `rejectedBeforeInput` and returns a capture), `fieldNotFocused` when the focus tap was sent but the field did not take focus, and `focusTypeNotStarted` or `batchNotStarted`, which say nothing was sent, when the command could not be prepared.
- Fixed `swipe --agent --ref` on the Home screen, which never sent a swipe: the "Home screen icons" area failed with `swipePointReadFailed` or `pathIdentityChanged` wherever the swipe started. An icon answers for the gap beside it, a few points outside its own frame, and a start between icons answers with the page's icon container, which the tree lists under another type and with no size. The first is now accepted, because the tree already decides whether the element under the finger is inside the area, and the second is matched to the page by its icons. On the iPhone simulator (iOS 27.3) the area now pages left and right and opens Search with a swipe down. A swipe that starts on content another process draws, as a widget's scroll area does, is still refused, now with `swipeStartForeign` and a message that says so; a start the app does not answer for gives `swipePointNotReady` in place of `swipePointReadFailed`.
- Fixed `slider --agent` contradicting itself when it refused a slider before any touch. On the Home screen's page control, which is a slider whose value reads "Page 1 of 2", `slider --endpoint minimum` failed with `inputIncomplete`, "The input started but did not finish. Do not repeat it", beside a receipt of `failedBeforeInput`, `notStarted` and 0 events, and gave "The slider operation returned a diagnostic" as the reason. A slider change that sent nothing now fails with `sliderUnavailable` and says nothing was sent; for a control with no value AXe can read as a number or a percentage, the message and `action.sliderValue.reason` say that, and the message says to use the gesture the control takes. A slider failure after input began is `inputIncomplete` as before. A page control still gets a `sliderEndpoint` row: a row has never shown that a slider has a numeric range, which the request checks.
- Fixed a tap on an empty text field being refused with `targetCovered` when the app lists the field's placeholder as a text element of its own. The Notes field of a Reminders row can list "Add Note" twice, inside the field and beside it, a twentieth of a point off the field's frame, and the element at the field's centre is then that text and not the field. `tap --agent --ref`, `type --agent --focus` and a `batch --agent` type step with `focus` all sent nothing, in v2.2.0 as well; a coordinate tap was the only way in. The placeholder now counts as the field when the field is empty, the screen lists the same text once inside the field, and every other copy sits directly beside it. Any other text over a field still covers it, and so does the same text over a field that has something in it. Reminders does not always list the placeholder: on rows where it does not, the tap already worked, which is why the same command could pass on one row and fail on the next.
- Fixed a read of the screen that reaches an app in the first moments of a cold launch finding an empty tree and never recovering: eight attempts over 4.6 s all came back empty and the read failed (`observationFailed` from `describe-ui --agent`), although the app was ready about a second in. On an iOS 27 simulator AXe switches app accessibility on for a moment when it finds an empty tree, an app that has only just started misses that moment, and AXe did it once per read. It now does it after every empty attempt. Settings opened cold from its Home screen icon now answers 1.6 to 2.5 s into such a read (iPhone, iOS 27.3).
- Fixed an agent action that opens an app returning SpringBoard's screen in place of the app's. For about a second after a tap on an app icon, or on the button of a system alert shown over an app, iOS still names SpringBoard as the app in front, and the capture in the reply was read in that second: its rows were SpringBoard's (`SBSwitcherWindow:Main` and little else), under SpringBoard's PID, with nothing of the app to act on. Answering Reminders' contacts alert did this on every run; an app icon gave the same, or no capture and a next step to run `describe-ui`. The reply now waits for the app: when the capture is SpringBoard showing nothing to press but one full-screen app, or the read is refused because another app came to the front, AXe reads again for whichever app is in front, for up to about 3 s, and returns that capture with the app's PID and refs. The reply takes as long as iOS does: 2.2 to 2.6 s after the alert, 1 to 2 s for an app that was already running, 3 to 4 s for a cold launch (iPhone, iOS 27.3). If no app answers in time the reply is as before, and a capture that is still SpringBoard's says so in `nextSteps`. `--expected-pid`, split view and `batch` are unchanged: they stay with the app that was acted on.

## [v2.2.0] - 2026-11-25

### One command for your Mac: `axe remote`

Everything the AXe Mirror app does with your Mac now lives under `axe remote`, because it is no longer only mirroring: the same pairing puts your simulators and your builds on your phone.

```bash
axe remote pair                      # once: show a code for the app to scan or type
axe remote                           # start the host: simulators and builds for paired devices
axe remote mirror --udid "$UDID"     # start it on one booted simulator only
axe remote devices                   # the paired devices; unpair removes one
axe remote build                     # build an app and offer it to install; also publish and builds
```

The `axe mirror` commands from AXe 2.1 still run, so scripts keep working; help and documentation now use the new names. `axe mirror viewers` is `axe remote devices`, and its `--json` output is unchanged.

### Your simulators, from your phone

The host no longer needs a simulator named. Start `axe remote` and the AXe Mirror app opens your Mac on a menu: open any of the Mac's iPhone and iPad simulators, boot one that is shut down, or create a new one from a device and an installed iOS version. From the app you can also shut a simulator down, restart one that has stopped responding, delete one, and copy its UDID to paste into a command or an agent.

```bash
axe remote pair     # once: show a code for the app to scan or type
axe remote          # host; choose, boot or create the simulator in the app
```

Every paired device can now be connected at once. Each has its own simulator and picture, and people looking at the same simulator can all touch it. Before, a second device took the first one's place and the two kept dropping each other. `axe remote mirror --udid <UDID>` still hosts one simulator, as before. This needs version 1.2 of the app. See [Mirror](README.md#mirror-a-simulator-on-your-iphone-or-ipad).

### Install your builds on your own iPhone or iPad

A build made on your Mac can now reach the phone in your hand with nothing but the pairing: no TestFlight, cable, VPN or server.

```bash
axe remote build --project App.xcodeproj --scheme App --notes "Fixes the login screen"   # archive, export for Ad Hoc, publish
axe remote publish App.ipa --notes "Fixes the login screen"                             # an IPA you already have
axe remote builds                                                                       # what is on offer
```

Each build is checked before it is offered: that it is a device app signed for Ad Hoc distribution, that its profiles have not expired, and, with `--device <udid>`, that the device is in the profile. A build iOS would refuse is refused on the Mac, with the reason. The AXe Mirror app lists the builds under Apps with their version, time, size and notes, and Install hands the build to iOS. The first install from each Mac walks you through trusting a certificate once, with a short video that keeps playing beside Safari and Settings. `axe remote builds` also manages the store with `--remove`, `--keep`, `--notes` and `--clean`. See [Mirror](README.md#mirror-a-simulator-on-your-iphone-or-ipad).

### iPhone Duo in AXe Mirror

`axe remote` now hosts an iPhone Duo simulator properly. It streams whichever screen is lit, moves to the other one when the simulator folds, and sends touches to the screen you are looking at. Before, it showed the inner screen only, which stood still while the simulator was closed.

In the app, Fold turns the live picture into a 3D Duo on any iPhone or iPad: drag its halves, pinch or spread two fingers, or use Closed, Half open and Open, and the simulator's hinge follows. On an iPhone Duo of your own held partly folded, the app puts the picture on one half and its controls on the other, with a trackpad when the device stands like a laptop.

### Faster taps, keys and typing

Input on a simulator is quicker, most of all typing. Measured on iOS 27.3 simulators:

| Action | v2.1.0 | Now |
|---|---|---|
| Tap, on a simulator not shown in Device Hub | 0.24 s | 0.08 s |
| One key | 0.28 s | 0.11 s |
| `type`, 30 characters | 1.05 s | 0.13 s |
| `button home` | 0.75 s | 0.08 s |
| `type --agent --focus`, a few words | 3.8 s | 1.7 s |
| `type --agent --focus`, 256 characters | failed after about 84 | 4.5 s |

Plain `type` now returns as soon as the keys are sent. iOS takes about 6 ms a character to show them, so after a few hundred characters the text can still be arriving for a moment when the command returns. Agent `type` waits for the text and returns the screen with it. The first input command after a simulator boots takes up to about 0.6 s longer, once.

### Added
- `tap --semantic-press` now presses a native Button as well as a CheckBox, on a simulator. It presses the control through accessibility, as VoiceOver does, with no touch. It is for a row that an app exposes as one button with its real action on a small button at one edge, where a tap at the centre lands on empty space. A button has nothing to read back, so success, `buttonPressAccepted`, means the app took the press; the receipt's new `targetRole` says which kind was pressed ([#105](https://github.com/cameroncooke/AXe/pull/105) by [@handstandsam](https://github.com/handstandsam)).
- `tap --agent --semantic-press` does the same from agent mode, by `--ref` or exact `--id`, and returns the new screen. The AXe skill now tells an agent when to use it: after a tap that succeeded and left the screen unchanged. The control needs an accessibility ID. Agent replies can carry the new action kind `press`.
- `axe remote` notices when the simulator on screen stops responding, and when the Mac itself is overloaded. The app says which, and offers Restart for a simulator that will not answer; the host never restarts one by itself.
- The AXe Mirror app has a Rotate button, and `axe remote` streams a simulator turned to landscape upright and wide, where it showed the interface on its side.
- The AXe Mirror app has an Info sheet for the simulator on screen (device, iOS version and build, screen size, ID, and how a Duo is folded), shows the simulator's name where it showed the Mac's, and refreshes its lists when you pull them down.
- `axe remote` prints new events for scripts that read its output: `simulatorCreated`, `simulatorSelected`, `simulatorReleased`, `simulatorShutDown`, `simulatorDeleted`, `simulatorRestarting`, `rotated`, `screenChanged`, `folded`, `unresponsive`, `responsive`, `macBusy`, `macNotBusy`, `buildsChanged`, `installRequested` and `unpaired`. An event caused by a viewer carries `viewer` and `viewerName`.

### Changed
- `axe remote mirror --demo` now needs `--demo-app`, so a public demo host always keeps its visitors inside one app.
- Swipes, scroll and edge gestures move the finger at least every 20 ms, as a real finger does, where they moved only every `--delta` points (50 by default). The path, duration and speed are the same; `--delta` is now the largest gap between samples.
- Agent typing checks that the field still has focus before the first key, after Return, Tab, a shortcut or a delay, and every 16th key otherwise, where it checked before every key. If focus moves in the middle of plain text, typing now stops within 16 keys instead of at the next one.
- The AXe Mirror app puts its controls wherever they leave the biggest picture, has layouts of its own for wide screens, and lists each paired Mac with a Connect button.
- `axe remote` features that are new in this release need version 1.2 of the AXe Mirror app. An older app gets no picture from a host started without `--udid`, and the host prints a `viewerTooOld` warning.
- `axe type --help` and the `--agent` help now say what agent mode checks and returns.

### Fixed
- AXe now works on a Mac that has only Xcode 26. Agent mode, `axe displays`, `--input-mode selected` and the `pinch`, `rotate`, `double-tap` and two-finger gestures failed there at once with `observationFailed`, `readFailed` or `inputUnavailable` ([#101](https://github.com/cameroncooke/AXe/issues/101)).
- On the outer screen of an iPhone Duo simulator with iOS 27.3, a swipe scrolled less than asked and an agent swipe scrolled nothing.
- An agent `type` of more than about 100 characters no longer fails partway with `nativeActionFailed`, leaving the rest untyped.
- Agent focus-and-type no longer loses about a second when the keyboard scrolls the field it has just tapped into place.
- `axe remote unpair` now takes a connected device's access away at once. A removed device used to keep the session it had open until its connection happened to drop.
- A device can now be paired when it and the Mac have picked different relays, or when the Mac was started with `--relay-url`. A correct code no longer finds "no Mac".
- `axe remote` now stops with an error when it cannot listen for viewers, warns with `relayUnreachable` when no relay answers, and refuses a `--relay-url` that is not an address, where it carried on in silence.
- `axe remote` no longer leaves the app showing an old picture while touches land on the real one, and no longer leaves a viewer with video and no touches until the host is restarted.
- A viewer can no longer make an `axe remote` host hold touches without limit, and a demo host's visitor can no longer keep the demo by connecting again or take it from the visitor who came after.
- `axe remote` no longer crashes when an iPhone Duo's outer screen goes away as it opens, keeps working when Xcode is updated or switched while it runs, and stops cleanly when its terminal is closed, so the app is told at once.
- `axe remote` prints each event as one whole line when several viewers' events come at once, and lists two devices with the same name apart ("iPhone", "iPhone 2").
- An idle `axe remote` host uses 0.1% of a core with no viewer connected, where it used 0.4%.
- The AXe Mirror app shows a problem in plain words with the one thing you can do about it, where it showed the Mac's own error text; notices within 15 seconds when the Mac has gone quiet, where it could look connected for minutes; and says a device is not paired when the Mac says so, where it said the Mac was unreachable.

Various other internal improvements to stability, performance, and code quality.

## [v2.1.1] - 2026-11-19

### Fixed
- `axe mirror` no longer ignores a viewer's first touches after it connects again. The host remembered the gesture numbers of the last connection, and a viewer starts from one each time it connects, so it took the new touches for repeats and dropped them: after 17 touches in one connection, the first 17 of the next did nothing, while the Home and app switcher buttons still worked. A host that had served more than 32 gestures dropped a later run of 32 instead. The host now forgets them when a viewer connects or leaves, and lifts a finger that a viewer left down.

## [v2.1.0] - 2026-11-19

### Added
- `axe serve --udid <UDID>` keeps one process open and runs one command per standard input line, answering each with the JSON line `axe --output json` prints. Setup happens once, and serve keeps the input broker running between commands, so reading the screen and tapping took about 176 ms instead of 290 ms on an iPhone 17 Pro simulator (146 ms with `--minimal-keys`). Based on the serve mode proposed in [#70](https://github.com/cameroncooke/AXe/pull/70) by [@alex-hall](https://github.com/alex-hall) and [@dphurley](https://github.com/dphurley).
- `describe-ui --minimal-keys` reads only label, identifier, value, frame, role, role description, type and enabled state, about 30 ms faster on a Settings screen ([#70](https://github.com/cameroncooke/AXe/pull/70) by [@alex-hall](https://github.com/alex-hall)).
- `axe device-port --udid <UDID> --port <port>` saves a physical device's service directory port when AXe cannot read it on that Mac. AXe checks the port with the device first and uses it until the device's tunnel is recreated. Without `--port` it prints a line to paste in Terminal that finds the port with `netstat` and saves it ([#91](https://github.com/cameroncooke/AXe/issues/91)).
- Agent mode can now see and use web pages. `describe-ui --agent --web` lists the links, buttons, text fields, checkboxes, pop-up buttons and search suggestions of the pages on screen as `w` refs, and `tap --agent --ref w3`, `type --agent --focus --ref w2` and `key`, `key-combo` and `key-sequence` act on them, so an agent can fill in a form, clear a field, pick from a drop-down and move around a site or web app; `swipe --agent` on the web view's scroll area scrolls the page. Safari sheets also list their Back, Forward, Reload, Share and Open in Safari buttons and the keyboard's Previous, Next and Done; their Close button is not reachable through accessibility. It works in WKWebViews in any app, whether or not they set `isInspectable`, in Safari, SFSafariViewController and ASWebAuthenticationSession sign-in sheets. Only controls a tap would reach now are listed; the page text is left to screenshots. AXe finds each page with a few hit tests, walks it for controls, and checks the element at a control's point again just before the tap and before each key (when the keyboard covers a field, each key checks only that the same app is still in front). On an iPhone 18 Pro simulator (release build) a capture took about 0.29 s with `--web` and 0.13 s without, and agent commands without `--web` are as fast as before ([#65](https://github.com/cameroncooke/AXe/issues/65)).
- `axe mirror --udid <UDID>` hosts one booted simulator for the free AXe Mirror app on iPhone and iPad, which shows the simulator's screen live and sends touches back. The screen is streamed as HEVC video at up to 60 frames a second with a bitrate that adapts to the link, and the viewer's touches (one or two fingers) and its Home, app switcher and Lock buttons are replayed on the simulator. The command prints one JSON line per event and runs until Ctrl+C. Connections are encrypted from end to end and go directly between the two devices when they can, through a relay when they cannot. When macOS keeps `axe` off the local network, the host says so (event `warning`, code `localNetworkBlocked`) and puts a viewer on the same network on the relay. It needs an Apple silicon Mac with macOS 14.5 or later. The app's source is in `AXeMirror/` and can be built without the App Store. See [Mirror](README.md#mirror-a-simulator-on-your-iphone-or-ipad).
- `axe mirror pair` shows a one-time code, as text and as a QR code in the terminal, for the app to scan or type; it works once and for ten minutes. Only paired viewers can connect. `axe mirror viewers` lists them and `axe mirror unpair <name or ID>` removes one.
- `axe mirror --udid <UDID> --demo --demo-app <bundle ID>` runs a public demo host: any viewer may connect without pairing, one at a time, and is kept inside one app, with the hardware buttons off, touches from the top and bottom edges dropped and the bitrate capped. The host checks which app is in front and, when it is another, drops the visitor's touches and brings the app back. A demo host uses its own key.
- The source of the AXe Mirror app for iPhone and iPad is in [AXeMirror/](AXeMirror/README.md). It shares its protocol files with `axe mirror`.

### Changed
- AXe is now licensed under the GNU General Public License version 3 only (GPL-3.0-only) instead of the MIT License. Running `axe` to test an app does not put that app under the GPL; distributing AXe, or software that contains its code, must follow the GPL, and a commercial licence is available for closed-source use. Releases up to and including v2.0.4, and all source published before this change, remain available under the MIT License. The licence and third-party notices now ship in AXe's resource bundle under `licenses/axe`. See [Licence](README.md#licence).
- `axe type` now types on the simulator's own hardware keyboard layout instead of always sending US key positions, so text arrives as written on German, French, British and other keyboards, including characters that need Option or a dead key. Before, `yz@` arrived as `zy“` on a German keyboard and `#` as `£` on a British one. AXe reads the layout from the simulator's keyboard settings and the key positions from the layout data in its runtime. This covers `type` on every simulator route (plain, `--input-mode selected`, `--agent`), batch type steps and `serve`. `--layout <name>` names a layout and `--layout us` sends US key positions as before. On a physical device `--layout <name>` types on that layout too, with the layout data of the closest installed simulator runtime; a device does not report the keyboard in use, so it keeps US positions by default and refuses `--layout auto`. ([#81](https://github.com/cameroncooke/AXe/issues/81), reported with a first implementation in [#95](https://github.com/cameroncooke/AXe/pull/95) by [@scriptease](https://github.com/scriptease))
- `axe --output json describe-ui` now takes as long as plain `describe-ui`, about 45 ms less on a Settings screen, with the same output.

### Fixed
- On an Apple TV simulator, AXe now fails at once with `unsupportedDevice` and says it supports iPhone and iPad simulators. Before, `describe-ui`, `tap`, `swipe` and `touch` waited 60 s and then said the simulator was still starting, and `displays`, `screenshot`, `record-video` and `stream-video` printed internal errors. AXe has never supported tvOS; `key` and `button` still send their input as before ([#69](https://github.com/cameroncooke/AXe/issues/69), reported by [@ashwin-raghuraman](https://github.com/ashwin-raghuraman)).
- On the iPhone Duo with iOS 27.1, `hinge read`, `hinge set`, agent input and the plain screenshot no longer fail with "Motion sample reports invalid angle or velocity". That runtime reports no velocity with any hinge sample; AXe now reads it as 0 and still refuses a sample whose angle is invalid ([#87](https://github.com/cameroncooke/AXe/issues/87), reported by [@WingCH](https://github.com/WingCH)).
- On the iPhone Duo Home screen, agent captures no longer list every icon, Dock item and status bar control twice. SpringBoard lists the windows of both screens, and AXe now leaves out the windows sized to the screen that is off, so a ref names one control. On a 27.2 Duo the agent capture took 0.22 s instead of 0.37 s folded and 0.29 s instead of 0.40 s open. Folded Home-screen icon taps that were refused as `targetCovered` now go through. ([#87](https://github.com/cameroncooke/AXe/issues/87))
- An agent tap no longer goes through when its tap point lands on bare background instead of the control. SpringBoard on the iPhone Duo can keep an icon's frame from the other screen's layout, so the frame's centre can be empty wallpaper; AXe now refuses that tap with `targetCovered` and sends nothing, where a copy on the screen that is off used to send a tap that did nothing. ([#87](https://github.com/cameroncooke/AXe/issues/87))
- Physical devices on Macs that hide network connections from AXe no longer fail with "The CoreDevice service directory port was not found" and nothing to do about it. AXe found the port with `netstat`, which listed no connections to an ad hoc signed AXe on two Macs with macOS 27.2.1 and an endpoint-security agent, and then with a system log scan that took 8 to 41 s and found nothing for a tunnel older than a day. AXe now reads the port with `nettop` in about 70 ms and no longer scans the log. When that also fails, the error prints one line to paste in Terminal that finds the port and saves it with `axe device-port` ([#91](https://github.com/cameroncooke/AXe/issues/91), reported by [@pbush25](https://github.com/pbush25) and [@Jonathanm10](https://github.com/Jonathanm10)).
- On the iPhone Duo's open screen in landscape, and on an iPad in landscape, Home-screen frames now match what is on screen, so agent taps on Dock icons, Home-screen icons and the search button go through instead of being refused as `targetCovered`. SpringBoard reports those frames in the screen's unrotated portrait coordinates while apps report rotated ones; AXe now rotates SpringBoard's frames. ([#87](https://github.com/cameroncooke/AXe/issues/87))
- On the iPhone Duo, captures no longer list Home-screen icons from the other screen. SpringBoard hands one screen's icon list the other screen's icons, with that screen's positions; AXe now asks each Home-screen button which screen it is on and leaves out the others. Those icons cannot be named on the screen where they appear, because accessibility does not list them there; tap them by coordinates from a screenshot with the capture's snapshot ID. ([#87](https://github.com/cameroncooke/AXe/issues/87))
- Plain `describe-ui`, `tap --id` and `tap --label` on the iPhone Duo now read only the active screen, as agent mode does, so each Home-screen control appears once with frames that match the screen. Plain `describe-ui` took 0.24 s instead of 0.35 s folded and 0.28 s instead of 0.36 s open. ([#87](https://github.com/cameroncooke/AXe/issues/87))
- When an agent swipe, drag or pinch is refused because AXe cannot place its start point inside the chosen area, the message no longer says the screen moved. It names the gesture, and it says to use coordinates only once a fresh screenshot shows the start point is on that area. ([#87](https://github.com/cameroncooke/AXe/issues/87))

## [v2.0.0]

### Physical iPhone and iPad support

AXe now automates connected iPhones and iPads as well as simulators. Pass a device's hardware UDID to the same commands you use on a simulator: screenshots, accessibility reads, taps (by point or by `--id`, `--label` or `--value`), swipes, drags, `draw`, gestures, typing, keys, buttons, batches, `rotate`, `settings`, `record-video` and `stream-video`, including native H.264 with `--format h264`.

```bash
axe list-devices
axe doctor --udid "$DEVICE_UDID"     # pairing, Developer Mode, disk image, lock state
axe describe-ui --udid "$DEVICE_UDID"
axe tap --id "$ELEMENT_ID" --wait-timeout 15 --udid "$DEVICE_UDID"
```

Pair the device in Xcode, turn on Developer Mode and keep it unlocked; AXe never does any of these for you. `button lock` needs `--allow-lock`, and a command a device cannot run fails with `unsupportedOnDevice`. Reading a device's screen takes about 1 second plus 44 ms per element. See [Physical iPhone and iPad](README.md#physical-iphone-and-ipad) and [docs/device-support.md](docs/device-support.md).

### iPhone Duo support

Every input, read and capture command works on the dual-screen iPhone Duo simulator, on whichever screen is active, in any fold and orientation. New commands show the screens and move the hinge:

```bash
axe displays --udid "$UDID"               # each screen's role, size, orientation and the hinge angle
axe hinge set tabletop --udid "$UDID"     # 0...180, or closed, tabletop, open
axe rotate left --udid "$UDID"            # also works on physical devices
```

`--input-mode selected` with `--screen-id` and `--screen-uuid` refuses to act if a different screen becomes active, and `record-video --follow-active-display` records one movie through folds and rotations. See [Displays, hinge and rotation](README.md#displays-hinge-and-rotation) and the [device reference](agent-plugin/skills/axe/references/device-reference.md).

### Agent mode

Add `--agent` to `describe-ui`, `tap`, `type`, `swipe`, `drag`, the key commands, `slider`, `touch`, `gesture double-tap`, `gesture pinch` and `batch` so an AI agent can drive the UI with every action checked. A capture returns compact rows with a ref for each control. An action names a ref, AXe checks the control is still there, sends the input and returns the new screen, so an agent needs no separate read after each action.

```bash
axe describe-ui --agent --view navigation --udid "$UDID"
axe tap --agent --snapshot-id "$SNAPSHOT_ID" --ref e9 --udid "$UDID"
axe type 'Ada' --agent --focus --snapshot-id "$SNAPSHOT_ID" --ref e18 --udid "$UDID"
```

`batch --agent` fills a form in one call, and a refusal sends no input and carries a typed code. Agent mode needs no model or API key. See [Agent mode](README.md#agent-mode) and the [agent reference](agent-plugin/skills/axe/references/agent-reference.md).

### Structured output and error codes

Put `--output json` before a command to get one JSON result with a typed payload, or a typed error code instead of a message to parse. Simulators and devices share one set of error codes, and JSON Schema files describe every result.

```
$ axe --output json tap --id no-such-element --udid "$UDID"
{"command":"tap","data":{},"didError":true,"error":{"code":"elementNotFound","message":"No accessibility element matched --id 'no-such-element'. …"},…}
```

Text output is shorter and consistent too: state commands print their state, input commands print nothing except `tap`, `slider` and `batch`, and errors read as plain sentences. `--verbose` adds the full detail without changing the exit status. See [Output and errors](README.md#output-and-errors) and [schemas/](schemas/).

### Added

- Added `axe settings` for simulators and devices to change appearance, text size, accessibility settings, VoiceOver, simulated location and the simulator status bar (Xcode 27 or later). See [Settings](README.md#settings).
- Added `axe draw` to move one finger through up to 1,000 points. See [Swipes, gestures and drawing](README.md#swipes-gestures-and-drawing).
- Added long press, double tap and two-finger tap to `tap` (`--hold`, `--count 2`, `--touches 2`), on a point or an element. See [Taps, typing and keys](README.md#taps-typing-and-keys).
- Added `--until-id` and `--until-label` to scroll presets and `swipe`, which scroll until an element is on screen, plus `--distance`, `--inside-id` and `--inside-label` for scroll presets.
- Added the `pinch`, `double-tap`, `rotate`, `two-finger-tap`, `two-finger-hold` and `two-finger-swipe` gestures, a `swipe-from-top-right-corner` preset that opens Control Centre, and `--edge-inset` for edge swipes.
- Added `drag --hold` to rest the finger before moving, for reordering a list.
- Added `slider --endpoint minimum|maximum`.
- Added `shutdown` for one simulator and `clipboard copy --stdin` to put text in a simulator's clipboard. See [Simulator shutdown and clipboard](README.md#simulator-shutdown-and-clipboard).
- Added the experimental `axe agent "<goal>"` command, which works towards a plain-language goal one checked action at a time using TypeSafe AI's Jev model. See [docs/agent.md](docs/agent.md).
- Added Claude Code and Codex plugin marketplaces, so the AXe skill stays updated as releases ship ([#64](https://github.com/cameroncooke/AXe/pull/64) by [@tal](https://github.com/tal)). See [AI skill](README.md#ai-skill).

### Changed

- Simulator input and screen reads are much faster than in v1.8.0 (measured on an iPhone 18 Pro simulator): a tap takes about 0.08 s instead of about 1 s, a drag 0.9 s instead of 2.5 s, and `describe-ui` 0.3 s instead of 1.1 to 1.9 s.
- Every command's `--help` is rewritten with a short description, examples and one-line option help, and help that was wrong is corrected.
- The AXe skill that `axe init` installs is rewritten around agent mode.

### Fixed

- Fixed a command sent straight after `button home` on Xcode 27.2 failing with `DTUHID guest barrier timed out`.
- Fixed a command intermittently failing with `setsockopt(SO_RCVTIMEO) failed: Invalid argument`.
- Fixed `touch` leaving a finger held down after a `--delay` over 10 seconds, or after `touch --down` was left without `--up`.
- Fixed an uncaught Objective-C exception crashing AXe; it now prints the exception and exits with 70 ([#77](https://github.com/cameroncooke/AXe/pull/77) by [@sbadakhc](https://github.com/sbadakhc)).
- Fixed an accessibility read in the first seconds after boot breaking accessibility until the simulator was rebooted ([#68](https://github.com/cameroncooke/AXe/pull/68)).
- Fixed gesture presets on iPads and large iPhones acting on a 390×844 corner of the screen instead of the whole screen.
- Fixed `stream-video` sending PNG data as JPEG frames, and MJPEG streams whose frame boundaries did not match their header.
- Fixed `axe init` leaving out the skill's reference files.
- Fixed `tap` printing its error twice when a selector matched nothing, and `batch` hiding a step's validation message.
- Fixed `touch --help` examples using options that do not exist ([#80](https://github.com/cameroncooke/AXe/pull/80) by [@demrom](https://github.com/demrom)).

Various other internal improvements to stability, performance, and code quality.

### Removed

- Building from source no longer clones IDB: its frameworks are in `Packages/IDBKit`, and the `IDB_CHECKOUT_DIR`, `IDB_GIT_URL`, `IDB_GIT_REF` and `IDB_UPSTREAM_BASE_REF` build settings are gone.

## [v1.8.0] - 2026-07-20

### Added

- Added Xcode 27 and iOS 27 simulator automation through Device Hub without requiring Simulator.app, while retaining Xcode 26 support ([#60](https://github.com/cameroncooke/AXe/pull/60) by [@jkaunert](https://github.com/jkaunert)). See [Xcode compatibility](README.md#xcode-compatibility).

### Changed

- Strengthened release supply-chain integrity with immutable, verified IDB sources and stricter validation of release inputs and signing identities.

### Fixed

- Fixed BGRA video streams ignoring the requested `--fps` value and running at an uncapped frame rate.
- Fixed release archives failing strict Gatekeeper verification because of embedded filesystem metadata.
- Fixed commands exposing low-level simulator errors instead of actionable failure messages.

Various other internal improvements to stability, performance, and code quality.

## [v1.7.1] - 2026-06-02

### Added

- Added AxePlayground alert, sheet, context menu, modal navigation, and long-scroll fixtures for UI automation regression coverage.

## [v1.7.0] - 2026-05-11

### Added

- Added `axe slider --id/--label --value 0...100` for selector-based slider setting with orientation-aware HID dragging and AXValue tolerance verification/failure reporting.
- Added `axe drag --start-x/--start-y --end-x/--end-y` for raw point-to-point low-level HID drag validation using explicit touch move events.

### Changed

- Changed `axe slider` to use the shared composite low-level HID drag path with AXValue tolerance verification instead of retrying with correction gestures.

### Fixed

- Fixed `describe-ui` and selector-based `tap --label` exposing and activating real SwiftUI `TabView` tab items, navigation search fields, toolbar segmented picker items, and generated navigation back buttons from the CoreSimulator accessibility bridge. Also fixed selector decoding when the accessibility tree contains numeric `AXValue` fields such as sliders.
- Fixed `tap`, `touch`, `swipe`, and matching batch steps dispatching logical UI coordinates directly to FBSimulatorHIDEvent without landscape rotation or letterbox correction, causing interactions to land in the wrong location in rotated landscape simulators and portrait-hardware landscape-only apps. AXe now detects the simulator UI orientation automatically instead of requiring callers to pass landscape flags ([#5](https://github.com/cameroncooke/AXe/issues/5) by [@Nitewriter](https://github.com/Nitewriter))
- Fixed selector-based `tap` and batch tap steps so UIKit `UISwitch` and SwiftUI `Toggle` controls can be activated reliably, including when a matched row or label contains a single switch/toggle control. Added `--tap-style` so switch/toggle taps can use physical touch automatically while normal taps keep the simulator `tapAt` path by default ([#46](https://github.com/cameroncooke/AXe/pull/46)).
- Fixed element comparison in `AccessibilityTargetResolver` to prevent distinct elements with the same type and frame but lacking labels/values from being incorrectly identified as identical during ancestor tree traversal.

## [v1.6.0] - 2026-04-05

### Added

- Added `--value` targeting for `tap`, allowing elements to be matched by their accessibility value in addition to `--id` and `--label`. Added `--element-type` filtering to narrow matches by element type (e.g., button, text field) ([#40](https://github.com/cameroncooke/AXe/pull/40) by [@andresdefi](https://github.com/andresdefi)).
- Added `--wait-timeout` and `--poll-interval` options to `tap` for waiting until a matching element appears before tapping ([#40](https://github.com/cameroncooke/AXe/pull/40) by [@andresdefi](https://github.com/andresdefi)).

### Fixed

- Fixed `describe-ui` to expose and implement the documented `--point` option in command help and runtime behavior ([#38](https://github.com/cameroncooke/AXe/issues/38))

## [v1.5.0] - 2026-03-04

### Added

- Added `batch` command for executing ordered multi-step interaction workflows in a single invocation, with sequential execution that supports multi-screen flows, built-in `sleep` delays, accessibility caching, and configurable text submission strategies ([#25](https://github.com/cameroncooke/AXe/pull/25)). See [BATCHING.md](BATCHING.md).
- Added `axe init` command to install, uninstall, or print the AXe skill for AI clients (`claude`, `agents`) or a custom destination ([#25](https://github.com/cameroncooke/AXe/pull/25)).

### Fixed

- Fixed Homebrew installation on Intel Macs by producing architecture-specific release artifacts ([#27](https://github.com/cameroncooke/AXe/pull/27), [#21](https://github.com/cameroncooke/AXe/issues/21))
- Fixed `tap --label` resolving ambiguous matches by preferring actionable elements over read-only ones ([#28](https://github.com/cameroncooke/AXe/pull/28))

## [v1.4.0] - 2026-02-08

### Added

- AxePlayground Touch Control now shows long-press count and last long-press coordinates, making gesture automation easier to validate.

### Fixed

- Improved long-press reliability for `axe touch`: `--down --up --delay` now consistently behaves like a real press-and-hold gesture.

## [v1.3.0] - 2026-01-28

- Add `key-combo` command for atomic modifier+key presses (e.g., Cmd+A, Cmd+Shift+Z) Thanks to @jpsim for the contribution!

## [v1.2.0] - 2025-12-19

-Add support for screenshot capture to PNG
-Add tap by label or accessibility id in addition to existing x/y coordinates
-Fix FBProcess duplication warnings

Special thanks to @aliceisjustplaying and @onevcat for their execellent contributions!

## [v1.1.1] - 2025-09-22

-Pin IDB version to address access control issues on new versions


## [v1.1.0] - 2025-09-21

- Add support for streaming and video capture (thanks to @pepicrft for the contribution!)


## [v1.0.0] - 2025-06-01

- Initial release of AXe
- Complete CLI tool for iOS Simulator automation
- Support for tap, swipe, type, key, touch, button, and gesture commands
- Built on Meta's idb frameworks with Swift async/await
- Comprehensive test suite with AxePlaygroundApp
- Gesture presets and timing controls
- Accessibility API integration

## [v0.1.1] - 2025-09-21
- README updates

## [v0.1.0] - 2025-05-27

- Initial release of AXe
