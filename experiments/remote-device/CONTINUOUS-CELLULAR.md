# New Xcode connections while mobile data stays on

12 December 2026, GMT. iPhone Duo with iOS 27.3 (24C65), Xcode 27.3 (27C5035i), AXe at `c26cb4a2a` with local changes.

**No new Xcode session opened on cellular alone.** The paired Mac reached the Duo through AXe VPN. The Duo refused new connections to the saved Apple service on both VPN addresses. Both addresses answered again when Wi-Fi returned. The Mac and Duo kept the same trust, VPN connection and service port across each comparison.

## What the phone reported

The Duo's own `remotepairingdeviced` log showed the following attributes on an accepted connection at 22:03:58. The local endpoint was the Duo's AXe VPN IPv6 address on TCP 49152.

```text
no cellular
Connected Path: satisfied (Path is satisfied), viable, interface: utun13, scoped, ipv4, ipv6, uses wifi
```

The phone received 203 bytes, returned 434 and waited for pair verification. At 22:07:32, after Wi-Fi returned, another connection showed the same restriction. These are logs of accepted connections. The filtered log did not give a reason for the cellular refusals.

Apple's [path API](https://developer.apple.com/documentation/network/nwpath/usesinterfacetype%28_%3A%29) can identify the physical network under a tunnel. A [listener or connection can exclude an interface type](https://developer.apple.com/documentation/network/nwparameters/prohibitedinterfacetypes). This makes a phone-side network restriction the leading explanation. The log does not tell us whether the listener stopped, the system refused to deliver the connection, or the endpoint changed during the gap. Changing the Mac's discovery record cannot change the path the phone sees.

## Link-local IPv6 on the virtual adapter

13 December 2026, GMT. Same Duo and Xcode version. The Mac ran the modified host in this worktree. The signed standalone Agent was build 6. The test kept mobile data on, with no USB, no new pairing and the Agent in the background.

