# Using a paired development device away from the Mac

These standalone prototypes use Xcode 27.3 and the Python 3 supplied with Xcode.
They do not change AXe, device trust, Developer Mode or the Mac's networking settings.
Neither requires a foreground helper on the phone. A UI test can still need an
unlocked device, and Xcode can still require preparation or user approval.

| Route | Where Xcode sees the device | Evidence on 12 December 2026 |
| --- | --- | --- |
| `bridge.py` | Agent Mac | The Duo kept its Xcode tunnel on mobile data. Reads, install, launch, console and an LLDB breakpoint in the app worked. A new pairing connection failed on mobile data. |
| `station.py` | A second Mac beside the device | SSH transfer, install, background launch and LLDB verified with both SSH endpoints on one Mac. |

## Direct VPN experiment

Use one paired device. Put the Mac and phone on the same private VPN, for example
Tailscale. The Mac needs a trusted IPv4 Wi-Fi or Ethernet interface. The phone
needs an address routed through a Mac `utun` interface. Keep Apple's services
off the public internet. Restrict VPN access to the development machines.

Set `UDID` to the paired phone's hardware ID and `PHONE` to its VPN IPv4 address.
Run these commands from this directory. Choose the Mac's active, trusted LAN
interface. Check `route -n get default` and `ipconfig getifaddr en10`. Replace
`en10` below if needed. The interface only gives the relay its address. The
record itself is published on the loopback interface (`dns-sd -i lo0 -P`), so
Apple's daemon finds it once and connects from the relay's own address. A
record published on Wi-Fi or Ethernet is heard back on the other when the Mac
is on both. The daemon then picks either, and a connection from one interface
to the other's address never completes. That was the cause of the runs where
"en0 worked" one day and "en10 worked" the next.

### Mobile handoff with only one home network

1. Capture the phone on home Wi-Fi as in step 1 below. Disconnect USB. Keep
   Tailscale connected on both devices. Switch the phone to mobile data.
2. Wait for `xcrun devicectl list devices` to show the phone as unavailable.
   A stale Wi-Fi address can remain in Apple's discovery cache for over a minute.
   Start the bridge on the Mac.

   ```sh
   python3 -B bridge.py serve "$UDID" "$PHONE" --lan en10 --wait-for-wifi
   ```

3. At `waiting-for-wifi`, rejoin home Wi-Fi on the phone. The bridge tries
   the saved pairing port, and any port the phone's own advert names once the Mac
   sees it again (`live-port`), for up to three minutes. The phone takes a new port
   whenever that service restarts: a Duo saved on 49152 was on 55857 nine days later,
   and the saved port alone waited the three minutes out. When the service answers,
   it publishes the saved record and lets Apple negotiate the development tunnel.
   Timing matters. If the direct route wins there will be no verified relay traffic.
4. Wait for `forwarding` for both control and tunnel, then `ready`. Switch
   the phone back to mobile data. Keep the bridge running. Confirm a fresh
   lock-state read and increasing tunnel traffic. The initial pairing connection
   can close while the data tunnel stays usable. Closing the bridge then loses
   the session. To stop it use Ctrl-C, or send SIGTERM to its process.

The successful run used ordinary `serve` during the brief interval when
the Duo had rejoined Wi-Fi and Xcode still reported it unavailable.
`--wait-for-wifi` automates that timing. Its handshake was checked against
the iPad. A second full handoff with that option has not been run.

### If the phone is already away

