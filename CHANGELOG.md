# Changelog

All notable changes to the AXe iOS testing framework will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### AXe for Mac 1.0: `axe remote` in your menu bar

AXe for Mac is a new menu bar app that runs AXe's remote services for you, so the simulators and builds on your Mac are there when you pick up your iPhone or iPad, without a terminal left open. Download [AXe.dmg](https://github.com/cameroncooke/AXe/releases/latest/download/AXe.dmg), drag it to Applications and open it.

- A switch for each service, with what it is doing now: who is connected, which simulator they are on, and what happened lately.
- It looks after them. A service that stops is started again, one you started in Terminal is picked up and shown, and it can open when you log in.
- Pair an iPhone or iPad from the menu, with a QR code.
- It shows another Mac's simulators and builds too. Pair with a Mac that runs AXe Server, from the app or from `axe remote` on a Mac with no screen, and it opens in a window laid out like Xcode's Device Hub: simulators and apps in a sidebar, the one you pick in the middle, an inspector beside it. Click to tap, drag to swipe, hold Option for two fingers, scroll with the wheel or the trackpad, and type on your own keyboard. An iPhone Duo folds in 3D, as it does on iPhone and iPad.
- Pop Out makes the window the simulator alone, the size of its picture, and Pop In brings the rest back.
- Rotate Left and Rotate Right turn the device on screen, with the turn shown, whether or not the app in front turns with it, as Simulator does. Rotating from AXe Mirror does the same.
- The window is in the Dock and the app switcher while it is open, and gone from both when you close it.
- An app's builds are a table with a row for each group that opens to its builds. Send to iPhone offers a build on the iPhones and iPads connected to that Mac, and Install Code shows its web page as a code to scan.
- A short welcome explains what each service does before anything is switched on.
- The Wireless Bridge is inside, with a switch of its own, marked Beta.
- It has its own copy of `axe` inside and updates itself. Every AXe release now ships a new app as well as the command line: use either, or both together.

