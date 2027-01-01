# AXe Mirror and the developer VPN

`axe remote` serves this Mac's simulators and builds to AXe Mirror on iPhone and iPad. The optional developer VPN lets Xcode on the Mac reach one of the user's physical devices on another network, and pair with it there the first time. These services run independently. Use agent mode for UI actions once the target is available. The remote commands need an Apple silicon Mac with macOS 14.5 or later and take no `--agent` flag. The older `axe mirror` spelling still runs the original Mirror commands.

## Background hosts

Check `axe remote status --json` first. It returns `server` (the host that shares simulators and builds) and `bridge` (the developer VPN), each with a `state` (`stopped`, `starting`, `running`, `ready`, `connected`, `waiting`, `offline`, `failed` or `external`) and, when there is something to say, `detail`, `pid`, `devices` (who is connected), `activity` (what happened lately) and, on `server`, `pairRequest` (`name`, `at`) when a device on the local network has asked this Mac for a pairing code. A running `bridge` also has `title` (a word or two, such as "Waiting for iPhone"), `tone` (`good`, `busy` or `warn`), `step` (what it waits on) and, while a device is being paired with Xcode, `xcodePairing` with the `code` to type on the device. The object also has `xcodeSelected: false` when no valid Xcode is selected on the Mac: neither service starts until the user selects one with `sudo xcode-select -s <path to Xcode.app>`, so tell them and do not choose one yourself. `--watch` prints a new line each time it changes. To share simulators and builds in the background, use `axe remote service start server`. Use `axe remote service stop server` to end that host. On a Mac in the cloud both services end when the machine sleeps, and nothing starts them when it wakes: when `server` or `bridge` is `stopped` there and the user expects it running, start it again with the same `axe remote service start` command. Some cloud agents' Macs also stop them when your turn ends: there, when a step needs the user (a pairing code to type, the VPN to connect), say so and keep reading `axe remote status --json` in the same turn until it is done. An `external` host belongs to another session. Leave it running unless the user asks to stop it where it was started. Use the foreground host below for per-viewer events or a specific simulator.

The user may run these services from AXe for Mac, the menu bar app, which uses the same commands: a service it started shows here like any other, and it starts one again if it stops, so ask before stopping a service you did not start.

## Reach the user's iPhone or iPad from this Mac

Use this when the user wants a build installed, run or driven on their own device and the device is somewhere else: the usual case on a cloud Mac. The Developer VPN in AXe Mirror carries Xcode's connection, and this Mac's side of it is the bridge. The device need never have been on this Mac's network, and Xcode here need never have met it. It needs Xcode 27 or later selected on this Mac, the `AXeVPN` folder beside `axe`, Developer Mode on the device and AXe Mirror 1.3 or later. Mirror sessions and build delivery do not need it.

A device is paired twice, once each, and both are kept on this Mac's disk: with this Mac's host (step 1), and with Xcode on this Mac (step 4). A new cloud Mac is a new Mac, so on one the user does both again; the same Mac picked up later needs neither. Check before asking the user for anything.