AXe already builds a virtual IP adapter on each end. The Mac has a gVisor interface. The iPhone has an iOS packet tunnel. This run changed the IPv6 endpoints from unique local addresses to [link-local addresses](https://www.rfc-editor.org/rfc/rfc4291.html#section-2.5.6) on that tunnel. The IPv4 endpoints stayed the same. The new addresses worked on the virtual link, including a full Xcode connection when Wi-Fi returned.

The [Mac host](../../AXeVPNAgent/Host/Mac/VPNHost.swift) now observes validated TCP headers before forwarding replies to gVisor. For each family, it checks the client port and expected acknowledgement of the latest SYN. It logs a change of reply type, without packet bodies, sequence numbers or pairing data. A repeated reply of the same type does not generate another log line. The separate probe log counts attempts.

| GMT | Observed result |
| --- | --- |
| 06:49:56 | Wi-Fi. The Mac received a matching SYN-ACK on each address and a version 26 hello on both. |
| 06:50:03–06:50:06 | The initial transition sample still showed the previous Wi-Fi report. The extension then reported cellular. The host recorded RST-ACK on both addresses. A lock read timed out by 06:50:14. |
| 06:50:22–06:51:13 | CoreDevice reported unavailable. Ten IPv4 and ten link-local IPv6 probes failed with TCP refusal. Seven pairs came after the Mac had opened the local bridge connection. A direct lock read returned CoreDevice error 1011 at 06:50:42. |
| 06:51:14–06:51:16 | Wi-Fi recovery. IPv6 returned SYN-ACK and a valid hello. The extension reported Wi-Fi a second later. IPv4 also returned SYN-ACK. The extension waits one second before reporting a path change. |
| 06:51:20 | The bridge recorded a live lock read through the new IPv6-backed Apple tunnel on TCP 55896. The first verified read showed 69,040 tunnel bytes. |

The matched resets prove the paired phone returned negative TCP replies over the VPN. Neither Bonjour failure nor a lost request on the internet explains those replies. The resets cannot identify which iOS component made the decision. They do not prove a universal restriction on every iOS version.

### What the source code explains

Apple's published XNU source checks [both the interface and the interface beneath it](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/bsd/net/if_var_private.h#L1370-L1376). It checks [inbound cellular eligibility separately from cost](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/bsd/netinet/in_pcb.c#L4012-L4037). [TCP can inherit this restriction from the listener](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/bsd/netinet/tcp_input.c#L2392-L2403). This is consistent with the Duo log above. We did not establish which code ran in the shipping iOS kernel during a refusal.

The iOS 27.3 SDK exposes a read-only virtual interface on `NEPacketTunnelProvider`. Apple's [Ethernet tunnel provider](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment) is available on macOS only. An Ethernet adapter on the Mac would change the Mac's route. No method tested here changes the phone's choice of physical network for that interface.

The [phone-initiated pairing responder](https://github.com/doronz88/pymobiledevice3/blob/0998aed47f98bf952f7b4bbc3369b73d2185f169/pymobiledevice3/remote/tunnel_service.py#L1785-L1809) implements initial setup. It does not verify an existing pairing and start a reverse tunnel. The [CoreDeviceProxy implementation](https://github.com/danielpaulus/go-ios/blob/ce32daee2115b3d25eebb1f23cfa892df0e82503/ios/tunnel/tunnel_lockdown.go#L15-L32) needs an existing Lockdown connection. Neither supplies a demonstrated mobile-only entry point.

### Reproduce build 6

In a separate staging copy of the Agent and bridge, replace the address prefix `fd78:6178:6500::` with `fe80::6178:6500:` in `Shared/VPNLink.swift`, `Host/Stack/main.go` and `bridge.py`. This gives the Mac `fe80::6178:6500:1` and the Duo `fe80::6178:6500:2`. Keep the two host routes. Do not change the default route. The checkout retains the original IPv6 addresses.

Use the [build commands below](#verification-and-recovery) with `BUILD=6`. Build the staged Go stack beside the matching Mac host. Both host variants built and passed Go vet with Go 1.27.5. Both iOS signatures verified. Both profiles included only the Duo. Use the staged bridge and the link-local IPv6 endpoint in place of the original IPv6 address.

```sh
(cd "$STAGE/Host/Stack" && go build -mod=readonly -trimpath -o "$BIN/axe-vpn-stack" . && go vet -mod=readonly .)
"$BIN/axe-vpn-host" serve "$DEVICE_ID"
# In another terminal, with the authenticated socket and the Duo's confirmed port
for peer in 10.78.69.2 fe80::6178:6500:2; do
  /usr/bin/python3 -B "$BRIDGE" probe "$peer" --agent-socket "$AGENT_SOCKET" --port 49152
done
/usr/bin/python3 -B "$BRIDGE" serve "$UDID" fe80::6178:6500:2 --agent-socket "$AGENT_SOCKET" --lan en10 --wait-for-wifi
```

The temporary shortcut turned Wi-Fi off, waited 70 seconds and turned it back on for recovery. The bridge started after the Duo became unavailable. We repeated the two probes during this interval and checked the live device state with the commands below. We removed the shortcut, returned the Duo to its Home Screen and left the matching build 6 host and bridge running. No iPad or simulator was used. Installation, debugging and UI automation from a cellular-only start remain unverified.

## Results

Mobile data stayed enabled. The standalone Agent was in the background. No cable, second device, session queue, radio reset or change to Developer Mode was used. Wi-Fi provided the positive control and a way to recover control of the phone. Each probe opened a new connection. A probe does not authenticate a Mac.

| GMT | Observation |
| --- | --- |
| 21:54:20 | Build 4. Both VPN addresses returned RemotePairing v26 with incoming tunnels allowed on Wi-Fi. The local IPv4 and IPv6 loopback connections opened, then closed without a handshake. |
| 22:00:52–22:01:09 | The extension reported cellular. Eight pairs of requests to the VPN addresses failed. A live lock read failed while CoreDevice still listed a connection. Both families answered at 22:01:11 on Wi-Fi. A live read succeeded at 22:01:18. |
| 22:06:01 and 22:06:05 | CoreDevice listed the Duo as unavailable. The Mac had opened its local connection to the bridge. Both families still refused new requests. Wi-Fi returned at about 22:06:08. The waiting control connection completed. The bridge verified a live lock read on a new Apple tunnel at 22:06:11. |
| 22:06:43–22:07:23 | The existing tunnel had failed live reads during this cellular interval. Wi-Fi restored the reads. A tunnel which survives one handoff can still stall on another. |
| 22:22:29 and 22:22:32 | Build 5. The extension confirmed `enforceRoutes=true`. All four Wi-Fi requests returned v26. |
| 22:22:34–22:23:20 | All 19 IPv4 and 19 IPv6 requests were refused with cellular reported. CoreDevice went from connected to available to unavailable. The last pair came after it reported unavailable. |
| 22:23:23 | The extension reported Wi-Fi. Both addresses returned v26 again. A live lock read worked by 22:23:30. |
| 22:24:15 | The original signed build 4 was back in use. AXe verified the saved Mac ID, connected the VPN and confirmed both Wi-Fi replies. |

After the restore, at 22:25:43 and 22:27:53, both addresses again refused requests while the Duo was unavailable. In the final run the Mac selected en10 for the local connection. With the bridge bound to en10, it accepted Xcode's local control request by 22:27:57. The service still refused both requests then. The 70-second Wi-Fi recovery timer started at 22:26:56. The bridge forwarded control at 22:28:10, the extension reported Wi-Fi at 22:28:11 and Xcode completed a live read via port 55894 at 22:28:15. The path report has a one-second delay. This timing cannot count as a mobile-only start.

The build 5 change was confined to a temporary copy. It set [`NEVPNProtocol.enforceRoutes`](https://developer.apple.com/documentation/networkextension/nevpnprotocol/enforceroutes) on the standalone profile and reported the value read back by the extension. Only the existing two host routes were included. No default route was added. The setting gives routes priority. It did not make the pairing service answer. Build 4 saves a fresh profile with the default setting on Connect.

## Why a local connection did not solve it

[LocalDevVPN issue 31](https://github.com/jkcoxson/LocalDevVPN/issues/31#issuecomment-5611065230) reported that a TCP connection to loopback could open while the VPN address refused it. Build 4 tested the next step on both loopback addresses. Even on Wi-Fi, neither returned the Apple handshake that worked through the VPN at the same time. The foreground button and background extension agreed on Wi-Fi. [An independent comparison](https://www.yizhe.me/blog/202612/ios-ad-hoc-ota-release-workflow/) also found that loopback closed at the protocol step. A relay to localhost would pass along that failure.

[Mirage's setup notes](https://github.com/xXWapixelXx/Mirage-updates/blob/main/SETUP.md) claim startup on cellular with its own VPN. They describe location simulation. They provide no trace of a new Xcode session from an unavailable device with the same conditions. This remains an unverified lead.

A credible new transport must return a valid Apple reply on cellular while the prior tunnel is gone. Then Xcode must verify the device and complete a live request through a new tunnel. Until then, the earlier installation, LLDB, logging and AXe results cover [handoff only](CELLULAR.md).

## Verification and recovery

The signed Agent and its extension used the existing Duo-only profiles. Staged the app, shared code, host, extension, entitlements and XcodeGen specification in a temporary directory. Generated the Xcode project there. The following commands use `STAGE` for that directory, `ROOT` for the checkout and `D` for the temporary build directory. Set `BUILD` to 4 for the current worktree. The temporary build 5 used the two changes described above. No new signing resources were added.

```sh
cd "$STAGE"
xcodegen generate
xcodebuild -quiet -project AXeVPNAgent.xcodeproj -scheme AXeVPNHost -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$D/linked/derived" \
  -clonedSourcePackagesDirPath "$ROOT/AXeVPNAgent/.build/SourcePackages" \
  -disableAutomaticPackageResolution CODE_SIGN_IDENTITY=- build
xcodebuild -quiet -project AXeVPNAgent.xcodeproj -scheme AXeVPNAgent -configuration Release \
  -derivedDataPath "$D/data" -disableAutomaticPackageResolution -destination 'generic/platform=iOS' \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Development' \
  'AXE_PROFILE_AXeVPNAgent=AXe VPN Agent Duo Development' \
  'AXE_PROFILE_AXePacketTunnel=AXe VPN Tunnel Duo Development' \
  'PROVISIONING_PROFILE_SPECIFIER=$(AXE_PROFILE_$(TARGET_NAME))' CURRENT_PROJECT_VERSION="$BUILD" build
APP="$D/data/Build/Products/Release-iphoneos/AXeVPNAgent.app"
codesign --verify --deep --strict --verbose=2 "$APP"
xcrun devicectl device install app --device "$UDID" "$APP" --timeout 130
xcrun devicectl device info apps --device "$UDID" --bundle-id com.cameroncooke.axevpnagent -t 12
xcrun devicectl device process launch --device "$UDID" --activate com.cameroncooke.axevpnagent -t 15
```

1. Start the [normal standalone host](../../AXeVPNAgent/README.md#connect). Use the existing device ID. Verify the Mac ID on the Duo and tap Connect. Use the new private socket path after each reconnect. Leave the hold option off.
2. On shared Wi-Fi, verify the saved port with `capture`. Compare the two `probe` commands with the Agent's **Check Apple service** button. The host receives the extension's report separately.
3. For the controlled comparison, use AXe to run a temporary Shortcuts sequence that turns Wi-Fi off, waits, then turns it on. This recovers access if Xcode drops. Do not change mobile data. Record the extension network report and probe each address with the same port while the Duo is away from Wi-Fi. Check the device list and a live lock read separately. A cached connected state can outlive the session.
4. For a bridge attempt, wait until CoreDevice reports unavailable before calling `serve`. Record the first valid reply and whether the phone was still on cellular then. Count a live Xcode read only if the bridge also records bytes on the new tunnel. In the build 5 comparison the bridge did not start before Wi-Fi returned. That comparison measures the service, not a completed Xcode attempt.
5. For the separate log comparison, use Console with the Duo as source and filter by process `remotepairingdeviced`. Close Console promptly. Filtering the display can still transfer a large volume of logs. During the run with Console open, the bridge received about 1.28 GB across both networks. The counter does not separate mobile data from Wi-Fi. No diagnostic archive was collected.

```sh
cd "$ROOT"
BRIDGE=experiments/remote-device/bridge.py
/usr/bin/python3 -B "$BRIDGE" capture "$UDID"
for peer in 10.78.69.2 fd78:6178:6500::2; do
  /usr/bin/python3 -B "$BRIDGE" probe "$peer" --agent-socket "$AGENT_SOCKET" --port "$SAVED_PORT"
done
xcrun devicectl list devices
xcrun devicectl device info lockState --device "$UDID" -t 6
/usr/bin/python3 -B "$BRIDGE" serve "$UDID" 10.78.69.2 --agent-socket "$AGENT_SOCKET" --lan "$LAN" --wait-for-wifi
```

In a separate staging directory, regenerated the combined project with `xcodegen generate --spec AXeMirror/project-vpn.yml`. The [unsigned Mirror build command](STARTUP-OPTIONS.md#build-and-handoff) succeeded. The combined app was not installed. No iPad, simulator or release checks ran.