It needs an Apple silicon Mac with macOS 14 or later. See [AXe for Mac](README.md#axe-for-mac).

### Pairing finds the Macs near you

A Mac that runs AXe Server now says so on your network, and the place you pair lists the Macs it finds. Choose one and that Mac shows its code; type the code and you are paired. Nothing pairs by being found: the code is still what does it.

- AXe for Mac lists nearby Macs under Connect to Another Mac, and opens its pairing window by itself when a device asks.
- A Mac that runs `axe` alone is listed too. It has nowhere to show a code, so the device says to run `axe remote pair` there.
- AXe Mirror for iPhone and iPad lists them from version 1.3.
- `axe remote --no-nearby`, or the switch in the app's Devices settings, keeps a Mac off the list.

### AXe Mirror 1.3 for iPhone and iPad

Version 1.3 of the app comes out with this release. It is the same app as before with the changes that go with AXe for Mac:

- The pairing screen lists the Macs near you. Choose one, type the code it shows, and you are paired. Scanning a code and typing one work as before.
- A build sent with Send to iPhone from AXe for Mac shows as Build ready, with Install, on every iPhone and iPad connected to that Mac.
- Each Mac on the first screen is one card with Connect. Everything that Mac offers is on the screen that opens: Simulators, Apps and Developer VPN.
- Developer VPN, in beta. A Mac's screen has a Developer VPN section beside Simulators and Apps: turned on, it lets Xcode on that Mac reach this device from another network, through the Wireless Bridge. It is off until you turn it on, and Mirror and installing builds never need it.

Version 1.3.1 follows it with one fix: the code for pairing with Xcode now shows as a notification while AXe Mirror itself is on screen, beside Settings in split view for one. Before, it showed only on the Developer VPN screen.

Nearby pairing, Send to iPhone and the Developer VPN need version 1.3 and this AXe. Version 1.3 works with a Mac on an older AXe as the app always has: that Mac is not in the nearby list and its Developer VPN says it is not set up. Older versions of the app keep working with this AXe.

### The Mac and the app say what each needs

`axe`, AXe Mirror and AXe for Mac now tell each other their version and what they can do, when they pair and each time they connect. When one side is missing something, you are told what it runs and to update it, instead of "may be too old":

- The app's Developer VPN screen names the Mac's AXe and what would fix it: update AXe, or install AXe for Mac.
- A Mac you paired before does not need pairing again for the Developer VPN. The app and the Mac set it up between them the next time you connect.
- The Wireless Bridge's check-list names the AXe Mirror an iPhone runs and says when it needs updating.
- The Mac works out which of Xcode's devices a paired iPhone is from its model, so with one iPhone and one iPad there is nothing to choose.
- The app's Developer VPN screen says when the Mac's Wireless Bridge is off, and when a Mac did not answer, in place of going back to off with no word.
- Once the VPN is connected the app says what the Wireless Bridge still waits for, step by step, as AXe on the Mac does: the steps are done on the device, so that is where they are said.
- Connect VPN works the first time after the app is updated. iOS refuses that first start, and the app now tries once more by itself.
- `axe remote devices --json` gives each device's `app`: the product, version and features its app said it has.
- AXe Mirror can be updated from Apps while its Developer VPN is on. iOS will not replace an app whose VPN is running, so the app turns the VPN off once iOS has the update and the new copy turns it on again.
- The Wireless Bridge connects on a Mac that is on Wi-Fi and Ethernet at once. Xcode could pick either to reach the bridge and one of them never answered, which left the phone at "Keep Wi-Fi off".
- The Wireless Bridge no longer stops at "Turn Wi-Fi back on". It looked for the device where it was first seen, which a device changes over time; it now follows the device.
- The Developer VPN screen lists the steps to connect Xcode from the tap on Connect, ticks them off, and says what each one waits for, why, and for how long it has waited. The list stays, all ticked, once Xcode is connected, and ends by saying the device can then go anywhere. A Mac's own screen says the step in hand too, where it used to say only "Connected".
- Connecting the Developer VPN at home is quicker. The Wi-Fi off-and-on takes well under a minute, where it used to wait for Xcode to give the device up first. When the Mac's Wireless Bridge already carries Xcode's connection to the device there are no Wi-Fi steps at all, and Xcode moves onto the VPN by itself.
- The Developer VPN connects Xcode by itself on any Wi-Fi network, a phone's hotspot included, with nothing to do on the device. A step is listed only when it is known to be needed: joining a Wi-Fi network on mobile data alone, or turning Wi-Fi off (or unplugging) when Xcode still holds on to the device at home. It no longer asks for the Mac's own network, and no longer asks for Wi-Fi the moment the VPN connects.
- "Xcode connected" stays steady. It used to drop to waiting for a moment every forty seconds or so, and the connection was moved each time.
- The Wireless Bridge keeps Xcode connected to one device at a time, and says so: a second device's Developer VPN screen names the device the Mac's bridge is set up for, AXe's Settings say when a running bridge is still for the device chosen before, and `axe remote service start bridge` for another device no longer reports the running one as a start.
- Choosing another device for the Wireless Bridge no longer keeps the previous device as the one in Xcode.
- A Wireless Bridge that is on and has stopped says that it needs attention on the device, where it used to say it was off.
- The log of a service's previous run is kept beside the current one, so a start that stopped at once can still be read.
- The Wireless Bridge follows the Mac from Ethernet to Wi-Fi and back, and waits while the Mac is on neither. It used to stay on the connection it was started on and report that it had stopped when that went away.
- The Developer VPN steps stay on screen when turning Wi-Fi off drops AXe Mirror's own link to the Mac, where a full-screen "Reconnecting" notice used to take their place part of the way through.
- The Wireless Bridge's log keeps each step it reached, so a bridge that stops part of the way can be read afterwards.
- AXe for Mac leaves a service running that was started with `axe remote service start`, and turns its switch on to match.
- AXe for Mac's Settings shows which app each paired device runs.

An `axe` or an app from before this release says nothing, and works as it did.

### Run the host in the background

`axe remote` no longer needs a terminal of its own.

```bash
axe remote service start server   # share simulators and builds, in the background
axe remote status                 # what is running, and who is connected
axe remote service stop server
```

`axe remote status --json` gives a script the same, and `--watch` follows it as it changes. `axe remote pair --json` and `axe remote devices --json` now say enough for another tool to pair and list devices, which is how the app does it.

### Build, run and debug on a device that is somewhere else (beta)

The Wireless Bridge lets Xcode on your Mac build, run and debug on an iPhone or iPad that is on another network, through the Developer VPN in AXe Mirror 1.3. The Mac can be the one on your desk while you are out, or a cloud Mac with nobody at it.

- **The device need never have been near the Mac.** It is found over the VPN, so there is nothing to set up on the Mac's network first.
- **Pair with Xcode from the device.** If Xcode on that Mac has not met your device, AXe Mirror says so and you pair from the device's own Settings, as you would with a Mac in the same room. The code to type appears in AXe Mirror and in a notification. It happens once.
- **It comes with `axe`.** The bridge is now part of every install, not only AXe for Mac, so a Mac you reach over SSH needs nothing else: `axe remote service start server`, `axe remote pair`, `axe remote service start bridge`. `axe remote status` shows what each is doing, and the pairing code when there is one.
- **It needs Xcode 27 or later.** With an older Xcode selected, the bridge says which is selected and does not start, on the command line and in AXe for Mac.
- **It keeps running.** A service started from the command line is started again if it stops by itself. AXe for Mac does the same from its menu. See [Developer VPN for a remote device](README.md#developer-vpn-for-a-remote-device).

### Changed

- `stream-video` (`mjpeg`, `raw` and `ffmpeg`) and `record-video` of an ordinary simulator are faster: a frame goes from the simulator's screen straight to the encoder. Full-size `mjpeg` went from about 20 to about 25 frames a second here. Agent mode reads a screen with many buttons of the same name faster too ([#112](https://github.com/cameroncooke/AXe/pull/112) by [@dsfaccini](https://github.com/dsfaccini)).

### Fixed

- `gesture swipe-from-left-edge` and `swipe-from-right-edge` on a simulator now start a screen-edge gesture, so an app's edge-swipe recogniser fires and a navigation stack's swipe back starts, as they did on a physical device already. The touches went out as ordinary ones. It holds through the plain command, `--input-mode selected`, `batch` and `serve` ([#111](https://github.com/cameroncooke/AXe/pull/111) by [@shgew](https://github.com/shgew)).
- `stream-video --format mjpeg` could use more and more memory the longer it ran. Each frame is now encoded and released on its own ([#72](https://github.com/cameroncooke/AXe/issues/72), [#117](https://github.com/cameroncooke/AXe/pull/117) by [@bilalbayram](https://github.com/bilalbayram)).
- `describe-ui --agent --web` now reads a web page on a simulator held in landscape, and `tap` and `type` by `w` ref work there. It answered `unsupportedRotation` before. A page in an iPad app's floating window is still not read ([#99](https://github.com/cameroncooke/AXe/issues/99)).
- A button on a system sheet that SpringBoard shows, such as “Sign in to Apple Account”, can be tapped by ref or label on an iPhone Duo simulator held in landscape. It was refused as covered ([#113](https://github.com/cameroncooke/AXe/issues/113), reported by @SenuraMalaka).
- `tap -x -y` on a simulator often did nothing on a switch and still reported success: the touch was lifted in the same moment it went down. A plain tap now rests on the screen for 0.03 s, and a switch flips every time. Each tap takes about 0.03 s longer for it ([#67](https://github.com/cameroncooke/AXe/pull/67), reported by [@BariBariGood](https://github.com/BariBariGood)).
- On an iPhone 12 mini or 13 mini simulator, taps, swipes and touches landed about 4% too far right and too low, by up to 30 points near the bottom of the screen, and `axe displays` gave the screen as 360×780 points in place of 375×812. On iOS 27 every tap failed with "The simulator reported an inconsistent screen layout". ([#110](https://github.com/cameroncooke/AXe/issues/110))
- When a simulator's accessibility connection drops, AXe restarts `testmanagerd` there, which ends any other XCUITest runner's session on that simulator (Maestro, WebDriverAgent). It now says so on stderr when it does, and `AXE_NO_TESTMANAGERD_RESTART=1` turns the restart off, so the read fails with its own error and the runner keeps its session ([#76](https://github.com/cameroncooke/AXe/issues/76)).
- When `xcode-select` points at an Xcode that an update has replaced, or at the Command Line Tools, AXe now says plainly that no valid Xcode is selected and to select one with `xcode-select`, in place of "could not find an active Xcode installation". AXe for Mac says the same in its menu and welcome, with a button that opens Terminal. `axe remote status --json` has `xcodeSelected: false`.
- A background server that cannot start now gives its own reason in `axe remote status` and in AXe for Mac, in place of "Check the host key and the builds folder".

## [v2.3.0] - 2026-12-13

### Agent mode on a real iPhone or iPad

Agent mode now works on the device in your hand. Add `--agent` and the device's UDID to the commands you already use on a simulator, and your agent gets the same thing back: the screen with a ref for each control, input that is checked before it is sent, and the new screen in every reply. An agent that can drive a simulator can now drive a phone.

```bash
axe list-devices                                                              # find the device's UDID
axe describe-ui --agent --udid "$DEVICE_UDID"                                 # the screen, with a ref for each control
axe tap --agent --udid "$DEVICE_UDID" --snapshot-id "$SNAPSHOT_ID" --ref e9   # tap one, and get the new screen back
```

It works on an iPhone, an iPad and an iPhone Duo. A device is slower to read its screen than a simulator, so allow a few seconds for each action, and web pages are not read on a device yet. See [Physical iPhone and iPad](README.md#physical-iphone-and-ipad).

The everyday commands are better on a device too:

- Typing is many times faster.
- `record-video` records smooth video at the device's own frame rate, where it managed a couple of frames a second.
- `slider` works.
- An iPhone Duo works with its inner screen open, and `rotate` turns it.
- A device on Wi-Fi no longer needs Xcode open beside it to stay connected.

### Split view: two apps side by side

`axe split-view` puts two apps side by side on an iPhone Duo's inner screen, on the simulator and on a real Duo, and on an iPad simulator.

```bash
axe split-view left --udid "$UDID"                    # snap the app on screen to the left half
xcrun simctl launch "$UDID" com.apple.reminders       # the next app opened takes the other half
axe split-view status --udid "$UDID"                  # Split view: Settings | Reminders
axe split-view swap --udid "$UDID"                    # Split view: Reminders | Settings
axe split-view full left --udid "$UDID"               # the left app has the whole screen again
```

AXe now understands a screen with two apps on it. `describe-ui` lists both, and taps, typing, swipes and sliders work in either half, in agent mode as well. Before, the app on the right could not be reached by ID or label at all. See [Split view](README.md#split-view).

### Builds in groups, and on a web page

Builds you publish for the AXe Mirror app can be put in groups, one for each feature, branch or agent, so that several lines of work on one app stay apart. The app lists each group with its name and what it is about.

```bash
axe remote build --project App.xcodeproj --scheme App --group "Downloads" --group-description "Resumable downloads"
```

Each build can also have a web page, to install from Safari when the app is not there to install from, such as a first install. Start the host with `axe remote --web` and put it behind an HTTPS address of your own.

Version 1.2.1 of the AXe Mirror app makes installing a build easier to follow:

- It shows how much of a build has arrived and how fast, and you can cancel it.
- A download that fails part-way carries on from where it stopped.
- It checks that your device has room before it starts.
- When iOS does not offer to install a build, the app says so and offers Try Again.

See [Mirror](README.md#mirror-a-simulator-on-your-iphone-or-ipad).

### Faster batches

A `batch` on a simulator is several times faster: five taps that took three seconds now take well under half a second. Simulators on iOS 26 get the same speed as iOS 27, `axe agent` finishes its runs about a third sooner, and a long session no longer slows a simulator down.

### Added

- `rotate left|right` now turns ordinary iPhone and iPad simulators. It was for the iPhone Duo and physical devices only. See [Displays, hinge and rotation](README.md#displays-hinge-and-rotation).
- Simulator commands can work in a device set other than the default one: pass `--device-set <path>` or set `AXE_DEVICE_SET_PATH` ([#107](https://github.com/cameroncooke/AXe/issues/107)). See [Simulators in another device set](README.md#simulators-in-another-device-set).
- `axe settings set --hardware-keyboard on|off` connects or disconnects the Mac's keyboard on a simulator. With it off, the software keyboard comes up. See [Settings](README.md#settings).
- `axe doctor` notices when the Mac's simulator service or device service has stopped answering, and restarts it with `--restart-simulator-service` or `--restart-device-service`. See [Physical iPhone and iPad](README.md#physical-iphone-and-ipad).
- The AXe Mirror app can restart the Mac's simulator service when restarting a simulator did not bring it back.
- On a physical device, `displays` shows the screen in use, and gesture presets can be kept inside a named element with `--inside-id` or `--inside-label`.
- `tap --semantic-press` no longer needs `--input-mode selected` on a simulator.
- `axe remote builds --json` gives each build's group, its size once installed and its web page.

### Changed

- The AXe Mirror features that are new in this release need version 1.2.1 of the app. Version 1.2 keeps working with this AXe.
- A tap by ID, label or value on a simulator now fails with `elementNotHittable` when something covers the element, such as a navigation bar or a popover. It used to tap whatever was on top and report success.
- `batch` steps follow each other without a pause. A batch that relied on that pause for the app to catch up needs a `sleep` step or `--wait-timeout`.
- `batch --continue-on-error` stops at a step that changed the screen or failed part-way through its input.
- A tap at a point outside the screen is refused on iOS 26 simulators, as it already was on iOS 27.
- `record-video` on a physical device records the device's own video. `--fps`, `--quality` or `--scale` record from screenshots as before.
- A tap by label or value on a physical device picks the same control it would on a simulator.

### Fixed

- On a physical iPhone Duo with its inner screen open, screenshots and video were black and taps were refused.
- `rotate` failed every time on a physical iPhone Duo, and now and then on an iPad.
- Commands on a device connected over Wi-Fi timed out when nothing else was using the device.
- Reading a physical device's screen failed when it showed a web link, or when the screen changed during the read.
- On a physical device, a tap by ID or label was refused when another control overlapped the target, and scrolling until an element is visible could stop with it under a toolbar.
- `gesture swipe-from-bottom-edge` was refused on a physical device in landscape, and did not go to the Home screen on an iOS 27 simulator.
- `tap --semantic-press` on a simulator was refused every time after the macOS 26.7.3 update.
- `SimRenderServer` on the Mac could grow without bound during a long run of taps against an animating app ([#106](https://github.com/cameroncooke/AXe/issues/106)).
- `touch --down --up` held the press longer than asked, so Safari took a tap as a long press ([#108](https://github.com/cameroncooke/AXe/issues/108)).
- A batch that types and then taps could lose the tap while reporting success, and a long `type` could fail part-way on a simulator that had been in use for a long time.
- On a simulator held in landscape, looking up the element at a point found the wrong one.
- On an iPad simulator with an app in a window, taps by ID or label landed in the wrong place.
- `record-video` of an iPhone Duo simulator recorded the dark inner screen when it was closed, and lay on its side in landscape.
- `slider` could stop part-way on a busy Mac and leave the simulator refusing input afterwards. It also works on more sliders: short ones, and ones that report only a percentage.
- On Xcode 26, `slider` sets values exactly, `rotate` and `displays` report landscape, and agent mode works in landscape.
- Agent mode can type into Safari's address field on iOS 27, into a field that shares its ID with another, and can tap an empty text field that shows a placeholder.
- `swipe --agent --ref` works on the Home screen, and `--distance` is now a fraction of the element, as its help says.
- An agent action that opens an app returns the app's screen, where it could return the Home screen's, and a read just after an app launches no longer comes back empty.
- Agent mode says a control is covered when a toolbar or the keyboard hides it, and says nothing was sent when a slider cannot be set.
- `axe remote` could not set up build installs on a Mac with a long name or one with accented letters.
- The AXe Mirror app shows an install failure on the build it happened to.
- Clearer error messages from `record-video`, `batch` and a simulator that is slow to answer.

Various other internal improvements to stability, performance, and code quality.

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
