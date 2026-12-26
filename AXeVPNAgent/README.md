# AXe VPN Agent

This prototype adds a private network path for one paired development device.
Run commands from the AXe repository root.

### Check Apple service

The standalone Agent can send a single RemotePairing hello to each local loopback address on port 49152. This was the Duo's advertised port. It can change. **TCP open, closed** means that the connection closed before the Agent received a full reply. A valid hello still requires Apple to verify the paired Mac before Xcode can use the device.

In normal mode, the standalone extension also sends a short network and service summary to the paired Mac when it starts and when the connection type or cost changes. The host prints `developer-service`. These reports contain no network names, pairing keys or reply bodies. The manual button displays its result in the app. The automatic check is off in Mirror and in the earlier held-request experiment.

The Mac host prints `pairing-reply` when the initial TCP reply changes on the Duo's confirmed port 49152. It compares the latest opening request in each address family with the reply from the authenticated VPN peer. `SYN-ACK` means TCP accepted the request. `RST-ACK` means the peer reset it. Neither confirms a usable Xcode session. If the port changes or requests overlap, this log can miss a reply.

See the [Duo measurements with continuous mobile data](../experiments/remote-device/CONTINUOUS-CELLULAR.md) and the [link-local IPv6 comparison](../experiments/remote-device/CONTINUOUS-CELLULAR.md#link-local-ipv6-on-the-virtual-adapter).

| Component | Function |
| --- | --- |
| [AXe server](../experiments/remote-device/server.py) | Starts the VPN host and the Xcode bridge. Optionally starts the existing AXe Mirror host. Use AXe and Xcode commands on the Mac. |
| AXe VPN Agent | Stores the device identity, lets the owner select a Mac and asks iOS to start the [packet tunnel extension](https://developer.apple.com/documentation/networkextension/nepackettunnelprovider). |
| [AXe Mirror](../AXeMirror/DEVELOPER-VPN.md) | The optional developer build exchanges separate VPN keys during Mirror pairing. The user must enable the VPN on the device. |

For the combined app, build the CLI and run `AXeVPNAgent/install-runtime.sh .build/debug/axe`
after the Mac build below. Use [the CLI controls](../README.md) or [AXe for Mac](../AXeRemote/README.md).
The manual ID exchange below applies to the standalone prototype only.
A successful VPN connection and a usable Xcode tunnel are separate events.

## Build

Use an Apple silicon Mac with macOS 14.5 or later, Xcode, XcodeGen, Python 3
and Go, which `mise install` in the repository gets at the version `mise.toml` names
(without mise, a Go 1.27.4 or later on the PATH is used). The Mac build creates a private signing key at
`~/Library/Application Support/AXe/VPN/host.key` with mode 0600. Keep it private.
The last line of the build output is the public Mac ID.

```sh
AXeVPNAgent/build-host.sh
AXeVPNAgent/.build/Build/Products/Release/axe-vpn-host id
```

Open `AXeVPNAgent/AXeVPNAgent.xcodeproj` and use the AXeVPNAgent scheme.
Both targets need development profiles with Network Extensions and the same
Keychain access group. Check the team in `project.yml` before allowing Xcode
to register identifiers. The bundle identifiers are
`com.cameroncooke.axevpnagent` and `com.cameroncooke.axevpnagent.tunnel`.
Use a physical device. The app stores its private key in the device Keychain.
Only public IDs go in the pairing UI and VPN configuration.

## Connect

1. Pair the development device with Xcode. On shared Wi-Fi, use the device's
   hardware UDID to capture its Bonjour record. Set `LAN` to the Mac's trusted
   LAN interface used by Apple, for example `en10`.
2. On the device, open AXe VPN Agent. Enter the Mac ID. Copy the public device
   ID into `DEVICE_ID` on the Mac. Verify both IDs before making a connection.
   The device ID is a 64-character public key, separate from the hardware UDID.
3. Run the server. Use `--mirror /absolute/path/to/axe` only if the server
   should also start `axe remote`. Omit it when that host is already running.

```sh
python3 -B experiments/remote-device/bridge.py capture "$UDID"
python3 -B experiments/remote-device/server.py "$DEVICE_ID" --udid "$UDID"
```

   The server follows the network this Mac reaches the internet through. `--lan en0` holds it to one interface.

4. Wait for `vpn-online`. Tap **Connect** on the device. Approve the VPN
   configuration in iOS. Starting it may disconnect an existing VPN and
   interrupt an active development session.
5. At `vpn-connected`, the host has authenticated the peer. If Xcode can
   already see the device, the server waits for the direct route to disappear.
   Disconnect USB. Use [the Wi-Fi handoff procedure](../experiments/remote-device/README.md)
   with AXe VPN Agent as the VPN. The server already starts the bridge.
   The server checks Xcode's local inventory every two seconds. On mobile
   data, wait for Xcode to discard its cached Wi-Fi address. The Mac then
   advertises the captured record and accepts Apple's control connection.
   At `control-waiting`, join Wi-Fi and keep the VPN active. Wait for
   `forwarding` on both channels and `ready` before switching to mobile data.
6. Leave the agent app. Check the connection through the Mac's product tools.
   Select the correct device before sending any input.

```sh
xcrun devicectl device info lockState --device "$UDID"
axe displays --udid "$UDID"
axe describe-ui --udid "$UDID" --agent
```

For a pairing service check alone, start the following command before connecting
the agent. Use the port in the captured record. The command exits after the check.

```sh
python3 -B experiments/remote-device/server.py "$DEVICE_ID" --probe "$PORT"
```

Tap **Disconnect** and stop the server with Ctrl-C to end the session. The
Mac accepts only the ID supplied at startup. Stop that process to revoke
its live authorization. Delete the configuration in iOS Settings to remove it.

## First-time pairing with Xcode

A Mac that has never met the device (a cloud Mac started from an image, most of all) cannot
use it until Apple's pairing has been done once. Xcode does that from a window on the Mac with
the device on the same network. Here it is done from the device, over the VPN, with nobody at
the Mac.

What happens, once the device's VPN is connected:

1. The Mac's VPN host waits a few seconds to learn whether Xcode already trusts the device (the
   bridge tells it on its input, `settled`). If it does, nothing more happens. The answer holds
   for that VPN session and is asked for again at the next: a pairing can be removed while the
   device is away, and the Mac must then be offered again. A bridge started for a device Xcode
   already knew says `known` once instead, and stops by itself if Xcode forgets the device.
2. Otherwise the host starts `axe-pair-listen`, which holds one of Apple's
   `DeviceInitiatedPairingBeaconingSession`s: the Mac's own pairing service starts listening
   and advertises itself, as it does while Xcode's Pair Nearby Device is open. The host reads
   that advert from this Mac's own Bonjour records (`LocalAdvert`).
3. The device's tunnel asks the Mac on a second connection (ALPN `axe/pairing-relay/1`), is
   sent the advert, and lists it on its own loopback interface. Settings › Privacy & Security ›
   Developer Mode then shows the Mac under Other Devices.
4. A tap there makes the device's pairing service connect to the listing, which is a listener
   in the tunnel; the bytes are carried to the Mac's pairing service and back, unread. The two
   Apple services pair as they would on one network.
5. The Mac's service makes the six-digit code. The helper prints it, the host sends it to the
   device on a stream of its own, and the bridge puts it in the status. It is shown in AXe
   Mirror, in a notification from the tunnel, in `axe remote status` and in AXe for Mac.
6. When Xcode's list has the device, the bridge says `settled`, the helper is stopped and the
   Mac is no longer pairable.

What it does not do: it adds no trust of its own, holds no pairing record and never sees a key.
The Mac is pairable only while that one device's VPN is connected and Xcode does not know it;
the offer ends when the VPN session ends, after eleven minutes with no tap, or an hour of
tries. On the device the listing is on loopback only, and only the paired device's key can
open the pairing connection on the Mac. While the offer stands the Mac is also pairable from
its own local network, exactly as with Xcode's Pair Nearby Device window open, and a device
there still needs its passcode and the code.

The host's lines, for the bridge: `pair-offer listening|withdrawn`, `pair-code CODE [NAME]`,
`pair-complete`, `pair-failed`, `pair-unavailable REASON`, `pair-settled`, and
`pair-relay …` for the log. The wire types are in
[`DeveloperPairing.swift`](../Sources/AXe/Mirror/Shared/DeveloperPairing.swift), which the
Mac, the tunnel and `axe` all compile, and are tested in `Tests/DeveloperPairingTests.swift`.

`AXeVPNAgent/check-pairing.sh SSH_HOST` checks all of it but Apple's own exchange, between two
Macs and with no device: the far Mac runs the host as a cloud Mac would, and this one plays the
device with the tunnel's own code (`Tools/DeviceStandIn`). The pairing itself needs a device
and a person: turn the VPN on for a Mac that Xcode has never paired the device with.

## Scope

The iOS extension uses the packet flow interface. The Mac uses a userspace TCP
stack and a private per-session Unix socket. No administrator route or public
Apple service listener is needed. The experimental dual-stack build puts the
Mac and phone on the same virtual subnet. It requests one route per family.

| Phone address | Mac route |
| --- | --- |
| `10.78.69.2/30` | `10.78.69.1/32` |
| `fd78:6178:6500::2/64` | `fd78:6178:6500::1/128` |

iOS may also create connected routes for these prefixes. Avoid overlapping
networks. Both endpoints restrict traffic to TCP between the two exact peers.
The managed server uses IPv4. The [manual comparison](../experiments/remote-device/STARTUP-OPTIONS.md)
uses the same private socket for both families. Use matching phone and Mac builds.
The Mac stack can open nonprivileged ports on that device. Trust the selected
Mac and its local user accordingly. Xcode still verifies device pairing.

The endpoints use Iroh 1.2.0 with a separate VPN protocol, keys and stream.
They use the AXe EU relay at `https://eu1.relay.axe-cli.com` for rendezvous
and can use direct paths. Relay availability and connection metadata remain
dependencies. The prototype has one relay, one device and no automatic restart
after a lost VPN session. It makes no changes to the system DNS resolver or
default route. The live Apple tunnel may need Wi-Fi again after an interruption.

## Network requirements and relay behaviour

The Mac and the agent know each other's public IDs. They authenticate each
other without an AXe account service. The client starts with the host ID and
one relay URL. It has no list of direct addresses at startup. Both endpoints
need to resolve `eu1.relay.axe-cli.com` and open an outbound secure WebSocket
on TCP 443. Do not forward Apple's ports through the router.

| Network condition | AXe VPN Agent |
| --- | --- |
| Both peers can exchange UDP | Iroh can move encrypted QUIC traffic to the direct path. |
| Direct UDP fails | The relay can forward encrypted traffic over the outbound WebSockets. Latency can increase. |
| The relay is offline, unreachable or the firewall blocks WebSocket upgrades | A new session can fail even when ordinary HTTPS works. This build has one relay. |

The relay sees connection metadata, including endpoint identifiers, timing
and volume. Only the paired endpoints decrypt the QUIC payload. See
[Iroh's connection design](https://www.iroh.computer/blog/iroh-on-QUIC-multipath)
and the [relay client in Iroh 1.4.1](https://github.com/n0-computer/iroh/blob/v1.4.1/iroh-relay/src/client.rs#L246-L350).
The initial `vpn-online` message identifies the relay that answered. It
does not identify the selected path for later traffic.

[Tailscale](https://tailscale.com/docs/reference/connection-types) uses
WireGuard. It can send packets directly over UDP or through a peer relay
or a DERP server. Its [coordination server](https://tailscale.com/docs/reference/coordination-server-down)
distributes keys and policy. Ordinary device traffic travels separately.
[DERP uses TCP 443](https://tailscale.com/docs/reference/faq/firewall-ports).
AXe VPN Agent carries only the TCP traffic for the private device link.
The Apple pairing service must still be available to start an Xcode tunnel.

## Verification on 12 December 2026

The Mac build used Xcode 27.3 beta and a temporary Go 1.27.5 toolchain.
`AXeVPNAgent/build-host.sh` built both host executables. The following builds
succeeded from the AXeVPNAgent directory.

```sh
xcodebuild -project AXeVPNAgent.xcodeproj -scheme AXeVPNAgent \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project AXeVPNAgent.xcodeproj -scheme AXeVPNAgent \
  -destination 'generic/platform=iOS Simulator' build
```

- Launched the setup screen on a temporary iPhone 18 Pro simulator and checked
  the device ID, Mac ID field and disabled connection control. Removed the simulator.
- Ran two local peers with the shared Swift connection code against the Mac host.
  It refused the unknown ID and accepted the specified ID. Ran the server with
  `--probe 49152`. The receiving peer read a 60-byte IPv4 TCP SYN from
  `10.78.69.1` to `10.78.69.2` on port 49152. The peer closed after that
  packet. The Apple service handshake did not complete. Verified socket cleanup
  when the server stopped.
- Registered both identifiers and enabled Network Extensions in App Store
  Connect. Created two development profiles for the iPad Pro M1 only.
  Xcode selected the wildcard profile under automatic signing. Selecting
  each profile by target produced a signed version 0.1, build 1.

```sh
cd AXeVPNAgent
xcodebuild -project AXeVPNAgent.xcodeproj -scheme AXeVPNAgent \
  -derivedDataPath /tmp/axe-vpn-build/data -destination 'generic/platform=iOS' \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Development' \
  'AXE_PROFILE_AXeVPNAgent=AXe VPN Agent iPad Development' \
  'AXE_PROFILE_AXePacketTunnel=AXe VPN Tunnel iPad Development' \
  'PROVISIONING_PROFILE_SPECIFIER=$(AXE_PROFILE_$(TARGET_NAME))' build
codesign --verify --deep --strict --verbose=2 .build/iPad/AXeVPNAgent.app
```

Copied the signed app from the Debug-iphoneos products directory to
`.build/iPad/AXeVPNAgent.app` before verification. The signature check
passed. Checked both embedded profiles against the iPad UDID and confirmed
the packet tunnel entitlement and shared Keychain group in both signatures.
The iPad build was not installed.

### iPhone Duo

Created two separate development profiles with the Duo as the only device.
Built the Release configuration with the same signing command and the profile
names `AXe VPN Agent Duo Development` and `AXe VPN Tunnel Duo Development`.
Copied the Release-iphoneos product to `.build/Duo/AXeVPNAgent.app`. Verified
both signatures, embedded profiles, packet tunnel and Keychain entitlements.
From the AXeVPNAgent directory, installed and launched version 0.1, build 1.

```sh
xcrun devicectl device install app --device "$UDID" .build/Duo/AXeVPNAgent.app
xcrun devicectl device process launch --device "$UDID" --activate com.cameroncooke.axevpnagent
```

Used AXe to read the device ID and enter the Mac ID. Confirmed the full ID
before the owner approved the VPN configuration. Tailscale was off on the Duo.
The agent connected on mobile data. A fresh connection to Apple's pairing
service on port 49152 failed there. It answered on Wi-Fi.

The first handoff selected the ordinary Wi-Fi route. Changed the server to
wait for Xcode's local inventory to report the Duo unavailable. The bridge
then published the saved record and held Apple's control connection until a
live handshake succeeded through the VPN. With AxePlayground in the foreground,
the Mac forwarded control on port 49152 and the development tunnel on 55842.
The first verified lock-state read reported 69,045 received tunnel bytes.

After the owner switched off Wi-Fi, a new connection to port 49152 failed.
The same Apple development connection on 55842 remained open. The bridge
reported 2,798,625 received bytes by 19:36 GMT, including Wi-Fi traffic.
Its 20-second lock-state check uses data while the bridge runs.

```sh
xcrun devicectl device info lockState --device "$UDID" -t 15
xcrun devicectl device info processes --device "$UDID" -t 25
axe describe-ui --agent --expected-pid "$PID" --udid "$UDID"
axe tap --agent --udid "$UDID" --expected-pid "$PID" --snapshot-id "$SNAPSHOT" -x 653 -y 410 --post-delay 1
```

The process list contained 449 entries, including AxePlayground, AXeVPNAgent
and AXePacketTunnel. Used the local AXe development build and AxePlayground
PID 3643. The app was in the right pane of the Duo. AXe refused an initial
point in the other pane before sending input. Used the updated snapshot ID
for each subsequent tap. These coordinates apply only to that layout.

| Screen point | App point | Tap count |
| --- | --- | --- |
| Before input | Previous tap at (300, 450) | 2 |
| (653, 410) | (171, 410) | 3 |
| (732, 470) | (250, 470) | 4 |

The agent was in the background throughout the handoff and both taps.

### Repeat development checks through AXe VPN Agent

On 12 December 2026 the Duo still had the same development session on 55842.
The bridge accepted live lock-state queries. The Mac could not open a new
connection to 49152. The running processes included AXePacketTunnel (3904),
AxePlayground (4036) and debugserver (4038).

Built AxePlayground from a temporary copy of `AxePlaygroundApp` at
`c26cb4a2a`. Used Xcode 27.3 beta and the development team already configured
in the project. The following steps replace the existing debug build and
interrupt that app. Run the console command in its own terminal.

```sh
xcodegen generate
xcodebuild -project AxePlayground.xcodeproj -scheme AxePlayground -configuration Debug \
  -destination "platform=iOS,id=$UDID" -derivedDataPath "$P/DerivedData" build
APP="$P/DerivedData/Build/Products/Debug-iphoneos/AxePlayground.app"
BUNDLE=com.cameroncooke.AxePlayground
codesign --verify --deep --strict --verbose=2 "$APP"
xcrun devicectl device install app --device "$UDID" "$APP" --timeout 150
xcrun devicectl device info apps --device "$UDID" --bundle-id "$BUNDLE"
DEVICECTL_CHILD_DYLD_PRINT_LIBRARIES=1 xcrun devicectl device process launch \
  --device "$UDID" --no-activate --terminate-existing --console --timeout 120 "$BUNDLE"
```

The signature passed. Read back version 1.0, build 1. The app console
returned 2,755 dyld lines for PID 4029. The next launch intentionally
terminated this process, which ended the console with signal 9. This
verified the app console only.

Used the [LLDB procedure](../experiments/remote-device/README.md) with
`--start-stopped`, minimal module loading, symbol preloading disabled and
a 4096-byte memory cache line. Attached to PID 4036. LLDB hit a one-shot
breakpoint at `_dyld_start + 8`. Stepping one instruction stopped at `+12`.
After continuing at 19:57:07 GMT, LLDB had reached `main` in
`AxePlayground.debug.dylib` by 20:01:32. Breakpoint 1.1 had one hit.
The generated entry point had no precise line. Set a one-shot source
breakpoint and continued. Activated the same process with
`xcrun devicectl device process launch --device "$UDID" --activate "$BUNDLE"`.
LLDB stopped in `AxePlaygroundApp.body.getter()` at
`AxePlaygroundApp.swift:16:21` on `WindowGroup`. Read three frames and
detached successfully. AXe read the seven menu buttons from PID 4036 after
detach. Debugger setup and module reads took minutes.

```text
breakpoint set -s AxePlayground.debug.dylib --file AxePlaygroundApp.swift --line 16 -o true
continue
bt 3
process detach
```

### Firewall observations

- Sampled `nettop -L 9 -s 1 -n -x -p axe-vpn-host -J state,bytes_in,bytes_out`
  during LLDB. Over eight seconds the IPv6 UDP socket received 287,671 bytes
  and sent 93,976. The TCP 443 connection to the AXe EU relay received 110
  bytes and sent 92. This supports a direct data path during that interval.
  The running host did not log Iroh's selected path.
- In a separate Mac process, used two temporary Iroh identities, the shared
  `VPNLink.connect` code and the real AXe EU relay. With UDP available,
  Iroh selected a direct loopback path. Restricted outbound UDP for that
  process only with `sandbox-exec`. Iroh then reported the relay as the
  selected path on both peers. Sent 65,536 bytes and verified the returned
  SHA-256 digest. No device or system firewall settings changed. This
  verified the transport fallback on the Mac. The Duo session did not run
  behind a simulated firewall.

A fresh Apple tunnel on mobile data alone, recovery after a lost development
tunnel and physical XCTest remain unverified.
