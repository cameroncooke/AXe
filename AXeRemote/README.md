# AXe for Mac

A menu bar app for `axe remote`: a switch each for AXe Server (simulators and builds on your iPhone or iPad) and the Wireless Bridge (Xcode connected to an iPhone that has left your network, Beta), with what each is doing and who is connected. It starts nothing of its own. Every switch runs an `axe remote` command, and everything it shows comes from `axe remote status --watch`, so the app, a terminal and an agent all see and run the same services.

It needs an Apple silicon Mac with macOS 14 or later. A release has its own `axe` inside, at `Contents/Resources/axe`, laid out as a release of `axe` is.

## Layout

| Where | What |
|---|---|
| `Core/` | The `RemoteCore` package: everything that decides. The status model, the client that runs `axe`, the rules for starting a service again, and what the menu says. No AppKit. |
| `Sources/` | The app: status item and menu panel, the welcome, Settings, About, pairing and the bridge check-list. SwiftUI views in AppKit windows. Settings › Signing (`SigningSettings`) is a screen over `axe signing`: `axe` keeps the key and makes the payload. Its Sign In to Apple and Revoke are MirrorKit's `AppleKeySheet`, the same sheet AXe Mirror shows; a key it makes is handed to `axe signing add`. `-MirrorAppleSite http://127.0.0.1:<port>` as a launch argument points it at a stand-in for Apple's site. |
| `Sources/Viewer/` | Another Mac's simulators and builds in one window, laid out as Xcode's Device Hub is (`HubWindow`): a sidebar of the Mac's simulators and the apps it has builds of (`HubSidebar`), the one picked in the middle (`SimulatorCanvas`, `BuildsBrowser`), and an inspector (`SimulatorInspector`, `BuildInspector`). `HubState` holds what a window has picked and pops the simulator out into a window of its own and back. The session, the picture, its notices and the rules for what is listed are `MirrorKit`'s, the same code as the iOS app; here is only what is the Mac's own: the window's layout, the view a picture is drawn on and the mouse, trackpad and keyboard that work it (`SurfaceView`), the folding iPhone Duo's host (`FoldView`), and Connect to Another Mac. |
| `Resources/` | The icon and the status colours. |
| `Tools/` | `screenshots.py` (every screen as a picture), `update-key.swift` (the update key), `make-icon.swift` (the icon set). |
| `build-app.sh` | Builds the app around a copy of `axe`, builds the Wireless Bridge into it, and signs it. |
| `version.yml` | The app's own version, the one people see. |
| `project.yml` | The XcodeGen project. `AXeRemote.xcodeproj` is generated and not committed. |

## Build

With XcodeGen installed, `mise install` run once in the repository (it gets the Go that `mise.toml` names, which compiles part of the Wireless Bridge), and `axe` already built:

```bash
AXeRemote/build-app.sh --payload "$(swift build --show-bin-path)" --out /tmp/axe-remote
open "/tmp/axe-remote/AXe.app"
```

`--payload` is a folder with `axe`, its two frameworks and `AXe_AXe.bundle`: a `swift build` output folder, or a release's staged payload. Every build has the Wireless Bridge inside, in `AXeVPN` beside `axe`: the script builds it with [`AXeVPNAgent/build-host.sh`](../AXeVPNAgent/build-host.sh), which is what needs Go, and there is no option that leaves it out. The result is signed ad hoc and runs on this Mac only. To work on the app in Xcode instead, run `xcodegen generate` here, open `AXeRemote.xcodeproj` and set `AXE_REMOTE_AXE` in the scheme to the `axe` to use; with nothing inside it and nothing set, the app uses Homebrew's.

## Tests

The logic and the client are tested in `Core`, against a stand-in `axe` (`Core/Tests/RemoteCoreTests/Fixtures/fake-axe`) that a test scripts to crash, refuse to start, be too old or print rubbish:

```bash
cd AXeRemote/Core && swift test
```

`AXE_REMOTE_REAL_AXE=<path to axe> swift test --filter signingWithRealAxe` asks a real `axe` the signing questions the app asks, with a key made for the test in a folder of its own, so the stand-in and `axe` cannot drift apart.

The built app is tested end to end with the real `axe` inside it, as checks in the one e2e pool (`scripts/e2e_pool.py`, "AXe for Mac"). They start, kill and stop real services, in a records folder and preferences of their own:

```bash
scripts/e2e.py --tier e2e --only mac --check 'The AXe app'
```

The same run has the app show another Mac's simulator and work it (the Mac's `viewer` stage, which waits for the simulators' own checks to finish). A second AXe Server with its own records plays the other Mac. The app pairs with its code, opens the e2e iPhone simulator and is sent a click, keys, a drag, an Option-drag and a turn of the wheel through `AXE_REMOTE_COMMANDS`, each given to the window as the event a mouse or a keyboard makes; what arrived is read from the Playground on the simulator. It pops the simulator out into its own window, clicks it there and pops it back, and turns the keyboard switch off and on. Against a second Mac that offers builds it reads the rows the builds table lists (a row for each group, the newest open, a long group's older builds behind one row, no group rows for an app in one group), opens a group and finds it still open in a window opened afterwards, and passes a build on. On the e2e iPhone Duo it drags a half of the 3D Duo shut and clicks it open, and reads the simulator's hinge. The nearby checks play the device with `dns-sd` and a socket, which need no permission. The app's own list of nearby Macs is proven in `MirrorKit` (`NearbyTests`), because a copy of the app run by a test is not allowed onto the local network until someone at the Mac allows it.