1. `axe remote devices --json`. If the device is not listed, pair it as in [Pair a viewer](#pair-a-viewer). If it is listed with no `vpnDeviceID`, its `app` says why: an AXe Mirror older than 1.3 needs updating, and any other need only connect to this Mac once. No device is paired again for that.
2. Start the bridge and read what it says:

   ```bash
   axe remote service setup bridge --json   # the check-list as `steps` (`text`, `done`), and what is in the way as `problem` with a `code` (`oldXcode`: the selected Xcode is older than 27)
   axe remote service start bridge
   axe remote status --json
   ```

   A running bridge has a `title` ("Waiting for iPhone", "Enter the code", "Connected"), a `tone` and a `detail` sentence written for the user: pass `detail` on as it is. With several paired devices, `--viewer` takes the one meant, by name or ID.
3. Ask the user to open this Mac in AXe Mirror, then **Developer VPN**, then **Connect VPN**, and to approve the iOS prompt. This can disconnect another VPN.
4. Read `bridge.xcodeState`: `unknown` while this Mac finds out, then `paired`, or `notPaired`. For `notPaired`, ask the user to open Settings › Privacy & Security › Developer Mode on the device, tap this Mac under Other Devices and enter the device's passcode. The six-digit code Xcode makes is shown to them in AXe Mirror and in a notification; it is also `bridge.xcodePairing.code`, to give them if they ask. `pairing` means a code is waiting to be typed, `pairFailed` that a try did not finish and they tap the Mac again. This Mac is listed there only while the VPN is connected.
5. Wait for `bridge.state` to be `ready`: `connected` alone does not mean Xcode has the device. On mobile data alone a device refuses a new connection from Xcode, so `detail` asks for any Wi-Fi network, not this Mac's; once `ready`, the device can go back to mobile data.
6. Confirm with `xcrun devicectl list devices` and `axe doctor --udid "$DEVICE_UDID"` (the hardware UDID, not the viewer's ID) before [physical device actions](physical-device-reference.md). To build for the device on a Mac with none of the user's certificates, see [signing-reference.md](signing-reference.md). Report each install, debug or test result separately.
7. To finish: `axe remote service stop bridge`, and the user taps **Disconnect VPN**. `axe remote unpair "$VIEWER"` revokes the device's Mirror pairing and VPN access. Leave Xcode's pairing alone, and never run `devicectl manage unpair` unless the user asks.

For an AXe Mirror older than 1.3, the device must be one Xcode on this Mac already knows, seen once on this Mac's Wi-Fi: `axe remote capture --udid "$DEVICE_UDID"`, then `axe remote service start bridge --viewer "$VIEWER" --udid "$DEVICE_UDID" --lan "$LAN"`.

## Pair a viewer

```bash
axe remote pair            # code and QR code in the terminal
axe remote pair --json     # JSON lines instead of the QR code
```

- Shows a one-time code (`XXXXX-XXXXX`), and the same code as a QR code, for the user to scan or type in the app. It works once, for ten minutes.
- Blocks until a viewer pairs or the code expires. Run it in the background and read its output, or ask the user to run it in their own terminal, where they can scan the QR code.
- `--json`: a `code` line (`code`, `link`, `expires`, `relay`), then a `paired` line (`viewer`, `name`). Give the user the code to type.
- `--name <NAME>`: the name the app shows for this Mac. The host does not have to be running.
- A running host is listed in the app as a Mac nearby (Bonjour, the Mac's name only). A device that chooses it is asking for a code: the host prints `pairRequest` (`name`), and unless AXe for Mac is open to show one, run `axe remote pair` and give the user the code. Being listed pairs nothing. `axe remote --no-nearby` and `axe remote service start server --no-nearby` keep the Mac off the list.
- A paired viewer is also how this Mac gets the user's signing key: `axe signing request` here has the viewer ask its owner, and when they allow it the host prints `signing: key … kept from a paired device` to standard error and `axe signing status` shows the key ([signing-reference.md](signing-reference.md)).
- A paired viewer can see and touch any simulator this Mac hosts, and on a host started without `--udid` it can boot, create, shut down and delete simulators, so pair only when the user asks.

## Host a simulator

```bash
axe remote mirror --udid <UDID>   # this booted simulator only
axe remote                        # the user chooses, boots or creates a simulator in the app
```

- Use `--udid` when you know which simulator the user should see, such as the one you are testing on. Use plain `axe remote` when the user wants to pick or make a simulator from their phone; see "Let the user choose" below.
- Long-running: it runs until SIGINT (Ctrl+C), SIGTERM or SIGHUP. Start it in the background and read its output; never wait for it to exit.
- One JSON line per event on stdout, logs on stderr. In order: `relays`, `endpoint` (`hostID`), `ready` (`udid`, `relay`); then for each viewer `viewerConnected`, `streaming` (`width`, `height`), `path` (`kind`: `direct` or `relay`) and `viewerDisconnected`; `stopped` at exit. Every value is a string. A viewer's events also carry `viewer` (its ID, as `axe remote devices --json` lists it) and `viewerName`, since several viewers can be connected at once.
- `ready`: a paired viewer can connect now. Tell the user to tap this Mac in the app.
- `refused` (`viewer`, `reason`): a viewer that is not paired tried to connect; pair it first. `unpaired` (`viewer`): a connected viewer was removed with `unpair` and its session closed. `error` (`message`): report it; a host that cannot listen for viewers prints one and exits with a failing status.
- `warning` with `code` `relayUnreachable`: no relay has answered for 20 seconds, so no viewer can find this Mac yet. Tell the user to check the Mac's internet connection; the host keeps trying.
- `warning` with `code` `localNetworkBlocked`: macOS is keeping this process off the local network, so a viewer on the same network goes through the relay: it reconnects once when it arrives and its stream is slower. Viewers on other networks are not affected. Tell the user to allow the app `axe` runs from (their terminal, or the app you run in) in System Settings > Privacy & Security > Local Network. The host asks macOS again when the next viewer on the same network connects, so it does not need restarting.
- `rotated` (`udid`, `orientation`): the simulator's screen turned, by the viewer or anything else. Take a new capture before your next input: coordinates are in the new orientation.
- iPhone Duo host: the viewer can fold, open and turn the simulator and set its hinge angle. It never folds by itself: only when the user folds it in the app. One exception: a Duo that is shut with its inner screen still lit, which iOS often leaves it in after it has stood half open on the home screen, has its hinge opened to 8 degrees and shut again while a viewer is watching it, so that its outer screen lights; `screenChanged` follows. `screenChanged` (`udid`, `screen`: `outer` or `inner`): the other screen is now lit. `folded` (`udid`, `posture`: `closed`, `tabletop`, `book`, `open`, or `angle` for an angle set by hand): a fold the viewer asked for is done. `warning` with `code` `foldFailed`: it was not. After any of these, read `axe displays` and take a new capture before your next input.
- Any number of paired viewers at once, each with its own session: none takes another's place, each chooses its own simulator on a host without `--udid`, and each has its own Builds. On a `--udid` host, or when two choose the same simulator, they all see it and can all touch it. A viewer's touches (one or two fingers) and its Home, app switcher and Lock buttons act on the simulator, so take a new agent capture before your own next input.

## Let the user choose

Plain `axe remote` opens no simulator at first. In the app the user sees a menu for this Mac, Simulators and Apps (tapping Apps lists the apps the Mac has builds of, on the menu itself); under Simulators they see its iPhone and iPad simulators, tap one (a shut-down one is booted first, which can take a minute) or create a new one from a name, a device and an iOS version. You learn which simulator they are on from the host's events, so keep reading them:

- `ready` has no `udid`. Tell the user to tap this Mac in the app and choose a simulator.
- `simulatorCreated` (`udid`, `name`, `model`, `os`): the user made a new simulator.
- `simulatorSelected` (`udid`, `name`): this simulator is booted and now on the user's screen. Use this `udid` for your own commands when the user says "use this simulator"; the app also lets them copy it and paste it to you.
- `simulatorReleased` (`udid`): the user left that simulator. It stays booted, also after the host stops, unless a `simulatorShutDown` follows; shut it down yourself with `axe shutdown --udid <UDID>` only if the user asks.
- `simulatorShutDown` and `simulatorDeleted` (`udid`, `name`): the user shut that simulator down or deleted it from the app. Stop using that `udid`; a deleted simulator is gone with everything in it.
- `unresponsive` (`udid`, `reason`): the simulator stopped answering; the app offers the user a restart. `simulatorRestarting` (`udid`, `name`): the user restarted it; apps running in it were closed, so wait for `simulatorSelected` and start your work in it again. `simulatorServiceRestarted` (`udid`): the user restarted the Mac's simulator service because restarting that simulator did not help; every simulator on the Mac was shut down, so boot the ones you were using again and start your work in them again. `responsive` (`udid`): it answers again without a restart. Never restart it yourself unless the user asks.
- Builds to install: to put a build of the user's app on their own device, run `axe remote build --project <project> --scheme <scheme> --notes "<what changed>" --json` (or `--workspace`), or `axe remote publish <ipa> --json` for an IPA already signed for Ad Hoc distribution. AXe checks the IPA and refuses one iOS would not install, with the reason; fix that and build again. A running host offers the build in the AXe Mirror app within a few seconds, on the Mac's menu once the user taps Apps: with builds of one app the user sees that app's builds, newest first, and taps the build, then Install; with builds of several apps they tap the app first, or hold the app down and choose Install Latest Build; `--notes` is shown as the build's release notes, so write what changed for the person installing it. When your builds are one line of work among several on the same app (a feature branch, a worktree, an experiment), publish every one of them with `--group "<name>"`, and say what the line of work is with `--group-description "<a line>"`: the app lists an app's builds under their groups, each with its description, so the user can tell your builds from another agent's and from the app's ordinary builds. Use one short name for the whole line of work (the feature, not the branch's full name) and the same spelling each time, because a different spelling is a different group. Without `--group` a build goes in the app's ordinary list, which is right for a build that is not one of several lines of work. `axe remote builds --group <id> "<name>" ["<description>"]` puts a build already published in a group, and an empty name takes it out. Host events: `buildsChanged` (`count`, `newest`): the build is on the user's screen. `installRequested` (`bundleID`, `name`, `version`, `build`): the build reached the device and was handed to iOS. That is not proof it installed: iOS installs it itself and neither end sees the result, so ask the user, or check the app's version another way. `buildPassedOn` (the same fields, and `to`): the user sent the build from AXe for Mac to the devices connected to this Mac; `to` names those offered it and is empty when none was connected, so it is not an install either. The build reaches the device over the mirror's own connection, so the user needs the AXe Mirror app open and connected to this host and nothing else: no VPN, no link to open. If the user cannot install from the app (it is not installed yet, or iOS refuses to replace the copy that is), a build also has a web page when the host was started with `--web-url <https address>`: the publishing commands and `axe remote builds --json` then give each build's `page_url`, which the user opens in Safari on the device and taps Install. The pages are served on the Mac itself and reached through whatever HTTPS address the user has put in front of it; AXe does not set that up, so give a `page_url` only when the JSON has one, and never invent or alter it. The first Install on a device opens a one-time setup in the app (a certificate the user installs and switches on in Settings; the app shows the taps as a video that floats over Settings), so tell the user to expect it. The JSON a publishing command prints has `devices_covered` and `devices_not_covered`, the names of this Mac's devices the build will and will not install on: if the user's device is not covered, say so, and that it must be registered with their developer account and the app built again with `--allow-provisioning-updates`. `axe remote builds --json` lists what is published and how much room leftovers take. Manage the store with `--remove <id>` (repeatable), `--keep <n>` (newest n of each app, and of each of an app's groups), `--notes <id> "<text>"` and `--clean` (which also removes archives kept with `--keep-archive`); never remove a build the user did not ask you to. Removing a build does not uninstall it from a device.
- `macBusy` (`load`, `cpu`): this Mac has been overloaded for ten seconds (load per core over 1.5 with its processors nearly all in use); simulators may answer late or time out without being stuck, so expect slow commands. `macNotBusy` follows when it has been quiet for ten seconds.
- `warning` with `code` `viewerTooOld`: the user's app is older than 1.2 and cannot show the list. Tell them to update it, or host with `--udid`.

## Viewers

```bash
axe remote devices --json
axe remote unpair <NAME_OR_ID>
```

- Only paired viewers can connect. `axe remote devices --json` prints `{viewers: [{id, name, paired, vpnDeviceID?, app?}]}`. `app` (`product`, `version`, `features`) is what the device's app said it is when it paired or last connected; an AXe Mirror older than 1.3 says nothing. When a feature is missing, the command's message names the version the other side runs and the one it needs, so relay it as written.
- `unpair` takes a name, an ID or the first six or more characters of an ID, and closes that viewer's open session at once. A second device with a name already paired is listed with a number ("iPhone 2"). A name that matches several viewers is refused; use the ID.
- `pair --relay-url <URL>`: the QR code carries the relay, a typed code does not; tell the user to scan.

## Demo host

```bash
axe remote mirror --udid <UDID> --demo --demo-app <BUNDLE_ID>
```

- Needs `--udid` and `--demo-app`: a demo's visitors never get the list, and without an app to keep them in the command is refused. Public: any viewer may connect without pairing, one at a time. It is kept inside that one app: no hardware buttons, no touches that start at the top or bottom edge, a capped bitrate, and touches are dropped and the app brought back whenever another app is in front. The app is started with `--launch-arg demo=1` for each visitor; the host stops with an `error` event if it cannot be started. It uses its own key.
- Start one only when the user asks for a demo host.

## Network

- Encrypted from end to end. The devices connect directly when they can and through a relay when they cannot.
- `--relay-url <URL>` on `remote`, `remote mirror` and `remote pair` uses that relay and no other. An address that is not an http or https address is refused.
