# AXe Remote for the Mac

A menu bar app for `axe remote`: a switch each for AXe Server (simulators and builds on your iPhone or iPad) and the Wireless Bridge (Xcode connected to an iPhone that has left your network, Beta), with what each is doing and who is connected. It starts nothing of its own. Every switch runs an `axe remote` command, and everything it shows comes from `axe remote status --watch`, so the app, a terminal and an agent all see and run the same services.

It needs an Apple silicon Mac with macOS 14 or later. A release has its own `axe` inside, at `Contents/Resources/axe`, laid out as a release of `axe` is.

## Layout

| Where | What |
|---|---|
| `Core/` | The `RemoteCore` package: everything that decides. The status model, the client that runs `axe`, the rules for starting a service again, and what the menu says. No AppKit. |
| `Sources/` | The app: status item and menu panel, the welcome, Settings, About, pairing and the bridge check-list. SwiftUI views in AppKit windows. |
| `Resources/` | The icon and the status colours. |
| `Tools/` | `screenshots.py` (every screen as a picture), `update-key.swift` (the update key), `make-icon.swift` (the icon set). |
| `build-app.sh` | Builds the app around a copy of `axe` and signs it. |
| `project.yml` | The XcodeGen project. `AXeRemote.xcodeproj` is generated and not committed. |

## Build

With XcodeGen installed, and `axe` already built:

```bash
AXeRemote/build-app.sh --payload "$(swift build --show-bin-path)" --out /tmp/axe-remote
open "/tmp/axe-remote/AXe Remote.app"
```

`--payload` is a folder with `axe`, its two frameworks and `AXe_AXe.bundle`: a `swift build` output folder, or a release's staged payload. The result is signed ad hoc and runs on this Mac only. To work on the app in Xcode instead, run `xcodegen generate` here, open `AXeRemote.xcodeproj` and set `AXE_REMOTE_AXE` in the scheme to the `axe` to use; with nothing inside it and nothing set, the app uses Homebrew's.

## Tests

The logic and the client are tested in `Core`, against a stand-in `axe` (`Core/Tests/RemoteCoreTests/Fixtures/fake-axe`) that a test scripts to crash, refuse to start, be too old or print rubbish:

```bash
cd AXeRemote/Core && swift test
```

The built app is tested end to end with the real `axe` inside it, as checks in the one e2e pool (`scripts/e2e_pool.py`, "AXe Remote, the Mac app"). They start, kill and stop real services, in a records folder and preferences of their own:

```bash
scripts/e2e.py --tier e2e --only mac --check 'AXe Remote'
```

`Tools/screenshots.py <AXe Remote.app> <folder>` draws every screen in every state, from the stand-in, for looking at.

### What the tests use

Environment variables, read once as the app starts:

| Variable | What it does |
|---|---|
| `AXE_REMOTE_AXE` | Use this `axe`, before the one in Settings and the one inside. |
| `AXE_REMOTE_HOME` | Passed to `axe`: its records (keys, paired devices, services) go here and not in Application Support. |
| `AXE_REMOTE_DEFAULTS` | Keep preferences in this suite. |
| `AXE_REMOTE_STATE_FILE` | Keep a JSON file of what the menu shows: summary, icon, each service's row, activity, open windows. Also keeps notifications off. |
| `AXE_REMOTE_SHOW` | Open this at once: `menu`, `welcome`, `welcome:3`, `settings:devices`, `about`, `pair`, `bridge`. |
| `AXE_REMOTE_SNAPSHOT`, `AXE_REMOTE_SETTLE` | Draw what `AXE_REMOTE_SHOW` opened to this PNG after this many seconds, then quit. |
| `AXE_REMOTE_CHECK_UPDATES` | Look for an update as the app starts. |

## Releases

Every release of `axe` ships the app with that `axe` inside: `scripts/release.sh` needs nothing extra. The release workflow builds `axe`, stages and verifies it as before, then runs `scripts/remote-app.sh`:

1. `package` builds the app around the staged `axe`, signs it with the Developer ID, makes `AXe-Remote.dmg`, has Apple notarise it and staples the answer.
2. `smoke-test` takes the app out of the image as someone installing it would, checks its signature, Gatekeeper's verdict and the `axe` inside, and runs it once.
3. `appcast` signs the image with the update key and writes `appcast.xml`, with the release's changelog section as its notes.

Both are attached to the GitHub release. Installed apps read `https://github.com/cameroncooke/AXe/releases/latest/download/appcast.xml`, so publishing the release is what offers the update. A staging build gets an app with updates off; a prerelease gets an app and no appcast, since "latest" is never a prerelease.

The app shows the three numbers of `axe`'s version. Its build number, which is what an update compares, is those and one more: `.1` for a release and `.0` for a prerelease or staging build, so a prerelease updates to its release.

The Wireless Bridge's runtime (`axe-vpn-host`, `axe-vpn-stack` and three scripts) is left out of a release until the bridge is ready for everyone; the app then says the bridge is not included. Setting the repository variable `AXE_REMOTE_BRIDGE` to `true` builds it and puts it inside. To try the bridge from the app before then, point Settings > Advanced at an `axe` that has `AXeVPN` beside it (see [the VPN agent](../AXeVPNAgent/README.md)).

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
AXeRemote/build-app.sh --payload "$(swift build --show-bin-path)" --out /tmp/u/old --version 0.9.0 \
  --feed-url http://127.0.0.1:8765/appcast.xml --update-key "$(cat /tmp/u/update-key.pub)"
```

Build 0.9.1 the same way into a disk image, write its appcast with `scripts/remote-app-appcast.py`, serve the folder with `python3 -m http.server`, and start 0.9.0 with `AXE_REMOTE_CHECK_UPDATES=1`. A feed over plain http also needs `NSAllowsLocalNetworking` in the test builds' Info.plist; a release's feed is https.