`Tools/screenshots.py <AXe.app> <folder>` draws every screen in every state, from the stand-in, for looking at.

### What the tests use

Environment variables, read once as the app starts:

| Variable | What it does |
|---|---|
| `AXE_REMOTE_AXE` | Use this `axe`, before the one in Settings and the one inside. |
| `AXE_REMOTE_HOME` | Passed to `axe`: its records (keys, paired devices, services) go here and not in Application Support. |
| `AXE_REMOTE_DEFAULTS` | Keep preferences in this suite. |
| `AXE_REMOTE_STATE_FILE` | Keep a JSON file of what the menu shows: summary, icon, each service's row, activity, open windows. Also keeps notifications off. |
| `AXE_REMOTE_SHOW` | Open this at once: `menu`, `welcome`, `welcome:3`, `settings:devices`, `settings:macs`, `settings:signing`, `about`, `pair`, `bridge`, `connect`. |
| `AXE_REMOTE_COMMANDS` | A file the app reads lines from and does what they say, in the windows that show another Mac: `pair <code>`, `open <udid>`, `pick`, `pop out`, `click`, `drag`, `scroll`, `key`, `fold`, `zoom`, `send`, `snapshot` and the rest listed in `Sources/Viewer/TestCommands.swift`. The state file then also has `viewer`. |
| `AXE_REMOTE_NEARBY_NAME` | Read by `axe`: announce the Mac under this name, so that two hosts on one Mac can be told apart. |
| `AXE_REMOTE_SNAPSHOT`, `AXE_REMOTE_SETTLE` | Draw what `AXE_REMOTE_SHOW` opened to this PNG after this many seconds, then quit. |
| `AXE_REMOTE_PICTURE_TIME` | Hold the welcome pictures at this moment of their loop, in seconds, so a picture of one is the same every time. |
| `AXE_REMOTE_APPEARANCE` | `dark` or `light`: show the app in that appearance, whatever the Mac is in. |
| `AXE_REMOTE_CHECK_UPDATES` | Look for an update as the app starts. |

## Releases

Every release of `axe` ships the app with that `axe` inside: `scripts/release.sh` needs nothing extra. The release workflow builds `axe`, stages and verifies it as before, then runs `scripts/remote-app.sh`:

1. `package` builds the app around the staged `axe`, signs it with the Developer ID, makes `AXe.dmg`, has Apple notarise it and staples the answer.
2. `smoke-test` takes the app out of the image as someone installing it would, checks its signature, Gatekeeper's verdict and the `axe` inside, and runs it once.
3. `appcast` signs the image with the update key and writes `appcast.xml`, with the release's changelog section as its notes.

Both are attached to the GitHub release. Installed apps read `https://github.com/cameroncooke/AXe/releases/latest/download/appcast.xml`, so publishing the release is what offers the update. A staging build gets an app with updates off; a prerelease gets an app and no appcast, since "latest" is never a prerelease.

The app has a version of its own, the one people see, in `version.yml`: 1.0 for its first release. Every release of `axe` ships a new app, so raise it for every release; `scripts/release.sh` stops if it is still the last release's. What an update compares is the build number: the three numbers of the version of the `axe` inside and one more, `.1` for a release and `.0` for a prerelease or staging build, so a prerelease updates to its release.

The Wireless Bridge's runtime (`axe-vpn-host`, `axe-vpn-stack`, `axe-pair-listen` and three scripts) is inside every app, because building the app builds it. The release gets Go from mise for that, the version `mise.toml` names, and `smoke-test` checks the runtime is there and signed. An `axe` installed alone, from Homebrew, has no bridge: that `axe` says so, and the app is how to get it.

### The update key

An app only installs an update signed with the key whose public half it was built with. That key is made once, by the owner, and the same key signs every release from then on. Until it exists, `scripts/release.sh` and the release workflow stop with a message that points here.

```bash
swift AXeRemote/Tools/update-key.swift make ~/axe-remote-update.key > AXeRemote/update-key.pub
gh secret set SPARKLE_PRIVATE_KEY < ~/axe-remote-update.key
```

Commit `AXeRemote/update-key.pub`. Put `~/axe-remote-update.key` somewhere that will outlive this Mac, such as a password manager, then delete the file. If the key is lost, apps already installed can never be updated: people would have to download the next version by hand. Sparkle's own `generate_keys` makes the same kind of key in the login keychain, if you would rather keep it there (`generate_keys -x <file>` exports it for the secret).

### Trying an update by hand

Build two versions against a local feed, serve the newer one, and let the older one find it:

```bash
swift AXeRemote/Tools/update-key.swift make /tmp/u/key > /tmp/u/update-key.pub
AXeRemote/build-app.sh --payload "$(swift build --show-bin-path)" --out /tmp/u/old --build 0.9.0.1 \
  --feed-url http://127.0.0.1:8765/appcast.xml --update-key "$(cat /tmp/u/update-key.pub)"
```

Build 0.9.1.1 the same way into a disk image, write its appcast with `scripts/remote-app-appcast.py`, serve the folder with `python3 -m http.server`, and start the older one with `AXE_REMOTE_CHECK_UPDATES=1`. A feed over plain http also needs `NSAllowsLocalNetworking` in the test builds' Info.plist; a release's feed is https.