Join a remote Wi-Fi network or another phone's hotspot. Leave Tailscale on.
On the phone, a Bonjour browser such as [Discovery](https://apps.apple.com/gb/app/discovery-dns-sd-browser/id305441017)
can display TXT records. Check for the phone's own `_remotepairing._tcp.` service.
Visibility on the Duo is unverified. A Mac on the phone's Wi-Fi can also read the
service with `dns-sd -Z _remotepairing._tcp local.` without pairing.

Transfer just the port and TXT fields to the agent Mac over a trusted channel.
Use a private text file outside the repository. Put one `key=value` per line.
Use `port` for the decimal service port. Copy `identifier`, `authTag`, `ver`,
`minVer` and `flags` exactly as advertised. Do not include credentials or pairing keys.

```sh
python3 -B bridge.py serve "$UDID" "$PHONE" --lan en10 --record "$RECORD"
```

The bridge probes the specified port and republishes the record on the trusted
Mac LAN for this run only. It holds Apple's connections until the live Apple log
matches the supplied identifier to the requested hardware UDID. Check for
`identity-matched`, then continue with step 3 below. This removes the need for
a shared LAN at capture time. It cannot activate a closed listener on the phone.

### If the phone starts at home

1. Connect the phone to the Mac's Wi-Fi, unlock it and check that Xcode has paired it.

   ```sh
   xcrun devicectl list devices
   python3 -B bridge.py capture "$UDID"
   ```

   Capture matches a live `_remotepairing._tcp` record against Apple's device
   identity log from the last 90 minutes. It saves the advertisement and both device
   IDs in `~/Library/Application Support/AXe/remote-device/<UDID>.json` with mode 0600.
   It never reads pairing keys. The advertisement can rotate. Repeat capture if
   Apple stops recognising it. Delete that file to forget the capture.

2. Disconnect USB. Join another Wi-Fi network or another phone's hotspot.
   Wait until CoreDevice reports the phone unavailable on the agent Mac.
   Use the TCP port from capture and the Mac's trusted interface.

   ```sh
   python3 -B bridge.py probe "$PHONE" --port 49152
   python3 -B bridge.py serve "$UDID" "$PHONE" --lan en10
   ```

   A handshake shows the service answered. It cannot verify the device identity.
   A refusal can mean a changed port, inactive service or network policy. Check
   the VPN and Wi-Fi before retrying. The probe accepts a private LAN address
   for diagnosis. The bridge pins outgoing connections to the VPN interface.

3. Leave the process running. Wait for a JSON `ready` event. In a second terminal,
   check the device and run the usual development tools.

   ```sh
   xcrun devicectl device info lockState --device "$UDID" -q -j -
   xcrun devicectl device info processes --device "$UDID" -q -j -
   xcodebuild -scheme "$SCHEME" -destination "platform=iOS,id=$UDID" build
   xcrun devicectl device install app --device "$UDID" "$APP"
   xcrun devicectl device process launch --device "$UDID" --start-stopped "$BUNDLE" -q -j -
   ```

   Set `APP` to the signed Debug app path and `BUNDLE` to its identifier.
   Use `result.process.processIdentifier` for `PID`. Supply the matching local
   app to LLDB and wait for the stop before entering debugger commands.

   ```sh
   xcrun lldb --no-lldbinit "$APP" -o "device select $UDID" -o "device process attach -p $PID"
   ```

   For a separate console run or an existing test scheme, use the following commands.

   ```sh
   xcrun devicectl device process launch --device "$UDID" --console "$BUNDLE"
   xcodebuild test -scheme "$SCHEME" -destination "platform=iOS,id=$UDID"
   ```

4. To check mobile handoff, first confirm the relay is active on Wi-Fi.
   Switch the phone to cellular, leave the VPN on and repeat the live reads.
   Verify increasing inbound counts, a fresh install and a breakpoint with USB
   disconnected. To check new connections separately, run the pairing probe
   again on cellular while keeping the data tunnel open. A lost tunnel may require Wi-Fi to restart.
   Do not assume a successful handoff means a cold start will work.

### Staying in front at home

`server.py --udid` no longer waits for the VPN to start the relay. It runs `bridge.py front` for as long as it runs, and tells it on standard input which route to the device to use: `lan` while the VPN is off, `vpn <agent socket>` once it is connected.

- While the VPN is off the relay publishes the device's record on `lo0` and forwards over the Mac's own network. Apple's daemon comes to the relay the next time it has no control connection to the device, which is when the device joins the network. The relay cannot take a control connection the daemon already has straight to the device: only the device leaving the network ends that one.
- The daemon dials the advert it matched to the device last. The relay puts its own back in that place whenever the device's own advert is matched (`front advert-renewed`). It publishes the record again under a new service name and then takes the old one down: the daemon notices a new name within about a second every time (three of three, 22 December), where the same name put back is noticed once and then ignored unless it has been gone for four seconds.
- When the VPN connects, the relay checks that the device answers through it, renews the advert and closes the daemon's control connection. The daemon dials the relay again and adds a connection to the tunnel it already has, on the tunnel's own port, which now goes through the VPN. The relay then closes the tunnel's connection over the home network and the tunnel carries on (`moving`, `front moved`, `ready`). Measured on the Duo on 21 December 2026: 12 seconds from the VPN connecting to moved, then `devicectl` details, processes and a launch in 1.8 to 2.7 seconds each on 5G.
- While the VPN is up the relay says `connecting` (or `moving` when it was already in front) and asks for something only on evidence:

  | What the relay knows | What it says | What the person is asked |
  | --- | --- | --- |
  | Xcode is at the relay and the device answers, or has not yet failed to | `connecting` | nothing |
  | Xcode is at the relay, the device has refused three rounds over eight seconds, and its VPN says it is on mobile data | `needs-wifi` | join any Wi-Fi network |
  | The same, and the device says it is on Wi-Fi (after 30 seconds) or does not say (after 12) | `not-answering` | nothing; said as not answering |
  | Xcode is not at the relay and CoreDevice lists the device connected, twice running | `waiting-for-local-disconnect` with `path` `wifi` or `usb` | Wi-Fi off for a minute, or the cable out |
  | The device then leaves CoreDevice's list | `waiting-for-wifi` | keep Wi-Fi off a little longer |
  | CoreDevice does not answer, or the device is not listed and nothing was asked | `connecting` | nothing |
  | A live read moved data through the relay on the VPN | `ready` | nothing |

  The device's network comes from its own VPN (`vpn-developer-service` with `path online= wifi= cellular=`), which `server.py` passes on as a `path` line. The device says it again every 5 seconds, because a report is one datagram and a lost one is not sent again; the log keeps the first on a connection and each change. A report the relay has not heard for 20 seconds counts as the device not saying, so a stalled link or a sleeping device is never asked to join Wi-Fi on old news. `e2e-results/vpn-bridge-20261221/front-report/report_check.py` plays each row against stand-ins.

The 39-second check, measured on 22 December 2026:

- Apple's daemon watches the address of each control connection (`CUNetLinkManager`). For one that runs through the relay that address is this Mac's own, which never becomes reachable to it: `Unknown -> Unreachable` a median 39.0 seconds after the connection is made, 756 times out of 756 between 19 and 22 December (`e2e-results/vpn-bridge-20261221/arp-study`). The daemon then drops the connection (`reported the device as unavailable using ARP`) and dials the advert it matched last. Loopback fails at once. Nothing the relay can do from user space stops the check, so the relay is built to not mind it.
- Each time the daemon comes back it adds a connection to the tunnel it has and goes on using the one it had (`Not migrating ... because priority 0 is lower than 0`). The relay used to close the older one, which made the daemon move the tunnel every 39 seconds (`Migrating primary connection ... due to failure of previous primary`): the byte count started again and one live read in a few fell on the gap, which the status showed as `waiting`. The relay now closes the newcomer and leaves the tunnel where it is, and one failed read after `ready` is not reported. Not yet run on a device.
- At home the dropped connection goes back to the relay only while the relay's advert is the one matched last. The relay renews it within two seconds of the device's own being matched. Whether that keeps the relay in front for hours at home has not been run.
- A direct control connection cannot be made to end from the Mac. Publishing the device's record at an address nothing answers on (`192.168.4.250` on `en0`) for 86 seconds, and withdrawing it while it was the connection's current endpoint, both left the connection up. So when Xcode is direct as the VPN connects, only the device leaving that network moves it.

`bridge.py serve` is the earlier flow, kept for the experiments below.

### How the bridge works

The Mac republishes the captured Bonjour metadata on the specified LAN. Other
machines on that LAN can see the record. The relay listens on the Mac's LAN address
at TCP 49151. It accepts local connections whose client socket appears under
`remotepairingd` in `nettop`. This check depends on macOS format and visibility.
Apple authenticates the peer. The relay copies the encrypted stream unchanged.

The phone assigns a separate TCP port to the device tunnel. The bridge watches
the Apple daemon's log for the requested UDID and the relay address. It binds
that port and the next eight locally because the first attempt can arrive before
the log. It makes no outbound connection to those ports until the Mac connects.
This prediction can fail if ports jump or are busy. A notification observer
keeps CoreDevice active, as in AXe's `PhysicalDeviceTunnelHold.swift`.

`ready` requires a connected network tunnel, a fresh lock-state reply for the
expected CoreDevice ID and bytes from the peer on the same open tunnel socket
during the read. The count is supporting evidence. It cannot identify the
contents of an encrypted packet. Keep the phone off the Mac's LAN during
verification. The process exits on USB selection, a detected LAN address or VPN
interface change, or 90 seconds without verification. Stop before switching
the Mac to an untrusted LAN. Use Ctrl-C to withdraw the record and stop helpers.

The approach builds on [RoamRun's relay observations](https://github.com/mh-mobile/RoamRun/blob/main/docs/how-it-works.md)
and the [RemotePairing protocol description](https://jkcoxson.com/blog/rppairing-spec).
[RoamRun](https://github.com/mh-mobile/RoamRun/blob/main/docs/away.md) and
[iOS OTA](https://github.com/lyo-zjz/iOS-OTA) report Wi-Fi to cellular handoff.
[RemotePair](https://entner.org/en/apps/remotepair/) describes a Wi-Fi requirement.
[Apple TN3158](https://developer.apple.com/documentation/technotes/tn3158-resolving-xcode-15-device-connection-issues)
describes potential interference between VPNs and Xcode's device connections.

## Station over SSH

Use an already trusted SSH host alias with a verified host key, noninteractive
authentication and the same Xcode version. Pair the device with that Mac and
connect it via USB or local Wi-Fi. The station can use a mobile uplink. The
agent Mac builds and signs. Only the app or test products cross SSH. The station
must be trusted with the binaries and debugging access.

```sh
python3 -B station.py lab "$UDID" state
python3 -B station.py lab "$UDID" processes
python3 -B station.py lab "$UDID" stage "$APP"
python3 -B station.py lab "$UDID" install "$APP"
python3 -B station.py lab "$UDID" launch --no-activate --start-stopped "$BUNDLE"
python3 -B station.py lab "$UDID" debug "$APP" "$PID"
python3 -B station.py lab "$UDID" console "$BUNDLE"
```

Use the launch PID for debug. Use console for a separate run. Background
launch depends on the app and platform. Stage transfers the app, verifies its
signature and deletes the temporary copy. Install and debug each transfer a
fresh copy. Check the station's `/tmp/axe-products.*` directories if SSH fails
during cleanup. No agent or service is installed by the script.

Run this from the project directory for an existing test scheme with a new
output path. The station returns Xcode output and the command exit code.

```sh
xcodebuild build-for-testing -scheme "$SCHEME" -destination 'generic/platform=iOS' \
  -testProductsPath "$PWD/Run.xctestproducts"
python3 -B station.py lab "$UDID" test "$PWD/Run.xctestproducts"
```

## Verification handoff

12 December 2026, AXe base `c26cb4a2a`, Xcode 27.3 (27C5035i), iPadOS 27.2.1.
The commands above use placeholders to keep device IDs and private addresses out
of source control. No AXe product commands changed.

| Check | Observed result |
| --- | --- |
| Capture and probe against the iPad Wi-Fi address | Matched the hardware ID. Protocol 26 and incoming tunnels allowed through the loopback TCP relay. |
| Republish the saved record for 10 seconds with `dns-sd -i en0 -P` | Apple's log matched the saved identity and reused the existing control channel. A local-only publication produced no observed match. |
| `serve` with the wired iPad, local client on port 49151 | Refused the existing connection. A separate listener check rejected the non-Apple client. |
| Remote record input | Converted the iPad's saved advertisement to one field per line. Read it through `remote_record`, republished it on en0 and observed `identity-matched` from the live log watcher. This checked identity resolution only. |
| Duo outside home on mobile data only | The owner confirmed the uplink. Tailscale ping answered. TCP 49152 refused both IPv4 and IPv6. A later capture on home Wi-Fi confirmed port 49152 and protocol version 26. |
| Playground | Copied `AxePlaygroundApp` to a temporary directory. Ran `xcodegen generate`, then the build below. Installed and launched in the background on USB. |
| LLDB | Without a local target, batch attachment gave an invalid target and LLDB crashed. With the matching app loaded, `breakpoint set -n main`, `continue`, `bt 3` and `process detach` worked. |
| Logging | `DEVICECTL_CHILD_DYLD_PRINT_LIBRARIES=1` with `--no-activate --console --timeout 6` returned 2,777 dyld lines before timeout. `log collect --device-udid` required root and was not elevated. |
| SSH | Used a temporary key pair and a loopback-only OpenSSH connection to this Mac. Ran state, processes, stage, install, launch and debug as above. LLDB stopped at the app's main function. Removed the temporary keys. No second Mac or internet link was exercised. |
| Cleanup | Stopped the separate RemotePlayground app. `devicectl device uninstall app` returned CoreDevice 3003, IXErrorDomain 22, “Uninstall prohibited”. The original playground process remained running. |
| Tests | Built the existing Weather scheme with `build-for-testing` and the project team override. No test execution. The iPad prohibited app removal. No additional test apps installed. |

```sh
xcodebuild -project AxePlayground.xcodeproj -scheme AxePlayground -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$D/ProbeBuild" \
  PRODUCT_BUNDLE_IDENTIFIER=com.cameroncooke.AXe.RemotePlayground \
  INFOPLIST_KEY_CFBundleDisplayName=RemotePlayground build
```

### Duo over mobile data, 12 December 2026, GMT

Xcode 27.3, iPhone Duo on iOS 27.3 (24C65). No USB cable or second Mac.
The owner confirmed both Wi-Fi to mobile switches. Tailscale remained on.

| Time | Observation |
| --- | --- |
| 18:34 | First attempt failed. A standby TCP socket opened over the VPN, but Apple kept using the direct Wi-Fi endpoint. A live lock-state read timed out even while inventory said connected. The bridge timed out after 90 seconds. |
| 18:36:09 | Wi-Fi came back. The pairing probe succeeded while CoreDevice still showed unavailable. Started `python3 -B bridge.py serve "$UDID" "$PHONE" --lan en10`. |
| 18:36:16 | Apple chose the Mac's relay port 49151 for control, then TCP 55837 for tunnel 57. The relay connected to the phone on ports 49152 and 55837 over utun8. First `ready` showed 67,673 bytes received. |
| 18:37:07 to 18:37:12 | On mobile data, a new probe to 49152 failed. The existing 55837 socket received 214,277 then 298,754 bytes. Lock-state and process queries succeeded and returned the expected ID and 417 processes. |
| 18:37 | Xcode listed the Duo as a destination. `axe doctor --udid "$UDID"` passed all checks. AXe 2.2.0 restricted `axe displays` to simulators. `devicectl device info displays` worked. The control channel closed at 18:37:46. |
| 18:38 | Updated the existing signed AxePlayground app on the Duo. Read back version 1.0, build 1. Launched in the background. The console returned 2,261 dyld lines. The first LLDB session stalled during symbol loading and was stopped. |
| 18:41 | LLDB attached to the second launch with symbol preloading off and a 16384-byte cache line. It stopped in `dyld` at `_dyld_start`. After continuing, system symbols were still loading six minutes later. Stopped this debugger before retrying. |
| 18:48 | The third launch used the minimal symbol settings below. LLDB hit a one-shot breakpoint at `_dyld_start + 8` and stepped one instruction to `+12`. Continued at 18:48:36. |
| 18:54 to 18:55 | About six minutes after continuing, the app stopped at breakpoint 1.1 in `AxePlayground.debug.dylib`, function `main`, file `AxePlaygroundApp.swift`. LLDB could not associate the entry point with a specific source line. `bt 3` showed the frame. `breakpoint list 1` reported one location and one hit. `process detach` succeeded. |
| 18:55 | The same TCP tunnel on 55837 had received 25,646,612 bytes and sent 5,144,614 bytes, including initial Wi-Fi traffic. These socket counts exclude VPN overhead. The bridge remained active at the owner's request. |

Use the temporary XcodeGen project prepared above, with its original bundle ID.
For the second launch, the first debugging session had already ended. The
`--terminate-existing` flag interrupts the selected app. Use it only for a
development app that can safely restart.

```sh
xcodebuild -project AxePlayground.xcodeproj -scheme AxePlayground -configuration Debug \
  -destination "platform=iOS,id=$UDID" -derivedDataPath "$D/DerivedData" build
APP="$D/DerivedData/Build/Products/Debug-iphoneos/AxePlayground.app"
BUNDLE=com.cameroncooke.AxePlayground
xcrun devicectl device install app --device "$UDID" "$APP" -t 120
xcrun devicectl device info apps --device "$UDID" --bundle-id "$BUNDLE"
DEVICECTL_CHILD_DYLD_PRINT_LIBRARIES=1 xcrun devicectl device process launch \
  --device "$UDID" --terminate-existing --no-activate --start-stopped --console \
  --timeout 600 "$BUNDLE"
```

The successful third run used a separate background launch without the console.
Use its JSON result to select the PID. Wait for the debugger to report SIGSTOP
before issuing `continue`. The minimal setting limits symbol detail for libraries
LLDB reads from device memory. The local Debug app still supplies its own symbols.

```sh
xcrun devicectl device process launch --device "$UDID" --terminate-existing \
  --no-activate --start-stopped -q --timeout 30 "$BUNDLE" -j "$D/duo-launch3.json"
PID=$(plutil -extract result.process.processIdentifier raw "$D/duo-launch3.json")
xcrun lldb --no-lldbinit -O 'settings set target.memory-module-load-level minimal' \
  -O 'settings set target.load-script-from-symbol-file false' \
  -O 'settings set target.preload-symbols false' \
  -O 'settings set target.process.memory-cache-line-size 4096' "$APP" \
  -o "device select $UDID" -o 'breakpoint set -s AxePlayground.debug.dylib -n main' \
  -o "device process attach -p $PID"
```

For the one-shot check, use `breakpoint set -a <address> -o true` with the
instruction address shown for `_dyld_start + 8` in this launch. Run `continue`,
`bt 3`, `thread step-inst` and `continue`, waiting for a stop after each resume.
The one-shot check is optional. At the app breakpoint use `bt 3`,
`breakpoint list 1`, `process detach` and `quit`.

The Xcode device support cache on this Mac contained a different iOS build.
Sampling LLDB showed reads of module data from the remote process. Allow for
mobile data usage and latency. The observations cover a live app console, not
the full system log. Cellular-only startup, recovery after a lost tunnel,
locked-device operation and physical XCTest remain open.
