# Can the Mac start Xcode on a paired iPhone using mobile data alone?

12 December 2026 · iPhone Duo · iOS 27.3 (24C65) · Xcode 27.3 (27C5035i) · devicectl 699.2 · AXe worktree at `c26cb4a2a` with local changes

**Latest result** — [Continuous mobile data, builds 4 and 5](CONTINUOUS-CELLULAR.md). The Duo refused all 38 new requests with VPN route priority enabled. On a successful Wi-Fi request, the phone's own pairing process logged `no cellular` on the VPN connection. The queue below is an earlier experiment. It requires an interruption and does not meet the requirement.

**No successful start under these conditions yet.** The Mac reached the Duo through AXe VPN. A new [one-packet queue](#hold-a-real-connection-request-on-the-phone) changed the result. With Wi-Fi off, the Mac completed three TCP opens during brief interruptions of mobile data. No attempt produced a usable Apple session. A direct Apple handshake timed out. This is still an experiment.

## What would count as success?

1. Pair once at home. Then end the Apple development connection. Keep trust and Developer Mode enabled.
2. Leave Wi-Fi and USB disconnected throughout the trial. The only internet connection on the phone is mobile data. Leave Mirror in the background. Allow the system VPN to run.
3. From the Mac, start AXe and make Xcode open a **new** development tunnel. Record the new socket and a live response from the expected phone. Closing the Xcode window is insufficient because the system can keep its tunnel.
4. Use that session to install a signed build, launch it, stop at an LLDB breakpoint, get a console message and run a device test. Repeat after loss of the tunnel. A VPN connection, a device list or continued use of an old session does not pass step 3.

## Where the connection fails

```text
Mac                                                    Duo
Xcode → AXe Bonjour bridge → AXe VPN over mobile data → Apple RemotePairing  refused
                              same VPN and phone      → Apple Lockdown       refused
                              same VPN and phone      → open Xcode tunnel    live read
```

The [earlier controlled run](CELLULAR.md#controlled-comparison) was the original run that started with no Xcode tunnel and a fresh AXe VPN. The Mac reached its bridge on mobile data. The phone refused the next connection. After Wi-Fi returned, the same Mac control socket led to a new Apple tunnel. The Mac's Apple pairing log confirms the bridge endpoint on en0 at 21:09:15 GMT. No change of trust was necessary.

### Follow-up on the Duo

The owner confirmed mobile data. The working tunnel stayed open. These checks measured whether each service would accept another connection. They do not count as independent starts from zero.

| GMT | Observation |
| --- | --- |
| 21:14:40 | The alternate Apple Lockdown service refused TCP in about 0.11 s. The client never sent its service type request. |
| 21:18:41 | The processes `remotepairingdeviced`, `lockdownd` and `remoted` had the same PIDs (3375, 2077, 3542) as in the earlier saved Duo process list. The VPN extension had changed from AXe VPN Agent to Mirror Dev. |
| 21:19:34–39 | A live lock-state read succeeded. Bytes received on the existing Apple data socket rose from 931,307 to 942,522. Bytes sent rose from 1,219,065 to 1,229,836. New connections to the saved RemotePairing service and Lockdown both returned TCP refusal. |
| 21:21:05 and 21:21:44 | The saved RemotePairing endpoint refused both attempts. |
| 21:22:01–08 | With **Settings → Privacy & Security → Developer Mode** open, the saved endpoint refused twice and Lockdown refused once. All three processes were present. A live lock-state read still succeeded. No settings changed. |

The refusal precedes the Apple pairing handshake. The running processes rule out a simple explanation that the pairing daemon was absent at the time of the process checks. A process can run without accepting connections on a given interface. The measurements cannot distinguish a closed listener, a changed endpoint, an interface restriction or a policy rejection. The second service may also depend on Finder sync settings or subnet checks. We did not change those settings.

### How to verify the observations

Use the [existing bridge instructions](CELLULAR.md#reproduce-with-the-owners-consent) with the owner's paired device. For the read and process comparison, the commands were

```sh
.build/debug/axe remote status --json
nettop -L 1 -m tcp -n -x -p "$BRIDGE_PID" -J state,bytes_in,bytes_out
xcrun devicectl device info lockState --device "$UDID" -t 18
nettop -L 1 -m tcp -n -x -p "$BRIDGE_PID" -J state,bytes_in,bytes_out
xcrun devicectl device info processes --device "$UDID" -t 25 -q -j -
xcrun devicectl device info details --device "$UDID" -t 18 -q -j -
/usr/bin/python3 -B experiments/remote-device/bridge.py probe 10.78.69.2 \
  --agent-socket "$AGENT_SOCKET" --port "$SAVED_PORT"
```

The saved service was TCP 49152 for this phone. For the alternate route, use the same private AXe agent socket and the standard [Lockdown service](https://github.com/doronz88/pymobiledevice3/blob/master/misc/understanding_idevice_protocol_layers.md) on TCP 62078. The manual check attempted a read-only `QueryType` only if TCP connected. No pairing records were transferred. No other phone was used.

The Mac reported `manualPairing`, `localNetwork`, `connected` and `tcp` even while the owner confirmed mobile data. Those fields describe what CoreDevice sees. They cannot identify the mobile uplink. Instruments could not select the phone's pairing process by name or PID for a Logging trace. Collecting the phone's unified log required elevated access. We obtained no phone-side log that states the reason for refusal.

## Both endpoints on one virtual subnet

The first build put the phone on a /32. The Mac was reachable through a host route but outside that prefix. Some services distinguish between a peer on the same subnet and one reached through a router. Changing only the Mac mask would leave the phone's route unchanged. Build 2 changes the **phone's** interface and adds a second address family to the same encrypted link.

| Experiment | iPhone | Host | What it tests |
| --- | --- | --- | --- |
| Original IPv4 | 10.78.69.2/32 | 10.78.69.1 | Routed peer |
| New IPv4 | 10.78.69.2/30 | 10.78.69.1 | Same peer addresses in one subnet |
| New IPv6 | fd78:6178:6500::2/64 | fd78:6178:6500::1 | Both peers on one IPv6 prefix |

Both new addresses are present at the same time. If the result changes, repeat with one change at a time before attributing the cause. No default route, DNS change or public listener is involved. The phone requests host routes. Its OS may install connected routes for the prefixes. The two filters allow only TCP between the exact addresses. The software does not claim the interface is Wi-Fi.

Build the [standalone Agent and host](../../AXeVPNAgent/README.md#build) with the Duo profiles, Release configuration and `CURRENT_PROJECT_VERSION=2`. Use the existing public device ID. Only one host should use this Mac identity. The first command runs in its own terminal. Take the private socket path from its `connected` output.

```sh
"$BIN/axe-vpn-host" serve "$DEVICE_ID"
```

From the repository root use the verified device port. The raw probe negotiates no trust. To start Xcode, use the family that answered with a valid Apple handshake.

```sh
for peer in 10.78.69.2 fd78:6178:6500::2; do
  /usr/bin/python3 -B experiments/remote-device/bridge.py probe "$peer" \
    --agent-socket "$AGENT_SOCKET" --port "$SAVED_PORT"
done
/usr/bin/python3 -B experiments/remote-device/bridge.py serve "$UDID" "$RESPONDING_PEER" \
  --agent-socket "$AGENT_SOCKET" --lan en0
```

The Mac build emitted a 60-byte IPv4 TCP SYN and an 80-byte IPv6 TCP SYN for the expected address pairs and port. Both embedded development profiles contained only the Duo. Code signature verification passed. The separate Agent installed over the existing session at 21:26 GMT. Xcode reported version 0.1 build 2. The installed Mirror Dev extension was unchanged.

### Fresh start on mobile data

| Time GMT | Result |
| --- | --- |
| 21:29:13–17 | Stopped the managed VPN after verifying the public Mac ID in Agent. CoreDevice reported the Duo unavailable. The separate dual-stack host started. |
| 21:29:37–38 | Agent connected over mobile data. Both IPv4 and IPv6 returned TCP refusal on the saved RemotePairing port. |
| 21:29:52 | Owner confirmed mobile data and Agent in the background. Both families again returned TCP refusal on RemotePairing. Lockdown also refused IPv4 in 41 ms and IPv6 in 33 ms. |
| 21:30:11 | Apple's Mac client selected en10 as source when the bridge was on en0. Stopped that advertisement and bound the bridge to en10. |
| 21:30:27–34 | The bridge accepted Apple’s local control socket on en10. The Mac client sent 231 bytes. The bridge held the request pending the phone's service check. Both IP families still returned refusals. A live lock-state query returned CoreDevice error 1011. |

This rules out the original /32 mask or missing IPv6 as a sufficient explanation on this Duo. The Mac accepted the advertised device route. Making Xcode discover another interface would leave the phone-side failure unchanged.


## Hold a real connection request on the phone

[SideStore](https://github.com/SideStore/SideStore/issues/1505#issuecomment-5645084560) describes local refresh with a mobile data interruption. [SideInstaller 2.3](https://github.com/FrizzleM/SideInstaller/blob/main/CHANGELOG.md#230) and [AltLoad](https://github.com/mirazbakis/AltLoad/blob/main/docs/HOW-IT-WORKS.md#reaching-the-iphone-without-wi-fi) report local connections while offline. Their client is on the phone. A remote Mac loses its path at that instant.

In build 2, interrupting mobile data briefly caused a TCP timeout at 21:31:09 and refusal at 21:31:10. No handshake occurred during that interruption. When the owner restored Wi-Fi specifically to install build 3, both address families answered with protocol 26 and allowed incoming tunnels. These are positive controls for the routes.

Build 3 adds a one-shot queue in the standalone packet tunnel. The Mac retains the pairing keys. The phone does not run an Apple protocol client. A normal TCP open from the Mac supplies the packet.

1. Start the experimental host with `"$BIN/axe-vpn-host" serve "$DEVICE_ID" --hold-first-open`. It accepts only its configured peer. The combined Mirror extension does not accept this mode.
2. Connect Agent on mobile data. Confirm Xcode has no active tunnel. Run the bridge with its own `--hold-first-open` option, the private agent socket and the local capture. This reserves the first request for Apple's Mac client. A separate handshake probe would consume it.
3. After the Mac reports `opening-queued`, the phone has the first opening packet and has observed a working cellular path. The owner can briefly turn mobile data off and on. This interrupts internet access. The software never changes the setting.
4. The extension waits for the cellular path to become unavailable, then waits 650 ms and submits that packet to iOS. The host logs `cellular-path-lost` once the phone's signal arrives. This shows the extension submitted the packet. It does not prove the service accepted it or that the OS disabled all interfaces.
5. The extension waits up to 40 seconds for the transition. The first Mac dial has 55 seconds. Later connections have the regular seven seconds. If the first connection works, the separately negotiated development connection still needs to succeed. Require a live device read.

Use this mode only for a deliberate cellular interruption. A successful trial would still need a way to start without a manual interruption to meet the unattended requirement.

### Results of the first held request

The standalone host and stack were built in a separate directory. The signed Agent build 3 was installed at 21:33:44 GMT. The owner disabled Wi-Fi and connected over mobile data. Xcode no longer had a live session. These checks concerned only the Duo.

| Time GMT | Result |
| --- | --- |
| 21:35:26–30 | CoreDevice reported the Duo unavailable. The first version published the local bridge on en0 first. Apple opened control. The extension confirmed `opening-queued`. |
| 21:35:49 | After a brief interruption of mobile data, the extension reported `cellular-path-lost`. The Mac TCP stack reported a successful open. The bridge started forwarding Apple's real request. The Mac's Apple client then observed read-close and cancelled. Its log recorded 231 outgoing bytes and zero incoming bytes. |
| 21:36:13–14 | A separate, new connection again returned an immediate refusal on both address families. |

This is the first observed change from a refusal to a successful TCP open during a start away from Wi-Fi. It does not establish that the phone retained its side of the TCP connection when the final acknowledgement arrived. It also does not show a successful Apple handshake. A queued response can arrive late. The revised bridge reserves the connection before it advertises the device. This removes Xcode's timeout from the interruption and permits a direct check for an early close.

### Repeat with the revised bridge and a direct handshake

| Time GMT | Result |
| --- | --- |
| 21:37:21–31 | On a new VPN with Xcode unavailable, the phone confirmed the queue and path change again. The Mac reported `tcp-open` before Bonjour publication. |
| 21:37:35–21:38:16 | Xcode chose Ethernet as source and Wi-Fi as destination. The server side remained in `SYN_RCVD` while the client's side showed established. The bridge did not get an Apple request on that attempt. This result cannot establish what the phone would have done with a request. |
| 21:38:54–21:39:04 | On a third fresh VPN, bypassed the Mac discovery step. Opened only the saved service through the authenticated AXe socket. The TCP dial completed after 9.242 s. The input had no EOF at that instant. |
| 21:39:04–16 | Immediately sent the protocol 26 handshake on that same socket. No complete response arrived before the 12 s deadline. |
| 21:39:17–18 | Both ordinary TCP opens returned refusal again. CoreDevice listed the Duo as unavailable. |

Manual steps for the direct check, from the repository root with a fresh one-shot session. Start the command, wait for `opening-queued` in the host log, interrupt mobile data for three seconds and restore it. Keep Wi-Fi off and the VPN on. This uses only the saved Apple service for a previously paired device.

```sh
cd experiments/remote-device
/usr/bin/python3 -B - "$AGENT_SOCKET" "$SAVED_PORT" <<'PY'
import asyncio, sys
from pathlib import Path
from bridge import AgentSocket, hello

async def main():
    agent = AgentSocket("10.78.69.2", Path(sys.argv[1]))
    reader, writer = await asyncio.wait_for(agent.connect(int(sys.argv[2])), 56)
    try:
        print("TCP open", flush=True)
        await asyncio.wait_for(hello(reader, writer, 26), 12)
    finally:
        writer.close()

asyncio.run(main())
PY
```

### Engineering decision

The change in outcome was repeatable. Three new Mac TCP opens completed with the queued packet, versus immediate refusals on ordinary mobile data. None proved a usable Apple session. A TCP stack can report an open after receiving SYN-ACK, while the other endpoint is still waiting for the final ACK. In this design that reply may sit in the VPN until the internet connection returns.

The next useful measurement is the timing of the initial TCP flags on the phone relative to the path change. Record only timing, direction and flags for this single connection. If the phone never acknowledges application data, moving the entire TCP connection establishment to a phone-side client is a separate design to evaluate. If it does acknowledge the data, investigate the Apple protocol response instead. An approach that still requires a manual mobile data interruption does not meet the final requirement.

## Other designs compared with the Duo evidence

| Design | What it could change | What remains |
| --- | --- | --- |
| Mac network adapter, Bonjour, address override | Resolve the en0/en10 selection problem and keep a stable local destination. | Direct requests through the private agent socket fail independently of Mac discovery. |
| Relay through HTTPS, another VPN, NAT traversal | Reach the Mac from a carrier network. | Already achieved. A different team [measured similar behaviour on an iPhone 15 Pro Max](https://github.com/joshuaswarren/omarchy-apple-dev/blob/main/receipts/2026-10-10-iphone-over-tailnet.md). |
| First connection from the phone | A phone can contact a Mac to establish trust. The new trial holds a real request on the phone to separate internet availability from local delivery. | Establishing trust alone does not start the later development connection. The extension is a packet transport. [Apple describes constraints on hosting a proxy inside this extension](https://developer.apple.com/documentation/technotes/tn3120-expected-use-cases-for-network-extension-packet-tunnel-providers). |
| Mac-side TCP or QUIC change after pairing | Change the data transport for a new tunnel. | The failure occurs before those options can be negotiated. |
| Existing Lockdown transport | [CoreDeviceProxy](https://github.com/doronz88/pymobiledevice3/blob/master/docs/guides/ios17-tunnels.md) can use an existing trusted USB path. | The network Lockdown service refused both addresses here. USB requires equipment. |
| Remote debugger, running UI automation | [WebDriverAgent](https://github.com/Qizhan7/wda-iphone-use#stage-5-5g--mobile-data-support) can receive commands once running. Reverse debugging needs an active debug server. | No new Xcode destination after restart. |
| On-device jobs, managed installation | A signed app can implement a fixed set of app-specific operations. [Device management](https://developer.apple.com/documentation/devicemanagement/installing-managing-updating-and-removing-apps) can distribute eligible builds. | No demonstrated route to an Xcode debugger, system-wide AXe input and XCTest on this phone. |
| Separate machine attached by USB | [Station over SSH](README.md#station-over-ssh) runs Xcode at the phone. [Nuticast](https://www.nuticast.com/usb-sharing) describes forwarding development services to a second Mac. | Needs hardware. The local SSH experiment did not use two Macs. Simply forwarding usbmuxd [did not provide iOS 17+ Xcode support in Sauce Labs' implementation](https://docs.saucelabs.com/mobile-apps/real-device-access-api/connect-adb-and-xcode-to-remote-devices/). |
| Separate hotspot, travel router or Ethernet | Supply an actual local interface. [RoamRun](https://github.com/mh-mobile/RoamRun/blob/main/docs/away.md) describes another phone's hotspot. | Extra hardware. The Duo's own hotspot with no clients failed. Ethernet and a hotspot with a connected client remain unverified. |

No iPad access, new developer account registration or change to Xcode trust was needed. The standalone host runs outside AXe's service manager. The CLI identifies it as external. A connected VPN alone does not imply a usable development session.

## Build and handoff

The 12 December run used the existing signed Duo build command in the [Agent build notes](../../AXeVPNAgent/README.md#iphone-duo), with `CURRENT_PROJECT_VERSION=3`. Checked the signature with `codesign --verify --deep --strict --verbose=2 "$APP"`. Installed with `xcrun devicectl device install app --device "$UDID" "$APP" --timeout 130`. Confirmed build 3 with `xcrun devicectl device info apps --device "$UDID" --bundle-id com.cameroncooke.axevpnagent`. The earlier dual-stack build had version 2.

The following commands describe the separate host build. Set `D=/tmp/axe-vpn-build` for the paths used in this run. The Mac and phone binaries were built from the same checkout. The host and stack builds, Go vet, CLI build and unsigned combined Mirror build succeeded. The CLI initially missed the new host option. After updating its process match, `remote status` reported both external hosts. The combined build was not installed. No release or simulator suite ran.

```sh
D=/tmp/axe-vpn-build
BIN="$D/linked/hold"
(
  cd AXeVPNAgent
  xcodebuild -quiet -project AXeVPNAgent.xcodeproj -scheme AXeVPNHost -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$D/linked/derived" \
    -clonedSourcePackagesDirPath "$PWD/.build/SourcePackages" -disableAutomaticPackageResolution CODE_SIGN_IDENTITY=- build
  cp "$D/linked/derived/Build/Products/Release/axe-vpn-host" "$BIN/"
  cd Host/Stack
  go build -mod=readonly -trimpath -o "$BIN/axe-vpn-stack" .
  go vet -mod=readonly .
)
swift build
.build/debug/axe remote status --json
xcodebuild -quiet -project AXeMirror/AXeMirrorVPN.xcodeproj -scheme AXeMirror -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath "$D/linked/mirror" -clonedSourcePackagesDirPath "$D/devMirror/SourcePackages" -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO build
```
